// eits_p10_xfifo_a - asynchronous (dual-clock) Gray-pointer FIFO of the engine crossing (P10 WP-GLUE, contract S3.1 item 4/5, S3.3).
//
// Parameters
//   WIDTH   payload bits
//   AW      address bits, depth = 2**AW words, AW >= 2 (the Gray full compare needs the two top bits)
//   STYLE   0 = flip-flop array (syn_ramstyle "registers": write-enable decode + read multiplexer)
//           1 = block RAM (syn_ramstyle "block_ram": SDPB/SDPX9B, synchronous read, no reset of the array)
//           MR-3: choose 1 iff WIDTH x 2**AW >= 380 x ceil(WIDTH/36), else 0.  There is no "distributed_ram" anywhere
//           (GW5AST-138B has no SSRAM, UG300 Table 5-1 note).
//   FAST_RD 0 (default) rd_valid is a registered flag (one rclk more latency, shortest paths).  1 (STYLE 0 only): rd_valid is the
//           combinational pointer compare (rptr_g != wptr_gs2): the credit loop of a small FIFO is one rclk shorter.  The read data FIFO
//           u_drd of the engine crossing needs it: with 4 entries and registered flags the pointer/credit loop is about 5 neural cycles
//           and the FIFO limits 1-beat reads to 0.80 beats/cycle (measured), with FAST_RD = 1 it is 0.98.
//
// Ports (wclk side / rclk side)
//   wr_valid / wr_ready / wr_data      the word is taken in a cycle with wr_valid && wr_ready (wr_ready is a FLOP output,
//                                      exact w.r.t. the synchronised read pointer, i.e. never optimistic)
//   rd_valid / rd_ready / rd_data      first-word-fall-through: rd_valid (FLOP output) is high while a word is available, rd_data
//                                      is the oldest word; it is consumed in a cycle with rd_valid && rd_ready
//
// Pointers (register names are fixed: the audit SDC of S2.7 names them)
//   write domain  wptr_b (binary), wptr_g (Gray, FLOP output = the crossing source), rptr_gs1/rptr_gs2 (rptr_g seen in wclk)
//   read  domain  rptr_b (binary), rptr_g (Gray, FLOP output = the crossing source), wptr_gs1/wptr_gs2 (wptr_g seen in rclk)
//   Gray pointers are registered values (never a combinational function of the binary counter), the first synchroniser
//   stage is fed straight by the source flop, and only the second stage is used by logic.  Synchroniser flops carry the
//   project attribute set (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *), the spelling of eits_vid_sync1 / snn_reset_sync.
//
// Reset contract (as eits_p10_async_fifo, R-RST-1): wrst_n and rrst_n are synchronous resets of their own clock and must be
//   applied as ONE event: both halves are reset (>= 2 cycles of the slower clock, overlapping), the half whose domain restarts
//   last is released at least 3 cycles after the other, and no word is written or read while either half is in reset.
//   Resetting a single half leaves the Gray pointer of the other one non-zero (phantom words).  The array is never reset.
//
// STYLE 0: the pointer of a consumed word advances with the read, rd_valid = (rptr_g != synchronised wptr_g).
// STYLE 1: the block RAM output register is the first-word-fall-through head register.  rptr_g counts the words FETCHED from the
//   RAM (the one in the head register included), so the capacity is 2**AW + 1 words, the RAM is never written at the address that is
//   being read (the writer sees a slot as free only after the word left the RAM) and a word written at wclk edge e is fetched at the
//   earliest at the 3rd rclk edge after e (pointer synchroniser + registered flag), i.e. never in the cycle of the write: no
//   read-during-write behaviour of the vendor cell is relied upon.  Latency write -> rd_valid: 4 rclk (STYLE 1), 3 rclk (STYLE 0).
//
// Verification hook: the RAM of STYLE 1 is the separate module eits_p10_xfifo_a_ram, instantiated through the macro
//   EITS_XFIFO_A_RAM (default eits_p10_xfifo_a_ram).  The unit testbench re-defines the macro to run the very same FIFO control
//   logic over the vendor SDPB cell model (prim_sim.v).

`default_nettype none

`ifndef EITS_XFIFO_A_RAM
`define EITS_XFIFO_A_RAM eits_p10_xfifo_a_ram
`else
`define EITS_XFIFO_A_RAM_CUSTOM 1
`endif

// Simple dual-port block RAM image: write port in wclk, synchronous read in rclk with a clock-enabled output register.
// Explicitly sliced into native <=18-bit lanes so GW5AST-138B -convert_sdp32_36_to_sdp16_18=1 maps 1:1 SDPX9B/SDPB.
module eits_p10_xfifo_a_ram #(
    parameter integer WIDTH = 32,
    parameter integer AW    = 3
) (
    input  wire             wclk,
    input  wire             we,
    input  wire [AW-1:0]    waddr,
    input  wire [WIDTH-1:0] wdata,
    input  wire             rclk,
    input  wire             re,
    input  wire [AW-1:0]    raddr,
    output wire [WIDTH-1:0] rdata
);
    localparam integer LANE_W  = ((WIDTH % 18) == 0) ? 18 : ((WIDTH % 16) == 0) ? 16 : 18;
    localparam integer N_LANES = (WIDTH + LANE_W - 1) / LANE_W;
    genvar xi;
    generate
        for (xi = 0; xi < N_LANES; xi = xi + 1) begin : g_xlane
            localparam integer X_LO = xi * LANE_W;
            localparam integer X_W  = ((X_LO + LANE_W) <= WIDTH) ? LANE_W : (WIDTH - X_LO);
            (* syn_ramstyle = "block_ram" *) reg [X_W-1:0] mem [0:(1<<AW)-1] /* synthesis syn_ramstyle="block_ram" */;
            reg [X_W-1:0] q_r;
            always @(posedge wclk) begin
                if (we) mem[waddr] <= wdata[X_LO +: X_W];
            end
            always @(posedge rclk) begin
                if (re) q_r <= mem[raddr];
            end
            assign rdata[X_LO +: X_W] = q_r;
        end
    endgenerate
endmodule

// 4-group fanout-isolated SDP BSRAM wrapper for wide (>=128-bit) async FIFOs:
// each group drives <=4 native 16/18-bit BSRAM blocks from dedicated syn_preserve
// write-enable/address copies so single-wire CEA routing never spans the die.
module eits_p10_xfifo_a_ram_4g #(
    parameter integer WIDTH = 256,
    parameter integer AW    = 5
) (
    input  wire               wclk,
    input  wire [3:0]         we_g,
    input  wire [4*AW-1:0]    waddr_g,
    input  wire [WIDTH-1:0]   wdata,
    input  wire               rclk,
    input  wire [3:0]         re_g,
    input  wire [4*AW-1:0]    raddr_g,
    output wire [WIDTH-1:0]   rdata
);
    localparam integer LANE_W  = ((WIDTH % 18) == 0) ? 18 : ((WIDTH % 16) == 0) ? 16 : 18;
    localparam integer N_LANES = (WIDTH + LANE_W - 1) / LANE_W;
    genvar xi;
    generate
        for (xi = 0; xi < N_LANES; xi = xi + 1) begin : g_xlane
            localparam integer X_LO = xi * LANE_W;
            localparam integer X_W  = ((X_LO + LANE_W) <= WIDTH) ? LANE_W : (WIDTH - X_LO);
            localparam integer GRP  = (xi * 4) / N_LANES;
            (* syn_ramstyle = "block_ram" *) reg [X_W-1:0] mem [0:(1<<AW)-1] /* synthesis syn_ramstyle="block_ram" */;
            reg [X_W-1:0] q_r;
            always @(posedge wclk) begin
                if (we_g[GRP]) mem[waddr_g[GRP*AW +: AW]] <= wdata[X_LO +: X_W];
            end
            always @(posedge rclk) begin
                if (re_g[GRP]) q_r <= mem[raddr_g[GRP*AW +: AW]];
            end
            assign rdata[X_LO +: X_W] = q_r;
        end
    endgenerate
endmodule

// Word-addressed SDP storage for the two backpressured clock crossings. Every
// physical RAM carries one 18-bit lane. Its two clock ports own disjoint words
// until complete words cross by Gray pointer. A reserved word is never visible
// while only its low slice has been written.
module eits_p10_folded_sdp #(
    parameter integer WIDTH = 288,
    parameter integer AW = 5,
    parameter integer PHASE_BITS = 2
)(
    input wire wclk, wrst_n, wstart,
    input wire [AW-1:0] waddr,
    input wire [WIDTH-1:0] wdata,
    output wire wfree, wcommit,
    input wire rclk, rrst_n, rstart,
    input wire [AW-1:0] raddr,
    output wire rfree, rcomplete,
    output wire [WIDTH-1:0] rdata
);
    localparam integer PHASES = 1 << PHASE_BITS;
    localparam integer SLICE = WIDTH / PHASES;
    localparam integer LANES = SLICE / 18;
    localparam integer RAM_AW = AW + PHASE_BITS;
    reg [PHASE_BITS-1:0] wphase, rphase;
    // Dedicated low-fanout replica of (wphase == 0) for external wfree/wr_ready
    // so downstream consumers never sit behind the 340-load wphase[0] datapath mux net.
    (* syn_preserve = 1 *) reg wfree_q;
    wire wphase_zero = (wphase == 0);
    assign wfree = wfree_q;
    assign rfree = (rphase == 0);
    wire writing = !wphase_zero || wstart;
    wire reading = !rfree || rstart;
    assign wcommit = &wphase;
    assign rcomplete = &rphase;

    reg [WIDTH-SLICE-1:0] wremaining;
    always @(posedge wclk) begin
        if (!wrst_n) begin
            wphase  <= 0;
            wfree_q <= 1'b1;
        end else if (writing) begin
            wphase  <= wphase + 1'b1;
            wfree_q <= &wphase;
        end
        if (wstart) wremaining <= wdata[WIDTH-1:SLICE];
        else if (!wphase_zero) wremaining <= wremaining >> SLICE;
    end
    wire [SLICE-1:0] wslice = wphase_zero ? wdata[SLICE-1:0] : wremaining[SLICE-1:0];
    wire [SLICE-1:0] rslice;
    genvar lane;
    generate for (lane=0; lane<LANES; lane=lane+1) begin : g_lane
        (* syn_ramstyle = "block_ram" *) reg [17:0] mem[0:(1<<RAM_AW)-1];
        reg [17:0] q;
        always @(posedge wclk)
            if (wrst_n && writing) mem[{waddr,wphase}] <= wslice[lane*18 +: 18];
        always @(posedge rclk)
            if (rrst_n && reading) q <= mem[{raddr,rphase}];
        assign rslice[lane*18 +: 18] = q;
    end endgenerate

    // During rphase=k, RAM output already holds slice k-1. Capture those
    // lower slices. On the final edge the RAM supplies the high slice directly.
    reg [WIDTH-SLICE-1:0] rlower;
    genvar k;
    generate for (k=0; k<PHASES-1; k=k+1) begin : g_low
        localparam [PHASE_BITS-1:0] CAPTURE_PHASE = k+1;
        always @(posedge rclk)
            if (rphase == CAPTURE_PHASE) rlower[k*SLICE +: SLICE] <= rslice;
    end endgenerate
    always @(posedge rclk) begin
        if (!rrst_n) rphase <= 0;
        else if (reading) rphase <= rphase + 1'b1;
    end
    assign rdata = {rslice, rlower};
endmodule

module eits_p10_xfifo_a #(
    parameter integer WIDTH = 32,
    parameter integer AW    = 3,
    parameter integer STYLE = 0,
    parameter integer FAST_RD = 0
) (
    input  wire             wclk,
    input  wire             wrst_n,
    input  wire             wr_valid,
    output wire             wr_ready,
    input  wire [WIDTH-1:0] wr_data,

    input  wire             rclk,
    input  wire             rrst_n,
    output wire             rd_valid,
    input  wire             rd_ready,
    output wire [WIDTH-1:0] rd_data
);
    localparam integer DEPTH = 1 << AW;

    generate
        if (AW < 2) begin : g_bad_aw
            initial begin
                $display("ERROR: eits_p10_xfifo_a AW must be >= 2");
                $finish;
            end
        end
        if (STYLE != 0 && STYLE != 1 && !(STYLE == 3 && WIDTH == 288)) begin : g_bad_style
            initial begin
                $display("ERROR: eits_p10_xfifo_a unsupported storage style or payload width");
                $finish;
            end
        end
        if (FAST_RD != 0 && STYLE != 0) begin : g_bad_fast
            initial begin
                $display("ERROR: eits_p10_xfifo_a FAST_RD needs STYLE 0");
                $finish;
            end
        end
    endgenerate

    function [AW:0] b2g(input [AW:0] b);
        begin
            b2g = b ^ (b >> 1);
        end
    endfunction

    // pointer registers of both domains (contract names), declared first because the write domain reads rptr_g
    reg  [AW:0] wptr_b;
    reg  [AW:0] rptr_b;
    (* syn_preserve = 1, syn_keep = 1 *) reg [AW:0] wptr_g;               // Gray write pointer, flop output (crossing source)
    (* syn_preserve = 1, syn_keep = 1 *) reg [AW:0] rptr_g;               // Gray read pointer, flop output (crossing source)
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [AW:0] rptr_gs1;   // rptr_g seen in wclk, 1st stage
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [AW:0] rptr_gs2;   // 2nd stage (the only one used by logic)
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [AW:0] wptr_gs1;   // wptr_g seen in rclk, 1st stage
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [AW:0] wptr_gs2;   // 2nd stage (the only one used by logic)

    // ================================================================ write domain (wclk)
    reg         full_q;

    wire [AW:0] wptr_b_nx = wptr_b + 1'b1;
    wire [AW:0] wptr_g_nx = b2g(wptr_b_nx);
    wire        wfree, wcommit;
    wire        do_wr = wr_valid & wr_ready;
    // full <=> the Gray write pointer equals the synchronised Gray read pointer with its two MSBs inverted
    wire [AW:0] rptr_gs2_f   = {~rptr_gs2[AW:AW-1], rptr_gs2[AW-2:0]};
    wire        full_nx_adv  = (wptr_g_nx == rptr_gs2_f);
    wire        full_nx_hold = (wptr_g    == rptr_gs2_f);

    always @(posedge wclk) begin
        if (!wrst_n) begin
            wptr_b   <= {(AW+1){1'b0}};
            wptr_g   <= {(AW+1){1'b0}};
            rptr_gs1 <= {(AW+1){1'b0}};
            rptr_gs2 <= {(AW+1){1'b0}};
            full_q   <= 1'b0;
        end else begin
            rptr_gs1 <= rptr_g;
            rptr_gs2 <= rptr_gs1;
            if (wcommit) begin
                wptr_b <= wptr_b_nx;
                wptr_g <= wptr_g_nx;
            end
            // registered, exact w.r.t. the pointers as seen now: a stale rptr_gs2 only makes it look fuller (conservative)
            full_q <= wcommit ? full_nx_adv : full_nx_hold;
        end
    end
    assign wr_ready = ~full_q & wfree;
    generate if (STYLE != 3) begin : g_whole_write
        assign wfree = 1'b1;
        assign wcommit = do_wr;
    end endgenerate

    // ================================================================ read domain (rclk)
    // flag_q (registered, conservative: it uses the stale synchronised write pointer, never an optimistic one)
    //   STYLE 0: a word is available in the array  (= rd_valid)
    //   STYLE 1: the RAM holds a word that is not fetched yet
    // rd_adv advances the read pointer: STYLE 0 consumes the head word, STYLE 1 fetches the next word into the RAM output register.
    reg         flag_q;
    wire        rd_adv;
    wire [AW:0] rptr_b_nx = rptr_b + 1'b1;
    wire [AW:0] rptr_g_nx = b2g(rptr_b_nx);
    wire        ne_adv    = (rptr_g_nx != wptr_gs2);     // a further word is available after one more pointer step
    wire        ne_hold   = (rptr_g    != wptr_gs2);

    always @(posedge rclk) begin
        if (!rrst_n) begin
            rptr_b   <= {(AW+1){1'b0}};
            rptr_g   <= {(AW+1){1'b0}};
            wptr_gs1 <= {(AW+1){1'b0}};
            wptr_gs2 <= {(AW+1){1'b0}};
            flag_q   <= 1'b0;
        end else begin
            wptr_gs1 <= wptr_g;
            wptr_gs2 <= wptr_gs1;
            if (rd_adv) begin
                rptr_b <= rptr_b_nx;
                rptr_g <= rptr_g_nx;
            end
            flag_q <= rd_adv ? ne_adv : ne_hold;
        end
    end

    generate
        if (STYLE == 0) begin : g_ff
            // ---------------------------------------------------------------- flip-flop array, combinational read
            (* syn_ramstyle = "registers" *) reg [WIDTH-1:0] mem [0:DEPTH-1];

            always @(posedge wclk) begin
                if (do_wr) mem[wptr_b[AW-1:0]] <= wr_data;
            end
            // FAST_RD: the valid flag is the pointer compare itself (exact for the stale wptr_gs2, never optimistic)
            wire v_use = (FAST_RD != 0) ? ne_hold : flag_q;
            assign rd_adv   = v_use & rd_ready;
            assign rd_valid = v_use;
            assign rd_data  = mem[rptr_b[AW-1:0]];
        end else if (STYLE == 3) begin : g_folded
            reg head_v;
            wire rfree;
            wire fetch = flag_q && rfree && (!head_v || rd_ready);
            eits_p10_folded_sdp #(.WIDTH(WIDTH), .AW(AW), .PHASE_BITS(2)) u_ram (
                .wclk(wclk), .wrst_n(wrst_n), .wstart(do_wr), .waddr(wptr_b[AW-1:0]),
                .wdata(wr_data), .wfree(wfree), .wcommit(wcommit),
                .rclk(rclk), .rrst_n(rrst_n), .rstart(fetch), .raddr(rptr_b[AW-1:0]),
                .rdata(rd_data), .rfree(rfree), .rcomplete(rd_adv));
            always @(posedge rclk) begin
                if (!rrst_n) head_v <= 1'b0;
                else head_v <= rd_adv || (head_v && !rd_ready);
            end
            assign rd_valid = head_v;
        end else begin : g_bram
            // ---------------------------------------------------------------- block RAM, registered head word (FWFT)
            reg  head_v;                                 // the RAM output register holds the head word
            assign rd_adv = flag_q & (~head_v | rd_ready);

`ifndef EITS_XFIFO_A_RAM_CUSTOM
            if (WIDTH >= 128) begin : g_ram4g
                (* syn_preserve = 1 *) reg [3:0]    full_rep_q;
                (* syn_preserve = 1 *) reg [3:0]    flag_rep_q;
                (* syn_preserve = 1 *) reg [3:0]    head_rep_q;
                (* syn_preserve = 1 *) reg [AW-1:0] wptr_g0, wptr_g1, wptr_g2, wptr_g3;
                (* syn_preserve = 1 *) reg [AW-1:0] rptr_g0, rptr_g1, rptr_g2, rptr_g3;
                always @(posedge wclk) begin
                    if (!wrst_n) begin
                        full_rep_q <= 4'd0;
                        wptr_g0 <= {AW{1'b0}}; wptr_g1 <= {AW{1'b0}};
                        wptr_g2 <= {AW{1'b0}}; wptr_g3 <= {AW{1'b0}};
                    end else begin
                        full_rep_q <= {4{(wcommit ? full_nx_adv : full_nx_hold)}};
                        if (wcommit) begin
                            wptr_g0 <= wptr_b_nx[AW-1:0];
                            wptr_g1 <= wptr_b_nx[AW-1:0];
                            wptr_g2 <= wptr_b_nx[AW-1:0];
                            wptr_g3 <= wptr_b_nx[AW-1:0];
                        end
                    end
                end
                always @(posedge rclk) begin
                    if (!rrst_n) begin
                        flag_rep_q <= 4'd0;
                        head_rep_q <= 4'd0;
                        rptr_g0 <= {AW{1'b0}}; rptr_g1 <= {AW{1'b0}};
                        rptr_g2 <= {AW{1'b0}}; rptr_g3 <= {AW{1'b0}};
                    end else begin
                        flag_rep_q <= {4{(rd_adv ? ne_adv : ne_hold)}};
                        head_rep_q <= {4{(rd_adv | (head_v & ~rd_ready))}};
                        if (rd_adv) begin
                            rptr_g0 <= rptr_b_nx[AW-1:0];
                            rptr_g1 <= rptr_b_nx[AW-1:0];
                            rptr_g2 <= rptr_b_nx[AW-1:0];
                            rptr_g3 <= rptr_b_nx[AW-1:0];
                        end
                    end
                end
                wire [3:0] we_4g = {4{wr_valid}} & ~full_rep_q;
                wire [3:0] re_4g = flag_rep_q & (~head_rep_q | {4{rd_ready}});
                eits_p10_xfifo_a_ram_4g #(.WIDTH(WIDTH), .AW(AW)) u_ram (
                    .wclk(wclk), .we_g(we_4g), .waddr_g({wptr_g3, wptr_g2, wptr_g1, wptr_g0}), .wdata(wr_data),
                    .rclk(rclk), .re_g(re_4g), .raddr_g({rptr_g3, rptr_g2, rptr_g1, rptr_g0}), .rdata(rd_data));
            end else begin : g_ram1g
                `EITS_XFIFO_A_RAM #(.WIDTH(WIDTH), .AW(AW)) u_ram (
                    .wclk(wclk), .we(do_wr), .waddr(wptr_b[AW-1:0]), .wdata(wr_data),
                    .rclk(rclk), .re(rd_adv), .raddr(rptr_b[AW-1:0]), .rdata(rd_data));
            end
`else
            `EITS_XFIFO_A_RAM #(.WIDTH(WIDTH), .AW(AW)) u_ram (
                .wclk(wclk), .we(do_wr), .waddr(wptr_b[AW-1:0]), .wdata(wr_data),
                .rclk(rclk), .re(rd_adv), .raddr(rptr_b[AW-1:0]), .rdata(rd_data));
`endif

            always @(posedge rclk) begin
                if (!rrst_n) head_v <= 1'b0;
                else         head_v <= rd_adv | (head_v & ~rd_ready);
            end
            assign rd_valid = head_v;
        end
    endgenerate
endmodule
`default_nettype wire
