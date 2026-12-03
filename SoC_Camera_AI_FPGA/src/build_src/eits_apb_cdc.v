// eits_apb_cdc - one register access from a source clock domain (AHB, 50 MHz) to an APB slave in
// a destination clock domain (clk_neural), using a 4-phase level handshake.
//
// Why 4-phase: it re-synchronises by itself after a reset of either domain (a toggle scheme can
// replay an old request when the destination comes out of reset). Latency is a few cycles of each
// clock, irrelevant for register access.
//
// Data crossing rule: s_addr/s_write/s_wdata are captured into source-domain registers BEFORE the
// request level rises and are not changed until the response is consumed; d_rdata/d_err are
// registered in the destination domain BEFORE the ack level rises and not changed until the request
// level falls. The multi-bit buses are therefore stable whenever the other domain samples them;
// the SDC marks the two clocks asynchronous (no timing check on these paths).
module eits_apb_cdc (
    // source domain (AHB)
    input  wire        s_clk,
    input  wire        s_rst_n,
    input  wire        s_req,         // 1-cycle pulse; ignored while s_busy
    input  wire        s_write,
    input  wire [11:0] s_addr,
    input  wire [31:0] s_wdata,
    output wire        s_busy,
    output reg         s_done,        // 1-cycle pulse when the response is valid
    output reg  [31:0] s_rdata,
    output reg         s_err,

    // destination domain (APB master toward eits_engine_top)
    input  wire        d_clk,
    input  wire        d_rst_n,
    output reg         psel,
    output reg         penable,
    output reg         pwrite,
    output reg  [11:0] paddr,
    output reg  [31:0] pwdata,
    input  wire [31:0] prdata,
    input  wire        pready,
    input  wire        pslverr
);
    // ---------------------------------------------------------------- source side
    reg         req_lvl;
    reg         ack_s1, ack_s2;
    reg         a_write;
    reg  [11:0] a_addr;
    reg  [31:0] a_wdata;
    // destination-side state, declared here because the source side reads it
    reg         ack_lvl;
    reg  [31:0] d_rdata;
    reg         d_err;

    assign s_busy = req_lvl | ack_s2;

    always @(posedge s_clk) begin
        if (!s_rst_n) begin
            req_lvl <= 1'b0;
            ack_s1  <= 1'b0;
            ack_s2  <= 1'b0;
            s_done  <= 1'b0;
            s_rdata <= 32'd0;
            s_err   <= 1'b0;
        end else begin
            ack_s1 <= ack_lvl;
            ack_s2 <= ack_s1;
            s_done <= 1'b0;
            if (s_req && !s_busy) begin
                a_write <= s_write;
                a_addr  <= s_addr;
                a_wdata <= s_wdata;
                req_lvl <= 1'b1;
            end else if (req_lvl && ack_s2) begin
                s_rdata <= d_rdata;
                s_err   <= d_err;
                s_done  <= 1'b1;
                req_lvl <= 1'b0;
            end
        end
    end

    // ---------------------------------------------------------------- destination side
    reg         req_d1, req_d2;
    reg  [1:0]  dst;
    localparam [1:0] D_IDLE = 2'd0, D_SETUP = 2'd1, D_ACCESS = 2'd2, D_WAITLOW = 2'd3;

    always @(posedge d_clk) begin
        if (!d_rst_n) begin
            req_d1  <= 1'b0;
            req_d2  <= 1'b0;
            ack_lvl <= 1'b0;
            dst     <= D_IDLE;
            psel    <= 1'b0;
            penable <= 1'b0;
            pwrite  <= 1'b0;
            paddr   <= 12'd0;
            pwdata  <= 32'd0;
            d_rdata <= 32'd0;
            d_err   <= 1'b0;
        end else begin
            req_d1 <= req_lvl;
            req_d2 <= req_d1;
            case (dst)
                D_IDLE: begin
                    if (req_d2 && !ack_lvl) begin
                        pwrite  <= a_write;
                        paddr   <= a_addr;
                        pwdata  <= a_wdata;
                        psel    <= 1'b1;
                        penable <= 1'b0;
                        dst     <= D_SETUP;
                    end
                end
                D_SETUP: begin
                    penable <= 1'b1;
                    dst     <= D_ACCESS;
                end
                D_ACCESS: begin
                    if (pready) begin
                        d_rdata <= prdata;
                        d_err   <= pslverr;
                        psel    <= 1'b0;
                        penable <= 1'b0;
                        ack_lvl <= 1'b1;
                        dst     <= D_WAITLOW;
                    end
                end
                D_WAITLOW: begin
                    if (!req_d2) begin
                        ack_lvl <= 1'b0;
                        dst     <= D_IDLE;
                    end
                end
            endcase
        end
    end
endmodule
