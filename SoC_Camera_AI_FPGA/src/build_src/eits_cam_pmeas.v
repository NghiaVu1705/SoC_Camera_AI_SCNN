// eits_cam_pmeas - PCLK frequency measurement and PCLK-alive detector (hclk domain side).
//
// The camera PCLK domain keeps a free-running 20-bit counter of PCLK edges and publishes it in Gray
// code (only one bit changes per PCLK edge). Here the Gray bus passes through a 2-flip-flop
// synchroniser per bit (never as a raw multi-bit binary bus), is converted back to binary, and the
// binary value is sampled once per measurement window = WINDOW hclk cycles (50_000 cycles at 50 MHz
// = 1 ms). The difference between two consecutive samples (modulo 2^20) is the number of PCLK edges in
// exactly one window, i.e. the PCLK frequency in kHz. 20 bits cover up to 1048 MHz (84 MHz needs 17).
//
// khz   = PCLK_KHZ register value (0 when the PCLK does not run)
// alive = 1 when the last window counted at least ALIVE_MIN_KHZ edges (default 100 kHz: rejects
//         noise on a floating PCLK pad, accepts every real sensor mode)
module eits_cam_pmeas #(
    parameter integer WINDOW        = 50_000,
    parameter [19:0]  ALIVE_MIN_KHZ = 20'd100
) (
    input  wire        hclk,
    input  wire        hresetn,
    input  wire [19:0] pclk_gray,     // from the PCLK domain (Gray coded, asynchronous)
    output reg  [19:0] khz,
    output reg         alive
);
    localparam [31:0] WLAST_W = WINDOW - 1;
    localparam [15:0] WLAST   = WLAST_W[15:0];

    reg [19:0] g1, g2;                // Gray synchroniser stages
    reg [19:0] gs;                    // Gray sample taken at the window end
    reg        upd;                   // 1 cycle after the sample: gs is stable, bin / delta are valid
    reg [19:0] prev;                  // binary sample at the previous window end
    reg [15:0] wcnt;

    // Gray -> binary as a log-depth XOR prefix (bin[i] = XOR of gray[19:i])
    function [19:0] gray2bin;
        input [19:0] g;
        reg [19:0] b;
        begin
            b = g;
            b = b ^ (b >> 1);
            b = b ^ (b >> 2);
            b = b ^ (b >> 4);
            b = b ^ (b >> 8);
            b = b ^ (b >> 16);
            gray2bin = b;
        end
    endfunction

    wire [19:0] bin   = gray2bin(gs);
    wire [19:0] delta = bin - prev;   // modulo 2^20

    always @(posedge hclk) begin
        if (!hresetn) begin
            g1    <= 20'd0;
            g2    <= 20'd0;
            gs    <= 20'd0;
            upd   <= 1'b0;
            prev  <= 20'd0;
            wcnt  <= 16'd0;
            khz   <= 20'd0;
            alive <= 1'b0;
        end else begin
            g1  <= pclk_gray;
            g2  <= g1;
            upd <= 1'b0;
            if (wcnt == WLAST) begin
                wcnt <= 16'd0;
                gs   <= g2;           // sample every WINDOW cycles exactly
                upd  <= 1'b1;
            end else begin
                wcnt <= wcnt + 16'd1;
            end
            if (upd) begin
                prev  <= bin;
                khz   <= delta;
                alive <= (delta >= ALIVE_MIN_KHZ);
            end
        end
    end
endmodule
