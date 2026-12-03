// copied verbatim from the predecessor project (Hardware/FPGA/src/ov5640_cfg.v), origin: Sipeed/Gowin cam2dvi example with local fixes
//==============================================================================
// ov5640_cfg.v -- walks the register look-up table into the sensor over I2C.
//
// Ported from the TestCamera build that was observed working on the same Tang
// Mega 138K Pro Dock + Sipeed Pmod DVP setup.  Compared with the original
// i2c_config sequencer this adds a start gate and a watchdog/recovery path so a
// missing sensor or stuck bus cannot wedge the configuration FSM forever.
//==============================================================================
`timescale 1ns/1ps
`default_nettype none

module ov5640_cfg #(
    parameter integer LUT_AW    = 10,
    parameter [LUT_AW-1:0] DELAY_IDX = 1,
    parameter integer DELAY_CYC = 500_000,
    parameter integer WDT_CYC   = 62_500
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    input  wire [15:0] clk_div_cnt,

    output reg  [LUT_AW-1:0] lut_index,
    input  wire [7:0]  lut_dev_addr,
    input  wire [15:0] lut_reg_addr,
    input  wire [7:0]  lut_reg_data,

    output reg         error,
    output wire        done,

    inout  wire        i2c_scl,
    inout  wire        i2c_sda
);

    wire scl_pad_i, scl_pad_o, scl_padoen_o;
    wire sda_pad_i, sda_pad_o, sda_padoen_o;

    assign sda_pad_i = i2c_sda;
    assign i2c_sda   = ~sda_padoen_o ? sda_pad_o : 1'bz;
    assign scl_pad_i = i2c_scl;
    assign i2c_scl   = ~scl_padoen_o ? scl_pad_o : 1'bz;

    reg        i2c_write_req;
    wire       i2c_write_req_ack;
    wire       err;

    localparam [2:0] S_IDLE  = 3'd0,
                     S_CHECK = 3'd1,
                     S_WRITE = 3'd2,
                     S_DELAY = 3'd3,
                     S_DONE  = 3'd4,
                     S_ABORT = 3'd5;

    reg [2:0]  state;
    reg [31:0] dly;
    reg [31:0] wdt;
    reg [3:0]  abort_cnt;
    reg        abort_to_delay;

    assign done = (state == S_DONE);

    // i2c_master_bit_ctrl can intentionally stop its divider while waiting for
    // a stretched SCL.  Resetting the master in S_ABORT releases both pads and
    // guarantees that a physical bus fault cannot freeze this sequencer.
    // The inherited controller deliberately uses this reset asynchronously in
    // its transaction shell and synchronously in the byte/bit FSMs. Assertion
    // releases the pads immediately; S_ABORT is entered/exited on clk edges.
    /* verilator lint_off SYNCASYNCNET */
    wire i2c_rst = rst | (state == S_ABORT);
    /* verilator lint_on SYNCASYNCNET */

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            state          <= S_IDLE;
            error          <= 1'b0;
            lut_index      <= {LUT_AW{1'b0}};
            i2c_write_req  <= 1'b0;
            dly            <= 32'd0;
            wdt            <= 32'd0;
            abort_cnt      <= 4'd0;
            abort_to_delay <= 1'b0;
        end else begin
            case (state)
                S_IDLE: begin
                    error     <= 1'b0;
                    lut_index <= {LUT_AW{1'b0}};
                    wdt       <= 32'd0;
                    if (start) state <= S_CHECK;
                end

                S_CHECK: begin
                    wdt <= 32'd0;
                    if (lut_dev_addr != 8'hFF) begin
                        i2c_write_req <= 1'b1;
                        state         <= S_WRITE;
                    end else begin
                        state <= S_DONE;
                    end
                end

                S_WRITE: begin
                    if (i2c_write_req_ack) begin
                        error         <= err ? 1'b1 : error;
                        i2c_write_req <= 1'b0;
                        wdt           <= 32'd0;
                        if (lut_index == DELAY_IDX) begin
                            dly   <= 32'd0;
                            state <= S_DELAY;
                        end else begin
                            state <= S_CHECK;
                        end
                        lut_index <= lut_index + 1'b1;
                    end else if (wdt >= WDT_CYC) begin
                        error          <= 1'b1;
                        i2c_write_req  <= 1'b0;
                        wdt            <= 32'd0;
                        abort_cnt      <= 4'd15;
                        abort_to_delay <= (lut_index == DELAY_IDX);
                        lut_index      <= lut_index + 1'b1;
                        state          <= S_ABORT;
                    end else begin
                        wdt <= wdt + 32'd1;
                    end
                end

                S_ABORT: begin
                    if (abort_cnt == 4'd0) begin
                        if (abort_to_delay) begin
                            dly   <= 32'd0;
                            state <= S_DELAY;
                        end else begin
                            state <= S_CHECK;
                        end
                    end else begin
                        abort_cnt <= abort_cnt - 4'd1;
                    end
                end

                S_DELAY: begin
                    if (dly == DELAY_CYC) state <= S_CHECK;
                    else                  dly   <= dly + 32'd1;
                end

                S_DONE: state <= S_DONE;

                default: state <= S_IDLE;
            endcase
        end
    end

    // Readback is unused by this write-only OV5640 table loader.
    /* verilator lint_off PINCONNECTEMPTY */
    i2c_master_top i2c_master_top_m0 (
        .rst                (i2c_rst),
        .clk                (clk),
        .clk_div_cnt        (clk_div_cnt),
        .scl_pad_i          (scl_pad_i),
        .scl_pad_o          (scl_pad_o),
        .scl_padoen_o       (scl_padoen_o),
        .sda_pad_i          (sda_pad_i),
        .sda_pad_o          (sda_pad_o),
        .sda_padoen_o       (sda_padoen_o),
        .i2c_read_req       (1'b0),
        .i2c_addr_2byte     (1'b1),
        .i2c_read_req_ack   (),
        .i2c_write_req      (i2c_write_req),
        .i2c_write_req_ack  (i2c_write_req_ack),
        .i2c_slave_dev_addr (lut_dev_addr),
        .i2c_slave_reg_addr (lut_reg_addr),
        .i2c_write_data     (lut_reg_data),
        .i2c_read_data      (),
        .error              (err)
    );
    /* verilator lint_on PINCONNECTEMPTY */

endmodule

`default_nettype wire
