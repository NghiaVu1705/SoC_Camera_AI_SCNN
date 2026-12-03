// eits_vid_snap - generic multi-bit snapshot crossing between two asynchronous clocks (toggle handshake +
// 2-FF synchronisers, EyeInTheSky V2, ARCH_fast 7.1). One instance per multi-bit value that the VID CSR reads
// from video_clk / dma_clk (frame counters, CRC values, perf counters); single-bit flags use eits_vid_sync1.
//
// Ports
//   src_clk           in   source clock (any frequency, e.g. video_clk or dma_clk)
//   src_data[W-1:0]   in   source value, src_clk domain; may change at any time (every clock if it likes)
//   dst_clk           in   destination clock (any frequency, asynchronous to src_clk), e.g. exts_hclk
//   dst_data[W-1:0]   out  last delivered snapshot, dst_clk domain (flip-flops; changes only together with dst_valid)
//   dst_valid         out  one dst_clk pulse in the cycle in which dst_data shows a newly delivered value
// Parameter
//   WIDTH   default 32 (the contract of the VID CSR); may be set lower to save flip-flops.
//
// Clock domains: src_clk (hold register, request toggle, acknowledge synchroniser) and dst_clk (request
//   synchroniser, data register, acknowledge toggle). No reset input: both halves free-run from their power-up
//   state (all zero, declaration initialisers). If one clock stops, the handshake simply pauses and resumes.
//
// Protocol (one outstanding snapshot at a time)
//   1. Source idle (no request outstanding) and the change flag chg_q set (src_data differed from hold_src two cycles
//      earlier, see "Change detector"): hold_src <= src_data (the value is captured here and is NOT touched again
//      until the request is acknowledged), launch_src <= 1.
//   2. One src_clk later req_tog_src toggles. The bundle hold_src therefore was stable for a full src_clk period
//      before the request can be seen in the other domain (margin, because the SoC SDC cuts these clocks).
//   3. dst_clk: req_sync1_dst / req_sync2_dst (2-FF) carry the toggle; when req_sync2_dst != ack_tog_dst the
//      bundle is copied: data_dst <= hold_src, valid_dst <= 1 for one cycle, ack_tog_dst <= req_sync2_dst.
//   4. src_clk: ack_sync1_src / ack_sync2_src (2-FF) carry the acknowledge back; when it equals req_tog_src
//      the source is idle again and, if the change flag is set, the next snapshot is launched at once.
//   Change detector (07/11/2026, lead): the first version compared src_data with hold_src in ONE cycle in front of the
//   clock enable of the hold register; for the 128-bit counter bundle of the DDR monitor this was a carry chain of 17
//   logic levels and the longest path of the 100 MHz dma_clk domain (slack +0.047 ns after place and route). The
//   compare is now pipelined in two registered stages: 16-bit chunk flags (chunk_q) and their OR (chg_q).
//   hold_src changes only when it is loaded, and a load is followed by at least 4 src_clk cycles of "not idle", so
//   chg_q is never stale when idle is seen. A value that moved back to the old one inside the two-stage delay is
//   simply delivered again (harmless: the VID CSR uses dst_data, not dst_valid). The captured value is still src_data
//   of the load cycle, a value the source really held, so "never a mix of two values" is unchanged.
//   Consequences: dst_data is always a value that src_data really held (never a mix of two values); values are
//   delivered in the order they were captured, each at most once; a value that is never captured (src_data
//   changing faster than one round trip) is simply skipped; no dst_valid pulse is generated while the source
//   value does not change; the initial snapshot value 0 equals the initial dst_data (no pulse for it).
//
// Latency (Ts, Td = periods of src_clk, dst_clk). A value that appears on src_data at src edge e while the source
//   is idle is captured at edge e+3 (the change detector takes two cycles; it was e+1 before); the request toggles at
//   e+4; d1 is the first dst edge after the toggle and data_dst / valid_dst are updated at d3 = d1 + 2*Td (visible
//   after that edge). So dst_data shows the value between 4*Ts + 2*Td and 4*Ts + 3*Td after it appeared, and a
//   consumer that samples every dst_clk sees dst_valid one
//   dst_clk later. A value that appears while a request is outstanding waits for it: the next capture takes the
//   then-current value. Two consecutive request toggles are more than 2*Td + 3*Ts apart. These bounds were checked
//   in zero-delay RTL simulation over nine clock pairs (scratch testbench, ~3.2 M checks); they say nothing about
//   routing skew, which the protocol margin (stable bundle one full src_clk before the toggle) is there for.
//
// SDC / constraint hooks (instance-relative register names): first stages req_sync1_dst and ack_sync1_src (single
// bit, false path / asynchronous group); the bundle hold_src -> data_dst is stable by protocol (bounded skew only).
module eits_vid_snap #(
    parameter integer WIDTH = 32
) (
    input  wire             src_clk,
    input  wire [WIDTH-1:0] src_data,
    input  wire             dst_clk,
    output wire [WIDTH-1:0] dst_data,
    output wire             dst_valid
);
    // Declaration initialisers = FPGA power-up values (see eits_cam_sync2): the toggles start equal.
    /* verilator lint_off PROCASSINIT */
    // ---- source domain (src_clk)
    reg [WIDTH-1:0] hold_src    = {WIDTH{1'b0}};   // the bundle, written only while idle
    reg             launch_src  = 1'b0;            // hold_src loaded, request toggle follows next cycle
    reg             req_tog_src = 1'b0;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg ack_sync1_src = 1'b0;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg ack_sync2_src = 1'b0;

    // ---- destination domain (dst_clk)
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg req_sync1_dst = 1'b0;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg req_sync2_dst = 1'b0;
    reg [WIDTH-1:0] data_dst    = {WIDTH{1'b0}};
    reg             valid_dst   = 1'b0;
    reg             ack_tog_dst = 1'b0;
    /* verilator lint_on PROCASSINIT */

    // No request outstanding and none being launched.
    wire idle_src = !launch_src && (req_tog_src == ack_sync2_src);

    // Change detector: 16-bit chunk flags, then their OR (two registered stages, see the header).
    localparam integer CHUNK  = 16;
    localparam integer NCHUNK = (WIDTH + CHUNK - 1) / CHUNK;
    /* verilator lint_off PROCASSINIT */
    reg [NCHUNK-1:0] chunk_q = {NCHUNK{1'b0}};
    reg              chg_q   = 1'b0;
    /* verilator lint_on PROCASSINIT */
    genvar gi, gp;
    generate
        for (gi = 0; gi < NCHUNK; gi = gi + 1) begin : g_chunk
            localparam integer LO     = gi * CHUNK;
            localparam integer HI     = (LO + CHUNK > WIDTH) ? WIDTH : (LO + CHUNK);   // exclusive upper bound
            localparam integer CW     = HI - LO;
            localparam integer NPAIRS = (CW + 1) / 2;
            wire [NPAIRS-1:0] pair_eq;
            for (gp = 0; gp < NPAIRS; gp = gp + 1) begin : g_pair
                localparam integer B0 = LO + gp * 2;
                localparam integer B1 = B0 + 1;
                if (B1 < HI) begin : g_p2
                    assign pair_eq[gp] = ~(src_data[B0] ^ hold_src[B0]) & ~(src_data[B1] ^ hold_src[B1]);
                end else begin : g_p1
                    assign pair_eq[gp] = ~(src_data[B0] ^ hold_src[B0]);
                end
            end
            always @(posedge src_clk) chunk_q[gi] <= !(&pair_eq);
        end
    endgenerate
    always @(posedge src_clk) chg_q <= |chunk_q;

    always @(posedge src_clk) begin
        ack_sync1_src <= ack_tog_dst;
        ack_sync2_src <= ack_sync1_src;
        if (launch_src) begin
            req_tog_src <= ~req_tog_src;
            launch_src  <= 1'b0;
        end else if (idle_src && chg_q) begin
            hold_src   <= src_data;
            launch_src <= 1'b1;
        end
    end

    always @(posedge dst_clk) begin
        req_sync1_dst <= req_tog_src;
        req_sync2_dst <= req_sync1_dst;
        valid_dst     <= 1'b0;
        if (req_sync2_dst != ack_tog_dst) begin
            data_dst    <= hold_src;
            ack_tog_dst <= req_sync2_dst;
            valid_dst   <= 1'b1;
        end
    end

    assign dst_data  = data_dst;
    assign dst_valid = valid_dst;
endmodule
