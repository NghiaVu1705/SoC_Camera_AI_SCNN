// eits_p10_regs_outr - OUTR output (head) ring register block, ENGINE slot 0x280..0x2BF (contract S5.3, Spec D.8).
//
// The head ring pointers live in the engine datapath (eits_p10_head_writer: ring_wr_ptr / ring_rd_ptr are monotonic
// 32-bit byte counters, ring_free_bytes = RING_SIZE - (wr - rd)); they are in the same clock domain as this block, so
// nothing crosses.  The firmware releases a record with ACK = 32 + padded payload bytes: the block pulses
// ring_ack_valid with ring_ack_len for one cycle (the head writer adds it to rd_ptr).  An ACK larger than the used
// bytes (wr_ptr - rd_ptr) sets ACK_ERR and is NOT forwarded (the head writer would ignore it, but an ack_valid pulse
// restarts its space-wait watchdog, so a wrong ACK must not reach it).  len == 0 is forwarded (a no-op).
//
//   off   name     acc      reset        notes
//   0x280 BASE     RO       0x1030_0000  OUT_RING_BASE parameter
//   0x284 SIZE     RO       0x0010_0000  RING_SIZE parameter
//   0x288 ACK      WO       -            write len; reads 0
//   0x28C WR_PTR   RO       0            ring_wr_ptr[31:0]
//   0x290 RD_PTR   RO       0            ring_rd_ptr[31:0]
//   0x294 FREE     RO       0x0010_0000  ring_free_bytes[31:0]
//   0x298 STATUS   RO/W1C   0x0000_0001  [0] EMPTY (wr == rd) [1] FULL (free == 0) [2] ACK_ERR (W1C)
//   0x29C COMMITS  RO       0            saturating count of ring_wr_ptr changes = committed head records
//
// A commit is a change of ring_wr_ptr, except the datapath reset (CTRL.SOFT_RESET) that clears both pointers in the
// same cycle (wr_ptr and rd_ptr both 0 after a change): that is not a committed record.  head_commit_evt is the
// 1-cycle registered event (IRQX_CAUSE[0], S5.5).  prdata is a combinational function of paddr and the registers.
module eits_p10_regs_outr #(
    parameter [31:0] OUT_RING_BASE = 32'h1030_0000,
    parameter [31:0] RING_SIZE     = 32'h0010_0000
) (
    input  wire        clk,
    input  wire        rst_n,

    // APB slave (eits_p10_apb_dec outr_psel; paddr = block offset)
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [5:0]  paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
    output wire        pready,
    output wire        pslverr,

    // engine head ring (eits_engine_top_full ring_* ports, FP2)
    input  wire [31:0] ring_wr_ptr,
    input  wire [31:0] ring_rd_ptr,
    input  wire [31:0] ring_free_bytes,
    output reg         ring_ack_valid,
    output reg  [31:0] ring_ack_len,

    // event for IRQX_CAUSE[0] (1-cycle pulse, one per committed head record)
    output wire        head_commit_evt
);
    localparam [5:0] A_BASE = 6'h00, A_SIZE = 6'h04, A_ACK = 6'h08, A_WR_PTR = 6'h0C, A_RD_PTR = 6'h10,
                     A_FREE = 6'h14, A_STATUS = 6'h18, A_COMMITS = 6'h1C;

    assign pready  = 1'b1;
    assign pslverr = 1'b0;

    wire wr_en     = psel & penable & pwrite;
    wire wr_ack    = wr_en & (paddr == A_ACK);
    wire wr_status = wr_en & (paddr == A_STATUS);

    reg [31:0] wr_q;              // ring_wr_ptr one cycle ago
    reg        commit_q;          // registered commit event
    reg        ack_err_r;
    reg [31:0] commits_r;

    // ---------------------------------------------------------------- ACK (pre-check against the used bytes)
    wire [31:0] used   = ring_wr_ptr - ring_rd_ptr;
    wire        ack_ok = (pwdata <= used);

    // ---------------------------------------------------------------- commit detection
    wire wr_changed = (ring_wr_ptr != wr_q);
    wire ptr_clear  = (ring_wr_ptr == 32'd0) && (ring_rd_ptr == 32'd0);     // datapath reset: both pointers cleared
    wire commit_now = wr_changed & ~ptr_clear;

    assign head_commit_evt = commit_q;

    always @(posedge clk) begin
        if (!rst_n) begin
            wr_q           <= ring_wr_ptr;
            commit_q       <= 1'b0;
            ack_err_r      <= 1'b0;
            commits_r      <= 32'd0;
            ring_ack_valid <= 1'b0;
            ring_ack_len   <= 32'd0;
        end else begin
            wr_q           <= ring_wr_ptr;
            commit_q       <= commit_now;
            ring_ack_valid <= 1'b0;
            if (wr_ack && ack_ok) begin
                ring_ack_valid <= 1'b1;
                ring_ack_len   <= pwdata;
            end
            // a new error wins over a simultaneous clear
            if (wr_ack && !ack_ok)  ack_err_r <= 1'b1;
            else if (wr_status && pwdata[2]) ack_err_r <= 1'b0;
            if (commit_q && !(&commits_r)) commits_r <= commits_r + 32'd1;
        end
    end

    // ---------------------------------------------------------------- read mux
    wire empty = (ring_wr_ptr == ring_rd_ptr);
    wire full  = (ring_free_bytes == 32'd0);

    always @(*) begin
        prdata = 32'd0;
        case (paddr)
            A_BASE:    prdata = OUT_RING_BASE;
            A_SIZE:    prdata = RING_SIZE;
            A_WR_PTR:  prdata = ring_wr_ptr;
            A_RD_PTR:  prdata = ring_rd_ptr;
            A_FREE:    prdata = ring_free_bytes;
            A_STATUS:  prdata = {29'd0, ack_err_r, full, empty};
            A_COMMITS: prdata = commits_r;
            default:   prdata = 32'd0;
        endcase
    end
endmodule
