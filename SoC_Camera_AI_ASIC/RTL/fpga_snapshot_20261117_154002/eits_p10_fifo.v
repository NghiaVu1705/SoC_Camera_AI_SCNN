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

    assign wr_ready = (count != DEPTH);
    assign rd_valid = (count != 0);
    assign level    = count;
    assign empty    = (count == 0);
    assign full     = (count == DEPTH);

    wire do_wr = wr_valid && wr_ready;
    wire do_rd = rd_valid && rd_ready;

    always @(posedge clk) begin
        if (!rst_n) begin
            wr_ptr <= {AW{1'b0}};
            rd_ptr <= {AW{1'b0}};
            count  <= {(AW+1){1'b0}};
        end else begin
            if (do_wr) begin
                wr_ptr <= wr_ptr + 1'b1;
            end
            if (do_rd) begin
                rd_ptr <= rd_ptr + 1'b1;
            end
            case ({do_wr, do_rd})
                2'b10: count <= count + 1'b1;
                2'b01: count <= count - 1'b1;
                default: count <= count;
            endcase
        end
    end

    generate
        if (USE_BRAM != 0) begin : g_bram
            // ---- block RAM: synchronous read, FWFT by look-ahead address + previous-write bypass.
            // The array has no reset and no read enable; the write enable is still qualified by rst_n.
            (* syn_ramstyle = "block_ram" *)
            reg [WIDTH-1:0] mem [0:DEPTH-1] /* synthesis syn_ramstyle="block_ram" */;
            reg [WIDTH-1:0] ram_q;     // RAM output register: contents of the array at ra, before this cycle's write
            reg [WIDTH-1:0] byp_d;     // word presented at wr_data in the previous cycle (no reset: observed only while byp_v)
            reg             byp_v;     // that word is the head word and the RAM output is not valid for it

            // read pointer of the next cycle.  The late handshake input (do_rd) only selects between two
            // register-derived values, so it is one LUT level from the RAM address and from byp_v.
            wire [AW-1:0] rd_ptr_p1 = rd_ptr + 1'b1;
            wire [AW-1:0] ra        = do_rd ? rd_ptr_p1 : rd_ptr;
            wire          hit_cur   = (wr_ptr == rd_ptr);
            wire          hit_nxt   = (wr_ptr == rd_ptr_p1);

            always @(posedge clk) begin
                if (rst_n && do_wr) begin
                    mem[wr_ptr] <= wr_data;
                end
                ram_q <= mem[ra];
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
