`timescale 1ns/1ps
// Behavioural stand-in for the (encrypted) RiscV_AE350_SOC_Top: same ports; EXTS_HCLK/EXTS_HRSTN and
// DDR_HCLK/DDR_HRSTN derived like the hard macro, plus AHB master tasks on the EXTS and DDR_H ports so a
// testbench can play the role of the firmware (call dut.u_ae350.exts_rd32(...), exts_wr32(...), ddr_probe(...)).
module RiscV_AE350_SOC_Top (
    inout FLASH_SPI_CSN, inout FLASH_SPI_MISO, inout FLASH_SPI_MOSI, inout FLASH_SPI_CLK,
    inout FLASH_SPI_HOLDN, inout FLASH_SPI_WPN,
    input [63:0] DDR_HRDATA, input DDR_HREADY, input DDR_HRESP,
    output reg [31:0] DDR_HADDR, output [2:0] DDR_HBURST, output [3:0] DDR_HPROT, output [2:0] DDR_HSIZE,
    output reg [1:0] DDR_HTRANS, output [63:0] DDR_HWDATA, output DDR_HWRITE, output DDR_HCLK, output DDR_HRSTN,
    input TCK_IN, input TMS_IN, input TRST_IN, input TDI_IN, output TDO_OUT, output TDO_OE,
    input [15:0] EXT_INT,
    input [31:0] EXTS_HRDATA, input EXTS_HREADYIN, input EXTS_HRESP,
    output reg [31:0] EXTS_HADDR, output [2:0] EXTS_HBURST, output [3:0] EXTS_HPROT, output reg EXTS_HSEL,
    output reg [2:0] EXTS_HSIZE, output reg [1:0] EXTS_HTRANS, output reg [31:0] EXTS_HWDATA,
    output reg EXTS_HWRITE, output EXTS_HCLK, output EXTS_HRSTN,
    input [7:0] DMA_REQ, output [7:0] DMA_ACK,
    input I2C_SCL_IN, input I2C_SDA_IN, output I2C_SCL_OUT, output I2C_SDA_OUT,
    output UART2_TXD, output UART2_RTSN, input UART2_RXD, input UART2_CTSN, input UART2_DCDN,
    input UART2_DSRN, input UART2_RIN, output UART2_DTRN, output UART2_OUT1N, output UART2_OUT2N,
    inout [31:0] GPIO,
    input CORE_CLK, input DDR_CLK, input AHB_CLK, input APB_CLK, input RTC_CLK,
    input POR_RSTN, input HW_RSTN
);
    assign EXTS_HCLK  = AHB_CLK;
    assign EXTS_HRSTN = POR_RSTN & HW_RSTN;
    assign DDR_HCLK   = DDR_CLK;
    assign DDR_HRSTN  = POR_RSTN & HW_RSTN;
    assign EXTS_HBURST = 3'b000; assign EXTS_HPROT = 4'b0011;
    assign DDR_HBURST = 3'b000; assign DDR_HPROT = 4'b0011; assign DDR_HSIZE = 3'b010;
    assign DDR_HWDATA = 64'd0; assign DDR_HWRITE = 1'b0;
    assign TDO_OUT = 1'b0; assign TDO_OE = 1'b0; assign DMA_ACK = 8'd0;
    assign I2C_SCL_OUT = 1'b1; assign I2C_SDA_OUT = 1'b1;
    assign UART2_TXD = 1'b1; assign UART2_RTSN = 1'b1; assign UART2_DTRN = 1'b1;
    assign UART2_OUT1N = 1'b1; assign UART2_OUT2N = 1'b1;

    initial begin
        EXTS_HADDR = 0; EXTS_HSEL = 0; EXTS_HSIZE = 3'b010; EXTS_HTRANS = 2'b00; EXTS_HWDATA = 0; EXTS_HWRITE = 0;
        DDR_HADDR = 0; DDR_HTRANS = 2'b00;
    end

    reg [31:0] q;
    reg        qerr;
    // one non-pipelined EXTS transfer (word); sets q / qerr
    task exts_xfer(input w, input [31:0] a, input [31:0] d, input [2:0] size);
        begin
            @(posedge EXTS_HCLK); #1;
            EXTS_HSEL = 1'b1; EXTS_HTRANS = 2'b10; EXTS_HADDR = a; EXTS_HWRITE = w; EXTS_HSIZE = size;
            @(posedge EXTS_HCLK);
            while (EXTS_HREADYIN !== 1'b1) @(posedge EXTS_HCLK);
            #1; EXTS_HSEL = 1'b0; EXTS_HTRANS = 2'b00; EXTS_HWDATA = d;
            @(posedge EXTS_HCLK);
            while (EXTS_HREADYIN !== 1'b1) @(posedge EXTS_HCLK);
            q = EXTS_HRDATA; qerr = EXTS_HRESP;
            #1;
        end
    endtask
    task exts_wr32(input [31:0] a, input [31:0] d); begin exts_xfer(1'b1, a, d, 3'b010); end endtask
    task exts_rd32(input [31:0] a); begin exts_xfer(1'b0, a, 32'd0, 3'b010); end endtask

    // probe the DDR_H port: one read at address a; returns whether the slave answered with an error
    reg ddr_err;
    task ddr_probe(input [31:0] a);
        begin
            @(posedge DDR_HCLK); #1; DDR_HADDR = a; DDR_HTRANS = 2'b10;
            @(posedge DDR_HCLK);
            while (DDR_HREADY !== 1'b1) @(posedge DDR_HCLK);
            #1; DDR_HTRANS = 2'b00;
            @(posedge DDR_HCLK);
            while (DDR_HREADY !== 1'b1) @(posedge DDR_HCLK);
            ddr_err = DDR_HRESP;
            #1;
        end
    endtask
endmodule
