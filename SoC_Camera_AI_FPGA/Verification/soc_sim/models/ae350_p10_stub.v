`timescale 1ns/1ps
// P10 simulation stand-in for RiscV_AE350_SOC_Top (preserves ae350_stub.v untouched for V2).
// Extends EXTS AHB tasks with full 32/64-bit DDR_H read/write tasks so VI-11 and VI-13
// can exercise CPU DDR transfers through eits_p10_ddr_h_guard + eits_p10_ddr_hub.
module RiscV_AE350_SOC_Top (
    inout FLASH_SPI_CSN, inout FLASH_SPI_MISO, inout FLASH_SPI_MOSI, inout FLASH_SPI_CLK,
    inout FLASH_SPI_HOLDN, inout FLASH_SPI_WPN,
    input [63:0] DDR_HRDATA, input DDR_HREADY, input DDR_HRESP,
    output reg [31:0] DDR_HADDR, output [2:0] DDR_HBURST, output [3:0] DDR_HPROT, output reg [2:0] DDR_HSIZE,
    output reg [1:0] DDR_HTRANS, output reg [63:0] DDR_HWDATA, output reg DDR_HWRITE, output DDR_HCLK, output DDR_HRSTN,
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
    assign DDR_HBURST  = 3'b000; assign DDR_HPROT  = 4'b0011;
    assign TDO_OUT = 1'b0; assign TDO_OE = 1'b0; assign DMA_ACK = 8'd0;
    assign I2C_SCL_OUT = 1'b1; assign I2C_SDA_OUT = 1'b1;
    assign UART2_TXD = 1'b1; assign UART2_RTSN = 1'b1; assign UART2_DTRN = 1'b1;
    assign UART2_OUT1N = 1'b1; assign UART2_OUT2N = 1'b1;

    initial begin
        EXTS_HADDR = 0; EXTS_HSEL = 0; EXTS_HSIZE = 3'b010; EXTS_HTRANS = 2'b00; EXTS_HWDATA = 0; EXTS_HWRITE = 0;
        DDR_HADDR = 0; DDR_HSIZE = 3'b010; DDR_HTRANS = 2'b00; DDR_HWDATA = 64'd0; DDR_HWRITE = 1'b0;
    end

    reg [31:0] q;
    reg        qerr;
    // Non-pipelined EXTS transfer (word); sets q / qerr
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

    reg [63:0] ddr_q;
    reg [31:0] ddr_q32;
    reg        ddr_err;
    // Non-pipelined DDR_H AHB64 transfer (32-bit or 64-bit read/write); sets ddr_q / ddr_q32 / ddr_err
    task ddr_xfer(input w, input [31:0] a, input [63:0] d, input [2:0] size);
        begin
            @(posedge DDR_HCLK); #1;
            DDR_HADDR = a; DDR_HTRANS = 2'b10; DDR_HWRITE = w; DDR_HSIZE = size;
            @(posedge DDR_HCLK);
            while (DDR_HREADY !== 1'b1) @(posedge DDR_HCLK);
            #1; DDR_HTRANS = 2'b00; DDR_HWRITE = 1'b0; DDR_HWDATA = d;
            @(posedge DDR_HCLK);
            while (DDR_HREADY !== 1'b1) @(posedge DDR_HCLK);
            ddr_q   = DDR_HRDATA;
            ddr_q32 = a[2] ? DDR_HRDATA[63:32] : DDR_HRDATA[31:0];
            ddr_err = DDR_HRESP;
            #1;
        end
    endtask
    task ddr_wr64(input [31:0] a, input [63:0] d); begin ddr_xfer(1'b1, a, d, 3'b011); end endtask
    task ddr_rd64(input [31:0] a); begin ddr_xfer(1'b0, a, 64'd0, 3'b011); end endtask
    task ddr_wr32(input [31:0] a, input [31:0] d); begin ddr_xfer(1'b1, a, {d, d}, 3'b010); end endtask
    task ddr_rd32(input [31:0] a); begin ddr_xfer(1'b0, a, 64'd0, 3'b010); end endtask
    task ddr_probe(input [31:0] a); begin ddr_xfer(1'b0, a, 64'd0, 3'b010); end endtask
endmodule
