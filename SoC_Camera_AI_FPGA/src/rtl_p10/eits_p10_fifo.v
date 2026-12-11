// eits_p10_fifo - small synchronous FIFO used by the P10 DMA streams and the
// DDR arbiter response / route / command queues.
//
// DEPTH must be a power of two (DEPTH = 2**AW, AW >= 1).  The read side is
// first-word-fall-through: `rd_valid` is high whenever the FIFO is not empty and
// `rd_data` is the current head (`rd_data` is only defined while `rd_valid` = 1).
// `wr_ready` is low only while the FIFO is full (it is not pop-aware).
// Simultaneous read and write keep the level unchanged.  Cycle behaviour of every
// port is identical for every STYLE: the style only selects how the array is built.
//
// Storage style (contract S3.1 MR-1..MR-6, WP-MEM).  GW5AST-138B has no SSRAM / RAM16
// primitive, so the former `syn_ramstyle = "distributed_ram"` array was turned by
// GowinSynthesis into flip-flops plus a wide read multiplexer (warning IF0005).  Every
// array now carries an explicit attribute, chosen in a generate branch:
//   STYLE = 0  flip-flop array, `syn_ramstyle = "registers"`: asynchronous read through a
//              multiplexer, no reset of the array.
//   STYLE = 1  block RAM (BSRAM), `syn_ramstyle = "block_ram"`: one synchronous write port and
//              one synchronous read port, no reset of the array.  The read address is the
//              read pointer of the NEXT cycle (`rd_ptr + do_rd`) and the RAM output register
//              holds the head word.  The only word the RAM cannot deliver is the one written
//              in the previous cycle to that very address (read and write of one address in
//              the same cycle: the cell returns the old contents, and no design may depend on
//              that); it is taken from the bypass register `byp_d` instead (first word into an
//              empty FIFO, or the word that becomes the head behind a simultaneous pop).
//              A bypass of the previous write therefore costs no read latency.
//   STYLE = 2  (default) automatic, rule MR-3: BSRAM iff the stored bits WIDTH x DEPTH are at
//              least 380 x ceil(WIDTH/36), flip-flops otherwise.
module eits_p10_fifo #(
    parameter integer WIDTH = 256,
    parameter integer AW    = 3,
    parameter [AW:0]  DEPTH = 8,
    parameter integer STYLE = 2
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire             wr_valid,
    output wire             wr_ready,
    input  wire [WIDTH-1:0] wr_data,
    output wire             rd_valid,
    input  wire             rd_ready,
    output wire [WIDTH-1:0] rd_data,
    output wire [AW:0]      level,
    output wire             empty,
    output wire             full
);
    // MR-3 (contract S3.1): block RAM iff W x D >= 380 x ceil(W / 36)
    localparam integer BITS      = WIDTH * (1 << AW);
    localparam integer BSRAM_MIN = 380 * ((WIDTH + 35) / 36);
    localparam integer USE_BRAM  = (STYLE == 1) ? 1 : (STYLE == 2) ? ((BITS >= BSRAM_MIN) ? 1 : 0) : 0;

    reg [AW-1:0]    wr_ptr;
    reg [AW-1:0]    rd_ptr;
    reg [AW:0]      count;
    reg             full_q;
    reg             empty_q;

    assign wr_ready = ~full_q;
    assign rd_valid = ~empty_q;
    assign level    = count;
    assign empty    = empty_q;
    assign full     = full_q;

    wire do_wr = wr_valid && wr_ready;
    wire do_rd = rd_valid && rd_ready;
    localparam [AW:0] DEPTH_M1 = DEPTH - {{AW{1'b0}}, 1'b1};
    localparam [AW:0] ONE_CNT  = {{AW{1'b0}}, 1'b1};

    always @(posedge clk) begin
        if (!rst_n) begin
            wr_ptr  <= {AW{1'b0}};
            rd_ptr  <= {AW{1'b0}};
            count   <= {(AW+1){1'b0}};
            full_q  <= 1'b0;
            empty_q <= 1'b1;
        end else begin
            if (do_wr) begin
                wr_ptr <= wr_ptr + 1'b1;
            end
            if (do_rd) begin
                rd_ptr <= rd_ptr + 1'b1;
            end
            case ({do_wr, do_rd})
                2'b10: begin
                    count   <= count + 1'b1;
                    full_q  <= (count == DEPTH_M1);
                    empty_q <= 1'b0;
                end
                2'b01: begin
                    count   <= count - 1'b1;
                    full_q  <= 1'b0;
                    empty_q <= (count == ONE_CNT);
                end
                default: begin
                    count   <= count;
                    full_q  <= full_q;
                    empty_q <= empty_q;
                end
            endcase
        end
    end

    generate
        if (USE_BRAM != 0) begin : g_bram
            // ---- block RAM: synchronous read, FWFT by look-ahead address + previous-write bypass.
            // Split into native <=18-bit lanes (18b when divisible by 18, 16b when divisible by 16,
            // else 18b) so GW5AST-138B -convert_sdp32_36_to_sdp16_18=1 never doubles BSRAM count.
            localparam integer LANE_W  = ((WIDTH % 18) == 0) ? 18 : ((WIDTH % 16) == 0) ? 16 : 18;
            localparam integer N_LANES = (WIDTH + LANE_W - 1) / LANE_W;
            wire [WIDTH-1:0] ram_q;    // RAM output register: contents of the array at ra, before this cycle's write
            reg  [WIDTH-1:0] byp_d;    // word presented at wr_data in the previous cycle (only read while byp_v)
            reg              byp_v;    // that word is the head word and the RAM output is not valid for it

            // read pointer of the next cycle.  The late handshake input (do_rd) only selects between two
            // register-derived values, so it is one LUT level from the RAM address and from byp_v.
            wire [AW-1:0] rd_ptr_p1 = rd_ptr + 1'b1;
            wire          hit_cur   = (wr_ptr == rd_ptr);
            wire          hit_nxt   = (wr_ptr == rd_ptr_p1);

            reg push_d1_q;
            always @(posedge clk) begin
                if (!rst_n) push_d1_q <= 1'b0;
                else        push_d1_q <= do_wr;
            end

            // Symmetric 2-half write/read control split (<=8 native 18b lanes per half)
            // using syn_preserve replicas so Gowin packs lanes symmetrically into exact
            // 15 BSRAMs (for 265b u_rsp2) under convert_sdp=1 while keeping hub_rst_arb_q <= 300.
            (* syn_preserve = 1 *) reg          full_hi_q;
            (* syn_preserve = 1 *) reg [AW-1:0] wr_ptr_hi;
            (* syn_preserve = 1 *) reg [AW-1:0] rd_ptr_hi;
            always @(posedge clk) begin
                if (!rst_n) begin
                    full_hi_q <= 1'b0;
                    wr_ptr_hi <= {AW{1'b0}};
                    rd_ptr_hi <= {AW{1'b0}};
                end else begin
                    case ({do_wr, do_rd})
                        2'b10:   full_hi_q <= (count == DEPTH_M1);
                        2'b01:   full_hi_q <= 1'b0;
                        default: full_hi_q <= full_hi_q;
                    endcase
                    if (do_wr) begin
                        wr_ptr_hi <= wr_ptr_hi + 1'b1;
                    end
                    if (do_rd) begin
                        rd_ptr_hi <= rd_ptr_hi + 1'b1;
                    end
                end
            end

            localparam integer HALF_L = (N_LANES + 1) / 2;
            wire ram_we_lo = rst_n && wr_valid && ~full_q;
            wire ram_we_hi = rst_n && wr_valid && ~full_hi_q;
            (* syn_keep = 1 *) wire [AW-1:0] ra_lo = do_rd ? rd_ptr_p1 : rd_ptr;
            (* syn_keep = 1 *) wire [AW-1:0] ra_hi = do_rd ? (rd_ptr_hi + 1'b1) : rd_ptr_hi;
            (* syn_keep = 1 *) wire          ram_re_lo = do_rd || push_d1_q;
            (* syn_keep = 1 *) wire          ram_re_hi = do_rd || push_d1_q;

            genvar bi;
            for (bi = 0; bi < N_LANES; bi = bi + 1) begin : g_blane
                localparam integer B_LO = bi * LANE_W;
                localparam integer B_W  = ((B_LO + LANE_W) <= WIDTH) ? LANE_W : (WIDTH - B_LO);
                (* syn_ramstyle = "block_ram" *)
                reg [B_W-1:0] mem [0:DEPTH-1] /* synthesis syn_ramstyle="block_ram" */;
                reg [B_W-1:0] q_r;
                if (WIDTH >= 128) begin : g_grp
                    if (bi >= HALF_L) begin : g_hi
                        always @(posedge clk) begin
                            if (ram_we_hi) mem[wr_ptr_hi] <= wr_data[B_LO +: B_W];
                            if (ram_re_hi) q_r            <= mem[ra_hi];
                        end
                    end else begin : g_lo
                        always @(posedge clk) begin
                            if (ram_we_lo) mem[wr_ptr] <= wr_data[B_LO +: B_W];
                            if (ram_re_lo) q_r         <= mem[ra_lo];
                        end
                    end
                end else begin : g_one
                    always @(posedge clk) begin
                        if (ram_we_lo) mem[wr_ptr] <= wr_data[B_LO +: B_W];
                        if (ram_re_lo) q_r         <= mem[ra_lo];
                    end
                end
                assign ram_q[B_LO +: B_W] = q_r;
            end

            // byp_d is only read in the single cycle immediately after byp_v is set
            // (the following cycle reads ram_q via push_d1_q). Unconditional capture
            // removes 265-FF CE fanout from do_wr so it can never steal an LW channel.
            always @(posedge clk) begin
                byp_d <= wr_data;
            end

            always @(posedge clk) begin
                if (!rst_n) byp_v <= 1'b0;
                else        byp_v <= do_wr && (do_rd ? hit_nxt : hit_cur);     // write address == read address of the next cycle
            end

            assign rd_data = byp_v ? byp_d : ram_q;
        end else begin : g_reg
            // ---- flip-flop array: asynchronous read.  The array has no reset (the write enable is
            // qualified by rst_n, as before), so the storage cells are plain enabled flip-flops.
            (* syn_ramstyle = "registers" *)
            reg [WIDTH-1:0] mem [0:DEPTH-1] /* synthesis syn_ramstyle="registers" */;

            always @(posedge clk) begin
                if (rst_n && do_wr) begin
                    mem[wr_ptr] <= wr_data;
                end
            end

            assign rd_data = mem[rd_ptr];
        end
    endgenerate
endmodule
