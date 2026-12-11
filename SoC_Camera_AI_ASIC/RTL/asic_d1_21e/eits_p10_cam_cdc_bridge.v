// eits_p10_cam_cdc_bridge - camera raw ring writer + 512x256 async FIFO.
//
// Camera domain (cmos_pclk): eits_p10_cam_ring_writer packs RGB565 into 256-bit
// beats and exposes frame_base/frame_seq/frame_eof, ring pointers and cam_stall.
// DMA domain (dma_clk): the beats leave the 512-deep gray-pointer FIFO on the
// ODMA write-stream port (arbiter client 3 in eits_p10_ddr_subsys).  The FIFO
// data path is the only crossing; ring_base/ack stay in the camera domain and
// are driven by firmware/static strapping, as frozen in INTEGRATION_ADDENDUM.md
// section 17.1.
//
// The camera cannot be stopped (Spec 7.4 T-08): the writer accepts a pixel in every
// clock and the 2^FIFO_AW beat FIFO absorbs the DMA latency (T-05: client 3 must not
// be held off for more than that many beats).  When the FIFO is full the writer keeps
// two beats and drops the next one whole (see eits_p10_cam_ring_writer); fifo_full is
// the live indication.  FIFO_AW sets the FIFO depth (2**FIFO_AW beats, default 512).
// cmos_rst_n and dma_rst_n must be released from ONE reset event (see
// eits_p10_async_fifo): never reset a single domain of an active bridge.
module eits_p10_cam_cdc_bridge #(
    parameter [15:0] W_ACTIVE  = 16'd1280,
    parameter [15:0] H_ACTIVE  = 16'd720,
    parameter [31:0] RING_SIZE = 32'h0080_0000,
    parameter integer FIFO_AW  = 9
) (
    // ---------------- camera domain
    input  wire         cmos_pclk,
    input  wire         cmos_rst_n,
    input  wire         vs,
    input  wire         de,
    input  wire [15:0]  rgb565,
    input  wire [31:0]  ring_base,
    input  wire         ack_valid,
    input  wire [31:0]  ack_len,
    output wire [31:0]  wr_ptr,
    output wire [31:0]  rd_ptr,
    output wire [31:0]  free_bytes,
    output wire         frame_start,
    output wire         frame_eof,
    output wire         overflow,
    output wire         busy,
    output wire [31:0]  frame_base,
    output wire [31:0]  frame_seq,
    output wire         cam_stall,

    // ---------------- DMA domain / ODMA client 3 stream
    input  wire         dma_clk,
    input  wire         dma_rst_n,
    output wire         odma_st_valid,
    input  wire         odma_st_ready,
    output wire [255:0] odma_st_data,
    output wire         fifo_full,
    output wire         fifo_empty
);
    wire         wr_valid, wr_ready;
    wire [255:0] wr_data;
    wire         rd_valid, rd_ready;
    wire [255:0] rd_data;

    eits_p10_cam_ring_writer #(
        .W_ACTIVE(W_ACTIVE), .H_ACTIVE(H_ACTIVE), .RING_SIZE(RING_SIZE)
    ) u_writer (
        .clk(cmos_pclk), .rst_n(cmos_rst_n),
        .vs(vs), .de(de), .rgb565(rgb565),
        .ring_base(ring_base), .ack_valid(ack_valid), .ack_len(ack_len),
        .wr_ptr(wr_ptr), .rd_ptr(rd_ptr), .free_bytes(free_bytes),
        .frame_start(frame_start), .frame_base(frame_base),
        .frame_seq(frame_seq), .frame_eof(frame_eof), .overflow(overflow),
        .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_data(wr_data),
        /* verilator lint_off PINCONNECTEMPTY */
        .wr_last(),
        /* verilator lint_on PINCONNECTEMPTY */
        .cam_stall(cam_stall), .busy(busy)
    );

    eits_p10_async_fifo #(
        .WIDTH(256), .AW(FIFO_AW), .DEPTH({1'b1, {FIFO_AW{1'b0}}})   // 2**FIFO_AW
    ) u_fifo (
        .wclk(cmos_pclk), .wrst_n(cmos_rst_n),
        .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_data(wr_data),
        .rclk(dma_clk), .rrst_n(dma_rst_n),
        .rd_valid(rd_valid), .rd_ready(rd_ready), .rd_data(rd_data), .rd_level(), .wr_full()
    );

    assign odma_st_valid = rd_valid;
    assign odma_st_data  = rd_data;
    assign rd_ready      = odma_st_ready;
    assign fifo_full     = ~wr_ready;
    assign fifo_empty    = ~rd_valid;

endmodule
