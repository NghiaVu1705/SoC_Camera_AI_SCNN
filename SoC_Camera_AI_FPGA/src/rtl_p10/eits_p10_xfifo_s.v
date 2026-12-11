// eits_p10_xfifo_s - synchronous first-word-fall-through FIFO of the engine crossing (P10 WP-GLUE, contract S3.1 item 4, S3.3).
//
// Parameters
//   WIDTH   payload bits
//   AW      address bits, capacity = 2**AW words (AW >= 1)
//   STYLE   0 = flip-flop array (syn_ramstyle "registers", combinational read multiplexer)
//           1 = block RAM (syn_ramstyle "block_ram", synchronous read, no reset of the array)
//           MR-3: choose 1 iff WIDTH x 2**AW >= 380 x ceil(WIDTH/36), else 0.  No "distributed_ram" (GW5AST-138B has no SSRAM).
//   HEAD_REG (STYLE 0 only, default 0) 1 = the head word lives in a register (loaded from the array or by bypass from wr_data), so that
//           rd_data is a flop output instead of the output of the read multiplexer: the consumer's logic starts at a register.  Same
//           ports and cycle behaviour; it costs WIDTH flip-flops and is meant for narrow control FIFOs (tracking, owner, order queue).
//
// Ports
//   wr_valid / wr_ready / wr_data   the word is taken in a cycle with wr_valid && wr_ready
//   rd_valid / rd_ready / rd_data   FWFT: rd_valid = not empty, rd_data = oldest word; consumed with rd_valid && rd_ready
//   level[AW:0], empty, full        registered occupancy (flop outputs); wr_ready = ~full, rd_valid = ~empty
//
// Both styles are CYCLE-IDENTICAL on every port (wr_ready, rd_valid, rd_data while rd_valid, level, empty, full): a word written
// into an empty FIFO is visible at rd_valid / rd_data in the next cycle in both.  STYLE 1 achieves that with a bypass: the block RAM
// is read through a registered output (head), a word written while the RAM holds nothing and the head slot is free (or being
// popped) goes into the bypass register byp instead of the RAM, so the RAM is never read in the cycle in which the same address is
// written (no read-during-write behaviour of the vendor cell is relied upon: fetch needs mc != 0, i.e. a word written at least one
// cycle earlier, and the write pointer differs from the fetch pointer whenever the RAM is neither empty nor full).
//   invariants (STYLE 1): the head word is in the bypass register (byp_v = 1) or, otherwise, in the RAM output register (level != 0);
//   the RAM holds the other level - 1 words (mc), so level = mc + (level != 0).
//
// Reset: synchronous, rst_n (control state only; the array, head and byp are not reset).
//
// Verification hook: the RAM of STYLE 1 is the module eits_p10_xfifo_s_ram, instantiated through the macro EITS_XFIFO_S_RAM
//   (default eits_p10_xfifo_s_ram); the unit testbench re-defines it to run this control logic over the vendor SDPB cell (prim_sim.v).

`default_nettype none

`ifndef EITS_XFIFO_S_RAM
`define EITS_XFIFO_S_RAM eits_p10_xfifo_s_ram
`endif

// Simple dual-port block RAM image, one clock: write port, synchronous read with a clock-enabled output register.
module eits_p10_xfifo_s_ram #(
    parameter integer WIDTH = 8,
    parameter integer AW    = 2
) (
    input  wire             clk,
    input  wire             we,
    input  wire [AW-1:0]    waddr,
    input  wire [WIDTH-1:0] wdata,
    input  wire             re,
    input  wire [AW-1:0]    raddr,
    output reg  [WIDTH-1:0] rdata
);
    (* syn_ramstyle = "block_ram" *) reg [WIDTH-1:0] mem [0:(1<<AW)-1];

    always @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        if (re) rdata <= mem[raddr];
    end
endmodule

module eits_p10_xfifo_s #(
    parameter integer WIDTH = 8,
    parameter integer AW    = 5,
    parameter integer STYLE = 0,
    parameter integer HEAD_REG = 0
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
    localparam [AW:0] FULL_CNT = {1'b1, {AW{1'b0}}};          // 2**AW
    localparam [AW:0] ONE      = {{AW{1'b0}}, 1'b1};

    generate
        if (AW < 1) begin : g_bad_aw
            initial begin
                $display("ERROR: eits_p10_xfifo_s AW must be >= 1");
                $finish;
            end
        end
        if (STYLE != 0 && STYLE != 1) begin : g_bad_style
            initial begin
                $display("ERROR: eits_p10_xfifo_s STYLE must be 0 (flip-flops) or 1 (block RAM)");
                $finish;
            end
        end
        if (HEAD_REG != 0 && STYLE != 0) begin : g_bad_head
            initial begin
                $display("ERROR: eits_p10_xfifo_s HEAD_REG needs STYLE 0");
                $finish;
            end
        end
    endgenerate

    // ---------------------------------------------------------------- occupancy (common to both styles)
    reg [AW:0] cnt;
    reg        empty_q;
    reg        full_q;
    wire       wr = wr_valid & ~full_q;
    wire       rd = ~empty_q & rd_ready;

    // occupancy: written so that the level / flag flops see the (late) read strobe only through their clock enable
    wire       ch = wr ^ rd;
    always @(posedge clk) begin
        if (!rst_n) begin
            cnt     <= {(AW+1){1'b0}};
            empty_q <= 1'b1;
            full_q  <= 1'b0;
        end else if (ch) begin
            cnt     <= wr ? (cnt + ONE) : (cnt - ONE);
            empty_q <= ~wr & (cnt == ONE);                    // a read of the last word empties the FIFO, a write never does
            full_q  <= wr & (cnt == (FULL_CNT - ONE));        // a write of the last free slot fills it, a read never does
        end
    end
    assign wr_ready = ~full_q;
    assign rd_valid = ~empty_q;
    assign level    = cnt;
    assign empty    = empty_q;
    assign full     = full_q;

    generate
        if (STYLE == 0 && HEAD_REG == 0) begin : g_ff
            // ---------------------------------------------------------------- flip-flop array, combinational read
            (* syn_ramstyle = "registers" *) reg [WIDTH-1:0] mem [0:(1<<AW)-1];
            reg [AW-1:0] wp;
            reg [AW-1:0] rp;

            always @(posedge clk) begin
                if (wr) mem[wp] <= wr_data;
            end
            always @(posedge clk) begin
                if (!rst_n) begin
                    wp <= {AW{1'b0}};
                    rp <= {AW{1'b0}};
                end else begin
                    if (wr) wp <= wp + 1'b1;
                    if (rd) rp <= rp + 1'b1;
                end
            end
            assign rd_data = mem[rp];
        end else if (STYLE == 0) begin : g_head
            // ---------------------------------------------------------------- flip-flop array + registered head word
            (* syn_ramstyle = "registers" *) reg [WIDTH-1:0] mem [0:(1<<AW)-1];
            reg [AW-1:0]    wp;                          // next array write slot
            reg [AW-1:0]    rp;                          // next array fetch slot
            reg [AW:0]      mc;                          // words stored in the array only
            reg [WIDTH-1:0] hd;                          // head word register
            wire mc_nz     = (mc != {(AW+1){1'b0}});
            wire head_free = empty_q | rd;               // the head slot is empty or is being popped now
            wire fetch     = head_free & mc_nz;          // oldest array word -> head
            wire bypass    = wr & head_free & ~mc_nz;    // the array holds nothing: the new word becomes the head directly
            wire to_mem    = wr & ~bypass;

            always @(posedge clk) begin
                if (to_mem) mem[wp] <= wr_data;
            end
            always @(posedge clk) begin
                if (fetch)       hd <= mem[rp];
                else if (bypass) hd <= wr_data;
            end
            always @(posedge clk) begin
                if (!rst_n) begin
                    wp <= {AW{1'b0}};
                    rp <= {AW{1'b0}};
                    mc <= {(AW+1){1'b0}};
                end else begin
                    if (to_mem) wp <= wp + 1'b1;
                    if (fetch)  rp <= rp + 1'b1;
                    if (to_mem ^ fetch) mc <= to_mem ? (mc + ONE) : (mc - ONE);
                end
            end
            assign rd_data = hd;
        end else begin : g_bram
            // ---------------------------------------------------------------- block RAM + registered head + bypass register
            reg [AW-1:0]       wp;                       // next RAM write slot
            reg [AW-1:0]       fp;                       // next RAM fetch slot
            reg [AW:0]         mc;                       // words stored in the RAM only
            reg                byp_v;                    // the bypass register holds the head word (else the RAM output register does)
            reg [WIDTH-1:0]    byp;
            wire [WIDTH-1:0]   head;

            wire mc_nz     = (mc != {(AW+1){1'b0}});
            wire head_free = empty_q | rd;               // the head slot is empty or is being popped now
            wire fetch     = head_free & mc_nz;          // oldest RAM word -> head register
            wire bypass    = wr & head_free & ~mc_nz;    // RAM holds nothing: the new word becomes the head directly
            wire to_mem    = wr & ~bypass;

            `EITS_XFIFO_S_RAM #(.WIDTH(WIDTH), .AW(AW)) u_ram (
                .clk(clk), .we(to_mem), .waddr(wp), .wdata(wr_data),
                .re(fetch), .raddr(fp), .rdata(head));

            always @(posedge clk) begin
                if (!rst_n) begin
                    wp     <= {AW{1'b0}};
                    fp     <= {AW{1'b0}};
                    mc     <= {(AW+1){1'b0}};
                    byp_v  <= 1'b0;
                end else begin
                    if (to_mem) wp <= wp + 1'b1;
                    if (fetch)  fp <= fp + 1'b1;
                    if (to_mem ^ fetch) mc <= to_mem ? (mc + ONE) : (mc - ONE);
                    byp_v  <= bypass ? 1'b1 : (head_free ? 1'b0 : byp_v);
                end
            end
            always @(posedge clk) begin
                if (bypass) byp <= wr_data;
            end
            assign rd_data = byp_v ? byp : head;
        end
    endgenerate
endmodule
`default_nettype wire
