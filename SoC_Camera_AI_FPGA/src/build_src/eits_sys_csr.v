// eits_sys_csr - small SYS register block at 0xE801_0000 (AHB 50 MHz domain).
// Offsets (word access): 00 ID, 04 BUILD, 08 CLK_INFO, 0C STATUS, 10 SCRATCH0, 14 SCRATCH1,
// 18 LED, 1C UPTIME, 20 FEATURES. See hardware/fpga/soc/ENGINE_CSR_V0.md section 3.
// Reads are combinational from registers (the AHB slave samples them one cycle after sys_addr
// is registered); writes happen on sys_wr. sys_err = unmapped offset, or write to a RO register.
module eits_sys_csr #(
    parameter [31:0] BUILD_ID    = 32'd20261107,
    parameter [15:0] NEURAL_MHZ  = 16'd50,
    parameter [15:0] AHB_MHZ     = 16'd50,
    parameter [3:0]  FEATURES    = 4'b0001    // [0] engine slice [1] DDR3 [2] camera [3] HDMI
) (
    input  wire        hclk,
    input  wire        hresetn,
    input  wire        sys_wr,
    input  wire [7:0]  sys_addr,
    input  wire [31:0] sys_wdata,
    output reg  [31:0] sys_rdata,
    output wire        sys_err,

    input  wire [3:0]  status_in,     // [0] AE350 PLL lock, [1] neural PLL lock, [2] DDR calib, [3] camera alive
    output wire [4:0]  led_value,
    output wire        led_override
);
    reg [31:0] scratch0, scratch1;
    reg [4:0]  led_q;
    reg        led_ovr_q;
    reg [31:0] uptime;

    wire a_id   = (sys_addr == 8'h00);
    wire a_bld  = (sys_addr == 8'h04);
    wire a_clk  = (sys_addr == 8'h08);
    wire a_sts  = (sys_addr == 8'h0C);
    wire a_s0   = (sys_addr == 8'h10);
    wire a_s1   = (sys_addr == 8'h14);
    wire a_led  = (sys_addr == 8'h18);
    wire a_up   = (sys_addr == 8'h1C);
    wire a_feat = (sys_addr == 8'h20);

    wire mapped = a_id | a_bld | a_clk | a_sts | a_s0 | a_s1 | a_led | a_up | a_feat;
    wire writable = a_s0 | a_s1 | a_led;
    assign sys_err = !mapped || (sys_wr && !writable);

    always @* begin
        sys_rdata = 32'd0;
        if      (a_id)   sys_rdata = 32'h5359_5331;
        else if (a_bld)  sys_rdata = BUILD_ID;
        else if (a_clk)  sys_rdata = {AHB_MHZ, NEURAL_MHZ};
        else if (a_sts)  sys_rdata = {28'd0, status_in};
        else if (a_s0)   sys_rdata = scratch0;
        else if (a_s1)   sys_rdata = scratch1;
        else if (a_led)  sys_rdata = {23'd0, led_ovr_q, 3'd0, led_q};
        else if (a_up)   sys_rdata = uptime;
        else if (a_feat) sys_rdata = {28'd0, FEATURES};
    end

    always @(posedge hclk) begin
        if (!hresetn) begin
            scratch0  <= 32'd0;
            scratch1  <= 32'd0;
            led_q     <= 5'd0;
            led_ovr_q <= 1'b0;
            uptime    <= 32'd0;
        end else begin
            uptime <= uptime + 32'd1;
            if (sys_wr) begin
                if (a_s0)  scratch0 <= sys_wdata;
                if (a_s1)  scratch1 <= sys_wdata;
                if (a_led) begin led_q <= sys_wdata[4:0]; led_ovr_q <= sys_wdata[8]; end
            end
        end
    end

    assign led_value    = led_q;
    assign led_override = led_ovr_q;
endmodule
