`default_nettype none

// EyeInTheSky project-owned RGB565 Video Frame Buffer boundary.
//
// This wrapper is deliberately a literal public-ABI adapter:
//   * public video syncs are positive polarity;
//   * video pixels are RGB565 words, exactly 16 bits wide;
//   * frame-pointer halt controls are not public backpressure and stay low;
//   * the complete raw DDR native UI remains visible for the future arbiter;
//   * no base address, response latency, reset sequencing or arbitration is
//     invented here.
module eits_vfb_rgb565_wrapper (
    input  wire         rst_n,
    input  wire         dma_clk,

    input  wire         vin_clk,
    input  wire         vin_vs,
    input  wire         vin_de,
    input  wire [15:0]  vin_rgb565,
    output wire         vin_fifo_full,

    input  wire         vout_clk,
    input  wire         vout_vs,
    input  wire         vout_de,
    output wire         vout_den,
    output wire [15:0]  vout_rgb565,
    output wire         vout_fifo_empty,

    input  wire         cmd_ready,
    output wire [2:0]   cmd,
    output wire         cmd_en,
    output wire [28:0]  addr,

    input  wire         wr_data_rdy,
    output wire         wr_data_en,
    output wire         wr_data_end,
    output wire [255:0] wr_data,
    output wire [31:0]  wr_data_mask,

    input  wire         rd_data_valid,
    input  wire         rd_data_end,
    input  wire [255:0] rd_data,
    input  wire         init_calib_complete
);

    EITS_VFB_RGB565_TRIPLE_720P u_exact_vfb (
        .I_rst_n                (rst_n),
        .I_dma_clk              (dma_clk),
        .I_wr_halt              (1'b0),
        .I_rd_halt              (1'b0),
        .I_vin0_clk             (vin_clk),
        .I_vin0_vs_n            (~vin_vs),
        .I_vin0_de              (vin_de),
        .I_vin0_data            (vin_rgb565),
        .O_vin0_fifo_full       (vin_fifo_full),
        .I_vout0_clk            (vout_clk),
        .I_vout0_vs_n           (~vout_vs),
        .I_vout0_de             (vout_de),
        .O_vout0_den            (vout_den),
        .O_vout0_data           (vout_rgb565),
        .O_vout0_fifo_empty     (vout_fifo_empty),
        .I_cmd_ready            (cmd_ready),
        .O_cmd                  (cmd),
        .O_cmd_en               (cmd_en),
        .O_addr                 (addr),
        .I_wr_data_rdy          (wr_data_rdy),
        .O_wr_data_en           (wr_data_en),
        .O_wr_data_end          (wr_data_end),
        .O_wr_data              (wr_data),
        .O_wr_data_mask         (wr_data_mask),
        .I_rd_data_valid        (rd_data_valid),
        .I_rd_data_end          (rd_data_end),
        .I_rd_data              (rd_data),
        .I_init_calib_complete  (init_calib_complete)
    );

endmodule

`default_nettype wire
