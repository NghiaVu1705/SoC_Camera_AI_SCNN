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
    reg [19:0] bin_q;                 // Binary sample taken at window end (gray2bin before upd)
    reg        upd;                   // 1 cycle after the sample: gs is stable, bin / delta are valid
    reg [19:0] prev;                  // binary sample at the previous window end
    reg [15:0] wcnt;

    // Gray -> binary as a 4-bit chunked XOR prefix (bin[i] = XOR of gray[19:i]) in <=3 LUT levels
    wire [19:0] g2b_w;
    wire g2b_p4 = ^g2[19:16];
    wire g2b_p3 = ^g2[15:12];
    wire g2b_p2 = ^g2[11:8];
    wire g2b_p1 = ^g2[7:4];
    wire g2b_suf3 = g2b_p4;
    wire g2b_suf2 = g2b_p3 ^ g2b_p4;
    wire g2b_suf1 = g2b_p2 ^ g2b_suf2;
    wire g2b_suf0 = g2b_p1 ^ g2b_suf1;
    assign g2b_w[19] = g2[19];
    assign g2b_w[18] = ^g2[19:18];
    assign g2b_w[17] = ^g2[19:17];
    assign g2b_w[16] = g2b_p4;
    assign g2b_w[15] = g2[15]      ^ g2b_suf3;
    assign g2b_w[14] = (^g2[15:14]) ^ g2b_suf3;
    assign g2b_w[13] = (^g2[15:13]) ^ g2b_suf3;
    assign g2b_w[12] = g2b_p3      ^ g2b_suf3;
    assign g2b_w[11] = g2[11]      ^ g2b_suf2;
    assign g2b_w[10] = (^g2[11:10]) ^ g2b_suf2;
    assign g2b_w[9]  = (^g2[11:9])  ^ g2b_suf2;
    assign g2b_w[8]  = g2b_p2      ^ g2b_suf2;
    assign g2b_w[7]  = g2[7]       ^ g2b_suf1;
    assign g2b_w[6]  = (^g2[7:6])  ^ g2b_suf1;
    assign g2b_w[5]  = (^g2[7:5])  ^ g2b_suf1;
    assign g2b_w[4]  = g2b_p1      ^ g2b_suf1;
    assign g2b_w[3]  = g2[3]       ^ g2b_suf0;
    assign g2b_w[2]  = (^g2[3:2])  ^ g2b_suf0;
    assign g2b_w[1]  = (^g2[3:1])  ^ g2b_suf0;
    assign g2b_w[0]  = (^g2[3:0])  ^ g2b_suf0;

    wire [19:0] delta = bin_q - prev; // modulo 2^20

    always @(posedge hclk) begin
        if (!hresetn) begin
            g1    <= 20'd0;
            g2    <= 20'd0;
            bin_q <= 20'd0;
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
                bin_q <= g2b_w;       // sample and decode every WINDOW cycles
                upd   <= 1'b1;
            end else begin
                wcnt <= wcnt + 16'd1;
            end
            if (upd) begin
                prev  <= bin_q;
                khz   <= delta;
                alive <= (delta >= ALIVE_MIN_KHZ);
            end
        end
    end
endmodule
