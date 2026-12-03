`timescale 1ns/1ps
// Self-checking TB for eits_p10_cam_cdc_bridge.
//
// FIX round VB additions (u_run and the bridge units; u_main / u_fill are unchanged):
// u_run  : never-stopping camera (de in every clock, cam_stall ignored) -> bridge -> real ODMA/arbiter -> standard native DDR model,
//          32 x 7 frames into a 1 KiB ring that is not a multiple of the frame (two slots + 128 B tail): the third frame has to
//          return to the ring base, a VS on the full ring is dropped, ACK with the ring tail, DDR content and model counters.
// units  : tb_eits_p10_cam_bridge_unit (end of file) on FIFO_AW = 6 / 7 / 9: never-stopping camera, wrap, FIFO capacity (2**AW beats
//          + the two writer beats, the rest dropped whole), recovery, reset.  The bridge forwarded a fixed DEPTH(512) to the FIFO
//          and did not elaborate for FIFO_AW != 9 (VB-F4).
//
// u_main : camera writer -> 512x256 async FIFO -> ODMA client 3 of a real
//          eits_p10_ddr_subsys -> standard native-UI DDR model.  Two frames are
//          checked beat-exact; frame_base/frame_seq/frame_eof are checked; a
//          third VS without ACK must raise overflow and must not start a frame.
// u_fill : same path with a 1 MiB ring.  The DMA is held off while 32 small
//          frames (512 beats) fill the async FIFO, then the DMA chain drains
//          all 512 beats and the FIFO must be empty.
//
// DDR side (CR-P0-12, INTERFACE.md 4.5 / 4.8): the memory behind each subsystem is
// the executable standard Verification/soc_sim/models/ddr3_native_model.v with its
// default parameters (the runner pulls it in on demand).  Native UI: cmd 000 = write,
// 001 = read, addr = byte address >> 2, mask 1 = byte NOT written, one 256-bit beat
// per command, command and write data are independent handshakes.  Read-back is a
// hierarchical access into u_mem_*.mem[beat] with beat = byte address >> 5.  The model
// only covers the byte window [0, 6 MiB) and counts every protocol violation; this TB
// asserts n_oob, n_misal, n_bad_cmd, n_mask_nz, n_end_bad, n_wc_over and n_wd_over
// stay 0 and that the subsystem err[4:0] stays 0, in addition to the data checks.
// hclk/hresetn are tied to the UI clock/reset and the CPU window is unused (hsel=0).
module tb_eits_p10_cam_cdc;
    reg cam_clk = 0;
    reg dma_clk = 0;
    always #3.5 cam_clk = ~cam_clk;   // ~143 MHz camera pixel clock
    always #5   dma_clk = ~dma_clk;   // 100 MHz

    integer checks = 0, errors = 0;
    task check(input cond, input [8*64-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("FAIL: %0s t=%0t", msg, $time);
            end
        end
    endtask

    // equality check that reports the offending value
    task chk_eq(input integer got, input integer exp, input [8*48-1:0] what);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL: %0s got=%0d exp=%0d t=%0t", what, got, exp, $time);
            end
        end
    endtask

    // The standard model covers the byte window [0, 0x0060_0000) (196 608 beats of 32 B); both
    // rings sit inside it, in its upper half, so the upper native-UI address bits are exercised.
    localparam [31:0] RING_A    = 32'h0040_0000;   // u_main ring: 1 KiB = 2 frames of 512 B
    localparam [31:0] RING_B    = 32'h0050_0000;   // u_fill ring: 1 MiB, ends at the window end
    localparam integer MEM_BEATS = 196608;         // default MEM_BEATS of ddr3_native_model

    reg rst_n = 0;
    reg cam_rst_n = 0;
    reg dma_rst_n = 0;

    // ================================================================ u_main
    reg         vs_a, de_a;
    reg  [15:0] rgb_a;
    wire        fstart_a, feof_a, ovf_a, busy_a, stall_a, full_a, empty_a;
    wire [31:0] wr_ptr_a32, rd_ptr_a32, free_a32, fbase_a, fseq_a;
    reg  [31:0] ack_a;
    wire        st_valid_a, st_ready_a;
    wire [255:0] st_data_a;

    eits_p10_cam_cdc_bridge #(
        .W_ACTIVE(16'd32), .H_ACTIVE(16'd8), .RING_SIZE(32'd1024)
    ) u_main (
        .cmos_pclk(cam_clk), .cmos_rst_n(cam_rst_n),
        .vs(vs_a), .de(de_a), .rgb565(rgb_a),
        .ring_base(RING_A), .ack_valid(1'b0), .ack_len(32'd0),
        .wr_ptr(wr_ptr_a32), .rd_ptr(rd_ptr_a32), .free_bytes(free_a32),
        .frame_start(fstart_a), .frame_eof(feof_a), .overflow(ovf_a),
        .busy(busy_a), .frame_base(fbase_a), .frame_seq(fseq_a),
        .cam_stall(stall_a),
        .dma_clk(dma_clk), .dma_rst_n(dma_rst_n),
        .odma_st_valid(st_valid_a), .odma_st_ready(st_ready_a),
        .odma_st_data(st_data_a), .fifo_full(full_a), .fifo_empty(empty_a)
    );

    // ================================================================ u_fill
    reg         vs_b, de_b;
    reg  [15:0] rgb_b;
    wire        fstart_b, feof_b, ovf_b, busy_b, stall_b, full_b, empty_b;
    wire [31:0] wr_ptr_b32, rd_ptr_b32, free_b32, fbase_b, fseq_b;
    reg  [31:0] ack_b;
    reg         gate_b;
    wire        st_valid_b, st_ready_b;
    wire [255:0] st_data_b;

    eits_p10_cam_cdc_bridge #(
        .W_ACTIVE(16'd32), .H_ACTIVE(16'd8), .RING_SIZE(32'h0010_0000)
    ) u_fill (
        .cmos_pclk(cam_clk), .cmos_rst_n(cam_rst_n),
        .vs(vs_b), .de(de_b), .rgb565(rgb_b),
        .ring_base(RING_B), .ack_valid(1'b0), .ack_len(32'd0),
        .wr_ptr(wr_ptr_b32), .rd_ptr(rd_ptr_b32), .free_bytes(free_b32),
        .frame_start(fstart_b), .frame_eof(feof_b), .overflow(ovf_b),
        .busy(busy_b), .frame_base(fbase_b), .frame_seq(fseq_b),
        .cam_stall(stall_b),
        .dma_clk(dma_clk), .dma_rst_n(dma_rst_n),
        .odma_st_valid(st_valid_b), .odma_st_ready(st_ready_b && gate_b),
        .odma_st_data(st_data_b), .fifo_full(full_b), .fifo_empty(empty_b)
    );

    // ================================================================ DDR subsys A + standard native model
    reg          dmaA_desc_we;
    reg  [7:0]   dmaA_desc_idx;
    reg  [63:0]  dmaA_desc_data;
    reg          dmaA_start_valid, dmaA_start_ch;
    reg  [7:0]   dmaA_start_idx;
    wire         dmaA_ld_valid;
    reg          dmaA_ld_ready;
    wire [255:0] dmaA_ld_data;
    wire         dmaA_ld_last;
    wire         dmaA_ch2_busy, dmaA_ch2_done, dmaA_ch2_error;
    wire         dmaA_ch3_busy, dmaA_ch3_done, dmaA_ch3_error;
    wire         dmaA_irq_done, dmaA_irq_error;
    wire [31:0]  dmaA_status;

    wire [2:0]   uiA_cmd;
    wire         uiA_cmd_en;
    wire [28:0]  uiA_addr;
    wire         uiA_cmd_ready;
    wire         uiA_wr_rdy;
    wire [255:0] uiA_wr_data;
    wire         uiA_wr_en, uiA_wr_end;
    wire [31:0]  uiA_wr_mask;
    wire [255:0] uiA_rd_data;
    wire         uiA_rd_valid, uiA_rd_end;
    wire         uiA_burst;
    wire [4:0]   busyA;
    wire [39:0]  creditA;
    wire [4:0]   errA;

    ddr3_native_model u_mem_a (
        .clk(dma_clk), .rst_n(dma_rst_n),
        .cmd(uiA_cmd), .cmd_en(uiA_cmd_en), .addr(uiA_addr), .cmd_ready(uiA_cmd_ready),
        .wr_data_rdy(uiA_wr_rdy), .wr_data(uiA_wr_data), .wr_data_en(uiA_wr_en),
        .wr_data_end(uiA_wr_end), .wr_data_mask(uiA_wr_mask),
        .rd_data(uiA_rd_data), .rd_data_valid(uiA_rd_valid), .rd_data_end(uiA_rd_end)
    );

    eits_p10_ddr_subsys u_ddr_a (
        .clk(dma_clk), .rst_n(dma_rst_n),
        .vfb_cmd_en(1'b0), .vfb_cmd_ready(), .vfb_cmd(3'd0), .vfb_addr(29'd0),
        .vfb_wr_data_en(1'b0), .vfb_wr_data_rdy(), .vfb_wr_data(256'd0),
        .vfb_wr_data_mask(32'd0), .vfb_rd_data_valid(), .vfb_rd_data(),
        .vfb_rd_data_end(),
        .dma_desc_we(dmaA_desc_we), .dma_desc_idx(dmaA_desc_idx),
        .dma_desc_data(dmaA_desc_data),
        .dma_start_valid(dmaA_start_valid), .dma_start_ch(dmaA_start_ch),
        .dma_start_idx(dmaA_start_idx),
        .dma_ld_valid(dmaA_ld_valid), .dma_ld_ready(dmaA_ld_ready),
        .dma_ld_data(dmaA_ld_data), .dma_ld_last(dmaA_ld_last),
        .dma_st_valid(st_valid_a), .dma_st_ready(st_ready_a),
        .dma_st_data(st_data_a),
        .dma_ch2_busy(dmaA_ch2_busy), .dma_ch2_done(dmaA_ch2_done),
        .dma_ch2_error(dmaA_ch2_error),
        .dma_ch3_busy(dmaA_ch3_busy), .dma_ch3_done(dmaA_ch3_done),
        .dma_ch3_error(dmaA_ch3_error),
        .dma_irq_done(dmaA_irq_done), .dma_irq_error(dmaA_irq_error),
        .dma_status(dmaA_status),
        .hclk(dma_clk), .hresetn(dma_rst_n),
        .hsel(1'b0), .haddr(32'd0), .htrans(2'd0), .hwrite(1'b0),
        .hsize(3'd0), .hburst(3'd0), .hprot(4'd0), .hwdata(64'd0),
        .hrdata(), .hready(), .hresp(),
        .mi_cmd(uiA_cmd), .mi_cmd_en(uiA_cmd_en), .mi_addr(uiA_addr),
        .mi_cmd_ready(uiA_cmd_ready), .mi_wr_data_rdy(uiA_wr_rdy),
        .mi_wr_data(uiA_wr_data), .mi_wr_data_en(uiA_wr_en),
        .mi_wr_data_end(uiA_wr_end), .mi_wr_data_mask(uiA_wr_mask),
        .mi_rd_data(uiA_rd_data), .mi_rd_data_valid(uiA_rd_valid),
        .mi_rd_data_end(uiA_rd_end), .mi_burst(uiA_burst),
        .client_busy(busyA), .client_credit(creditA), .err(errA)
    );

    // passive monitor of the native-UI master side (INTERFACE.md 4.5): mi_burst held 1, mi_wr_data_end =
    // mi_wr_data_en, commands are 000 (write) / 001 (read) with a beat-aligned address, no X on the strobes
    integer ui_viol_a;
    wire ui_bad_a = $isunknown({uiA_cmd_en, uiA_wr_en, uiA_burst, uiA_wr_end}) ||
                    (uiA_burst !== 1'b1) || (uiA_wr_end !== uiA_wr_en) ||
                    (uiA_cmd_en && ($isunknown({uiA_cmd, uiA_addr}) || (uiA_cmd > 3'd1) || (uiA_addr[2:0] != 3'd0)));
    always @(posedge dma_clk) begin
        if (!dma_rst_n) ui_viol_a <= 0;
        else if (ui_bad_a) ui_viol_a <= ui_viol_a + 1;
    end

    // ================================================================ DDR subsys B + standard native model
    reg          dmaB_desc_we;
    reg  [7:0]   dmaB_desc_idx;
    reg  [63:0]  dmaB_desc_data;
    reg          dmaB_start_valid, dmaB_start_ch;
    reg  [7:0]   dmaB_start_idx;
    wire         dmaB_ld_valid;
    reg          dmaB_ld_ready;
    wire [255:0] dmaB_ld_data;
    wire         dmaB_ld_last;
    wire         dmaB_ch2_busy, dmaB_ch2_done, dmaB_ch2_error;
    wire         dmaB_ch3_busy, dmaB_ch3_done, dmaB_ch3_error;
    wire         dmaB_irq_done, dmaB_irq_error;
    wire [31:0]  dmaB_status;

    wire [2:0]   uiB_cmd;
    wire         uiB_cmd_en;
    wire [28:0]  uiB_addr;
    wire         uiB_cmd_ready;
    wire         uiB_wr_rdy;
    wire [255:0] uiB_wr_data;
    wire         uiB_wr_en, uiB_wr_end;
    wire [31:0]  uiB_wr_mask;
    wire [255:0] uiB_rd_data;
    wire         uiB_rd_valid, uiB_rd_end;
    wire         uiB_burst;
    wire [4:0]   busyB;
    wire [39:0]  creditB;
    wire [4:0]   errB;

    ddr3_native_model u_mem_b (
        .clk(dma_clk), .rst_n(dma_rst_n),
        .cmd(uiB_cmd), .cmd_en(uiB_cmd_en), .addr(uiB_addr), .cmd_ready(uiB_cmd_ready),
        .wr_data_rdy(uiB_wr_rdy), .wr_data(uiB_wr_data), .wr_data_en(uiB_wr_en),
        .wr_data_end(uiB_wr_end), .wr_data_mask(uiB_wr_mask),
        .rd_data(uiB_rd_data), .rd_data_valid(uiB_rd_valid), .rd_data_end(uiB_rd_end)
    );

    eits_p10_ddr_subsys u_ddr_b (
        .clk(dma_clk), .rst_n(dma_rst_n),
        .vfb_cmd_en(1'b0), .vfb_cmd_ready(), .vfb_cmd(3'd0), .vfb_addr(29'd0),
        .vfb_wr_data_en(1'b0), .vfb_wr_data_rdy(), .vfb_wr_data(256'd0),
        .vfb_wr_data_mask(32'd0), .vfb_rd_data_valid(), .vfb_rd_data(),
        .vfb_rd_data_end(),
        .dma_desc_we(dmaB_desc_we), .dma_desc_idx(dmaB_desc_idx),
        .dma_desc_data(dmaB_desc_data),
        .dma_start_valid(dmaB_start_valid), .dma_start_ch(dmaB_start_ch),
        .dma_start_idx(dmaB_start_idx),
        .dma_ld_valid(dmaB_ld_valid), .dma_ld_ready(dmaB_ld_ready),
        .dma_ld_data(dmaB_ld_data), .dma_ld_last(dmaB_ld_last),
        .dma_st_valid(st_valid_b && gate_b), .dma_st_ready(st_ready_b),
        .dma_st_data(st_data_b),
        .dma_ch2_busy(dmaB_ch2_busy), .dma_ch2_done(dmaB_ch2_done),
        .dma_ch2_error(dmaB_ch2_error),
        .dma_ch3_busy(dmaB_ch3_busy), .dma_ch3_done(dmaB_ch3_done),
        .dma_ch3_error(dmaB_ch3_error),
        .dma_irq_done(dmaB_irq_done), .dma_irq_error(dmaB_irq_error),
        .dma_status(dmaB_status),
        .hclk(dma_clk), .hresetn(dma_rst_n),
        .hsel(1'b0), .haddr(32'd0), .htrans(2'd0), .hwrite(1'b0),
        .hsize(3'd0), .hburst(3'd0), .hprot(4'd0), .hwdata(64'd0),
        .hrdata(), .hready(), .hresp(),
        .mi_cmd(uiB_cmd), .mi_cmd_en(uiB_cmd_en), .mi_addr(uiB_addr),
        .mi_cmd_ready(uiB_cmd_ready), .mi_wr_data_rdy(uiB_wr_rdy),
        .mi_wr_data(uiB_wr_data), .mi_wr_data_en(uiB_wr_en),
        .mi_wr_data_end(uiB_wr_end), .mi_wr_data_mask(uiB_wr_mask),
        .mi_rd_data(uiB_rd_data), .mi_rd_data_valid(uiB_rd_valid),
        .mi_rd_data_end(uiB_rd_end), .mi_burst(uiB_burst),
        .client_busy(busyB), .client_credit(creditB), .err(errB)
    );

    integer ui_viol_b;
    wire ui_bad_b = $isunknown({uiB_cmd_en, uiB_wr_en, uiB_burst, uiB_wr_end}) ||
                    (uiB_burst !== 1'b1) || (uiB_wr_end !== uiB_wr_en) ||
                    (uiB_cmd_en && ($isunknown({uiB_cmd, uiB_addr}) || (uiB_cmd > 3'd1) || (uiB_addr[2:0] != 3'd0)));
    always @(posedge dma_clk) begin
        if (!dma_rst_n) ui_viol_b <= 0;
        else if (ui_bad_b) ui_viol_b <= ui_viol_b + 1;
    end

    // ================================================================ u_run: never-stopping camera -> bridge -> ODMA -> DDR, ring that is NOT a multiple of the frame
    // 32 x 7 frames (14 beats, 448 B) into a 1 KiB ring: two slots and a 128 B tail.  The camera drives de in every clock for the whole
    // frame and never looks at cam_stall (Spec 7.4 T-08); the ring has to wrap to its base for the third frame and not straddle its end
    // (Spec ICD D.7); ACKs use the firmware driver's formula ack = (target - RD_PTR) mod ring.
    localparam [31:0] RING_C = 32'h0058_0000;    // 5.5 MiB: the ring ends 1 KiB later, inside the model window
    reg         vs_c, de_c, ackv_c;
    reg  [15:0] rgb_c;
    reg  [31:0] acklen_c;
    wire        fstart_c, feof_c, ovf_c, busy_c, stall_c, full_c, empty_c;
    wire [31:0] wr_ptr_c32, rd_ptr_c32, free_c32, fbase_c, fseq_c;
    wire        st_valid_c, st_ready_c;
    wire [255:0] st_data_c;

    eits_p10_cam_cdc_bridge #(
        .W_ACTIVE(16'd32), .H_ACTIVE(16'd7), .RING_SIZE(32'd1024)
    ) u_run (
        .cmos_pclk(cam_clk), .cmos_rst_n(cam_rst_n),
        .vs(vs_c), .de(de_c), .rgb565(rgb_c),
        .ring_base(RING_C), .ack_valid(ackv_c), .ack_len(acklen_c),
        .wr_ptr(wr_ptr_c32), .rd_ptr(rd_ptr_c32), .free_bytes(free_c32),
        .frame_start(fstart_c), .frame_eof(feof_c), .overflow(ovf_c),
        .busy(busy_c), .frame_base(fbase_c), .frame_seq(fseq_c),
        .cam_stall(stall_c),
        .dma_clk(dma_clk), .dma_rst_n(dma_rst_n),
        .odma_st_valid(st_valid_c), .odma_st_ready(st_ready_c),
        .odma_st_data(st_data_c), .fifo_full(full_c), .fifo_empty(empty_c)
    );

    reg          dmaC_desc_we;
    reg  [7:0]   dmaC_desc_idx;
    reg  [63:0]  dmaC_desc_data;
    reg          dmaC_start_valid, dmaC_start_ch;
    reg  [7:0]   dmaC_start_idx;
    wire         dmaC_ld_valid;
    reg          dmaC_ld_ready;
    wire [255:0] dmaC_ld_data;
    wire         dmaC_ld_last;
    wire         dmaC_ch2_busy, dmaC_ch2_done, dmaC_ch2_error;
    wire         dmaC_ch3_busy, dmaC_ch3_done, dmaC_ch3_error;
    wire         dmaC_irq_done, dmaC_irq_error;
    wire [31:0]  dmaC_status;

    wire [2:0]   uiC_cmd;
    wire         uiC_cmd_en;
    wire [28:0]  uiC_addr;
    wire         uiC_cmd_ready;
    wire         uiC_wr_rdy;
    wire [255:0] uiC_wr_data;
    wire         uiC_wr_en, uiC_wr_end;
    wire [31:0]  uiC_wr_mask;
    wire [255:0] uiC_rd_data;
    wire         uiC_rd_valid, uiC_rd_end;
    wire         uiC_burst;
    wire [4:0]   busyC;
    wire [39:0]  creditC;
    wire [4:0]   errC;

    ddr3_native_model u_mem_c (
        .clk(dma_clk), .rst_n(dma_rst_n),
        .cmd(uiC_cmd), .cmd_en(uiC_cmd_en), .addr(uiC_addr), .cmd_ready(uiC_cmd_ready),
        .wr_data_rdy(uiC_wr_rdy), .wr_data(uiC_wr_data), .wr_data_en(uiC_wr_en),
        .wr_data_end(uiC_wr_end), .wr_data_mask(uiC_wr_mask),
        .rd_data(uiC_rd_data), .rd_data_valid(uiC_rd_valid), .rd_data_end(uiC_rd_end)
    );

    eits_p10_ddr_subsys u_ddr_c (
        .clk(dma_clk), .rst_n(dma_rst_n),
        .vfb_cmd_en(1'b0), .vfb_cmd_ready(), .vfb_cmd(3'd0), .vfb_addr(29'd0),
        .vfb_wr_data_en(1'b0), .vfb_wr_data_rdy(), .vfb_wr_data(256'd0),
        .vfb_wr_data_mask(32'd0), .vfb_rd_data_valid(), .vfb_rd_data(),
        .vfb_rd_data_end(),
        .dma_desc_we(dmaC_desc_we), .dma_desc_idx(dmaC_desc_idx),
        .dma_desc_data(dmaC_desc_data),
        .dma_start_valid(dmaC_start_valid), .dma_start_ch(dmaC_start_ch),
        .dma_start_idx(dmaC_start_idx),
        .dma_ld_valid(dmaC_ld_valid), .dma_ld_ready(dmaC_ld_ready),
        .dma_ld_data(dmaC_ld_data), .dma_ld_last(dmaC_ld_last),
        .dma_st_valid(st_valid_c), .dma_st_ready(st_ready_c),
        .dma_st_data(st_data_c),
        .dma_ch2_busy(dmaC_ch2_busy), .dma_ch2_done(dmaC_ch2_done),
        .dma_ch2_error(dmaC_ch2_error),
        .dma_ch3_busy(dmaC_ch3_busy), .dma_ch3_done(dmaC_ch3_done),
        .dma_ch3_error(dmaC_ch3_error),
        .dma_irq_done(dmaC_irq_done), .dma_irq_error(dmaC_irq_error),
        .dma_status(dmaC_status),
        .hclk(dma_clk), .hresetn(dma_rst_n),
        .hsel(1'b0), .haddr(32'd0), .htrans(2'd0), .hwrite(1'b0),
        .hsize(3'd0), .hburst(3'd0), .hprot(4'd0), .hwdata(64'd0),
        .hrdata(), .hready(), .hresp(),
        .mi_cmd(uiC_cmd), .mi_cmd_en(uiC_cmd_en), .mi_addr(uiC_addr),
        .mi_cmd_ready(uiC_cmd_ready), .mi_wr_data_rdy(uiC_wr_rdy),
        .mi_wr_data(uiC_wr_data), .mi_wr_data_en(uiC_wr_en),
        .mi_wr_data_end(uiC_wr_end), .mi_wr_data_mask(uiC_wr_mask),
        .mi_rd_data(uiC_rd_data), .mi_rd_data_valid(uiC_rd_valid),
        .mi_rd_data_end(uiC_rd_end), .mi_burst(uiC_burst),
        .client_busy(busyC), .client_credit(creditC), .err(errC)
    );

    integer ui_viol_c;
    wire ui_bad_c = $isunknown({uiC_cmd_en, uiC_wr_en, uiC_burst, uiC_wr_end}) ||
                    (uiC_burst !== 1'b1) || (uiC_wr_end !== uiC_wr_en) ||
                    (uiC_cmd_en && ($isunknown({uiC_cmd, uiC_addr}) || (uiC_cmd > 3'd1) || (uiC_addr[2:0] != 3'd0)));
    always @(posedge dma_clk) begin
        if (!dma_rst_n) ui_viol_c <= 0;
        else if (ui_bad_c) ui_viol_c <= ui_viol_c + 1;
    end

    // camera-side monitors of the never-stopping stream: frame_start / frame_eof edges, cam_stall seen
    integer c_fs_n = 0, c_eof_n = 0, c_stall_n = 0;
    reg     c_fs_q, c_eof_q;
    always @(posedge cam_clk) begin
        if (!cam_rst_n) begin c_fs_q <= 1'b0; c_eof_q <= 1'b0; end
        else begin
            c_fs_q  <= fstart_c;
            c_eof_q <= feof_c;
            if (fstart_c && !c_fs_q) c_fs_n <= c_fs_n + 1;
            if (feof_c && !c_eof_q)  c_eof_n <= c_eof_n + 1;
            if (stall_c) c_stall_n <= c_stall_n + 1;
        end
    end

    // ================================================================ helpers
    task dma_desc_A(input [7:0] idx, input [63:0] d);
        begin
            @(negedge dma_clk);
            dmaA_desc_we = 1; dmaA_desc_idx = idx; dmaA_desc_data = d;
            @(negedge dma_clk);
            dmaA_desc_we = 0;
        end
    endtask

    task dma_desc_B(input [7:0] idx, input [63:0] d);
        begin
            @(negedge dma_clk);
            dmaB_desc_we = 1; dmaB_desc_idx = idx; dmaB_desc_data = d;
            @(negedge dma_clk);
            dmaB_desc_we = 0;
        end
    endtask

    task start_dma_A;
        begin
            @(negedge dma_clk);
            dmaA_start_valid = 1; dmaA_start_ch = 1; dmaA_start_idx = 8'd0;
            @(negedge dma_clk);
            dmaA_start_valid = 0;
        end
    endtask

    task start_dma_B;
        begin
            @(negedge dma_clk);
            dmaB_start_valid = 1; dmaB_start_ch = 1; dmaB_start_idx = 8'd0;
            @(negedge dma_clk);
            dmaB_start_valid = 0;
        end
    endtask

    task send_vs_A;
        begin
            @(negedge cam_clk); vs_a = 1;
            @(negedge cam_clk); vs_a = 0;
        end
    endtask

    task send_vs_B;
        begin
            @(negedge cam_clk); vs_b = 1;
            @(negedge cam_clk); vs_b = 0;
        end
    endtask

    task wait_eof_A;
        integer c;
        begin
            c = 0;
            while (!feof_a && c < 20000) begin
                @(posedge cam_clk); c = c + 1;
            end
        end
    endtask

    task wait_eof_B;
        integer c;
        begin
            c = 0;
            while (!feof_b && c < 20000) begin
                @(posedge cam_clk); c = c + 1;
            end
        end
    endtask

    // one frame of 32x8 pixels, values base + y*32 + x
    task frame_A(input [15:0] base);
        integer yy, xx;
        begin
            for (yy = 0; yy < 8; yy = yy + 1) begin
                for (xx = 0; xx < 32; xx = xx + 1) begin
                    @(negedge cam_clk);
                    while (stall_a) @(negedge cam_clk);
                    de_a = 1; rgb_a = base + yy * 32 + xx;
                    @(negedge cam_clk);
                    de_a = 0;
                end
            end
            wait_eof_A;
        end
    endtask

    task frame_B(input [15:0] base);
        integer yy, xx;
        begin
            for (yy = 0; yy < 8; yy = yy + 1) begin
                for (xx = 0; xx < 32; xx = xx + 1) begin
                    @(negedge cam_clk);
                    while (stall_b) @(negedge cam_clk);
                    de_b = 1; rgb_b = base + yy * 32 + xx;
                    @(negedge cam_clk);
                    de_b = 0;
                end
            end
            wait_eof_B;
        end
    endtask

    // beats committed to the model memory (one command + one data beat per write)
    task wait_wr_A(input integer n, input integer limit);
        integer c;
        begin
            c = 0;
            while (u_mem_a.n_wr_commit < n && c < limit) begin
                @(posedge dma_clk); c = c + 1;
            end
        end
    endtask

    task wait_wr_B(input integer n, input integer limit);
        integer c;
        begin
            c = 0;
            while (u_mem_b.n_wr_commit < n && c < limit) begin
                @(posedge dma_clk); c = c + 1;
            end
        end
    endtask

    task cmp_frame_A(input [8:0] frame_idx, input [15:0] base);
        integer b, p;
        reg [255:0] exp;
        begin
            for (b = 0; b < 16; b = b + 1) begin
                exp = 256'd0;
                for (p = 0; p < 16; p = p + 1)
                    exp[p*16 +: 16] = base + b * 16 + p;
                if (u_mem_a.mem[(RING_A >> 5) + frame_idx * 16 + b] !== exp) begin
                    errors = errors + 1;
                    $display("FAIL: main frame %0d beat %0d exp=%064x got=%064x",
                             frame_idx, b, exp, u_mem_a.mem[(RING_A >> 5) + frame_idx * 16 + b]);
                end
                checks = checks + 1;
            end
        end
    endtask

    // non-zero beats of the model memory outside [first, first + n): stray or aliased writes
    task scan_stray_A(input integer first, input integer n, output integer cnt);
        integer k;
        begin
            cnt = 0;
            for (k = 0; k < MEM_BEATS; k = k + 1)
                if ((k < first || k >= first + n) && (u_mem_a.mem[k] !== 256'd0)) cnt = cnt + 1;
        end
    endtask

    task scan_stray_B(input integer first, input integer n, output integer cnt);
        integer k;
        begin
            cnt = 0;
            for (k = 0; k < MEM_BEATS; k = k + 1)
                if ((k < first || k >= first + n) && (u_mem_b.mem[k] !== 256'd0)) cnt = cnt + 1;
        end
    endtask

    // DDR-side checks of the u_main path (call when the DMA is idle): the native model counters, the
    // subsystem error flags, the DMA/arbiter idle state and the beat accounting of the UI.
    integer stray_a, stray_b;
    task check_ddr_A(input integer nbeats);
        begin
            chk_eq($size(u_mem_a.mem),   MEM_BEATS, "main model MEM_BEATS is the default");
            chk_eq(u_mem_a.n_oob,        0, "main model n_oob");
            chk_eq(u_mem_a.n_misal,      0, "main model n_misal");
            chk_eq(u_mem_a.n_bad_cmd,    0, "main model n_bad_cmd");
            chk_eq(u_mem_a.n_mask_nz,    0, "main model n_mask_nz");
            chk_eq(u_mem_a.n_end_bad,    0, "main model n_end_bad");
            chk_eq(u_mem_a.n_wc_over,    0, "main model n_wc_over");
            chk_eq(u_mem_a.n_wd_over,    0, "main model n_wd_over");
            chk_eq(u_mem_a.n_wr_cmd,     nbeats, "main model write commands");
            chk_eq(u_mem_a.n_wr_dat,     nbeats, "main model write data beats");
            chk_eq(u_mem_a.n_wr_commit,  nbeats, "main model committed writes");
            chk_eq(u_mem_a.n_rd_cmd,     0, "main model read commands");
            chk_eq(u_mem_a.n_rd_ret,     0, "main model read returns");
            chk_eq(ui_viol_a,            0, "main UI master protocol violations");
            chk_eq({27'd0, errA},        0, "main subsystem err[4:0]");
            chk_eq({27'd0, busyA},       0, "main arbiter client_busy idle");
            chk_eq({24'd0, creditA[3*8 +: 8]}, 2, "main client 3 credit back to 2");
            check(!dmaA_ch3_busy, "main dma ch3 idle at end");
            check(dmaA_ch3_done, "main dma ch3 done at end");
            check(!dmaA_ch2_busy && !dmaA_ch2_error, "main dma ch2 untouched");
            scan_stray_A(RING_A >> 5, nbeats, stray_a);
            chk_eq(stray_a,              0, "main stray beats outside the ring");
        end
    endtask

    task check_ddr_B(input integer nbeats);
        begin
            chk_eq($size(u_mem_b.mem),   MEM_BEATS, "fill model MEM_BEATS is the default");
            chk_eq(u_mem_b.n_oob,        0, "fill model n_oob");
            chk_eq(u_mem_b.n_misal,      0, "fill model n_misal");
            chk_eq(u_mem_b.n_bad_cmd,    0, "fill model n_bad_cmd");
            chk_eq(u_mem_b.n_mask_nz,    0, "fill model n_mask_nz");
            chk_eq(u_mem_b.n_end_bad,    0, "fill model n_end_bad");
            chk_eq(u_mem_b.n_wc_over,    0, "fill model n_wc_over");
            chk_eq(u_mem_b.n_wd_over,    0, "fill model n_wd_over");
            chk_eq(u_mem_b.n_wr_cmd,     nbeats, "fill model write commands");
            chk_eq(u_mem_b.n_wr_dat,     nbeats, "fill model write data beats");
            chk_eq(u_mem_b.n_wr_commit,  nbeats, "fill model committed writes");
            chk_eq(u_mem_b.n_rd_cmd,     0, "fill model read commands");
            chk_eq(u_mem_b.n_rd_ret,     0, "fill model read returns");
            chk_eq(ui_viol_b,            0, "fill UI master protocol violations");
            chk_eq({27'd0, errB},        0, "fill subsystem err[4:0]");
            chk_eq({27'd0, busyB},       0, "fill arbiter client_busy idle");
            chk_eq({24'd0, creditB[3*8 +: 8]}, 2, "fill client 3 credit back to 2");
            check(!dmaB_ch3_busy, "fill dma ch3 idle at end");
            check(dmaB_ch3_done, "fill dma ch3 done at end");
            check(!dmaB_ch2_busy && !dmaB_ch2_error, "fill dma ch2 untouched");
            scan_stray_B(RING_B >> 5, nbeats, stray_b);
            chk_eq(stray_b,              0, "fill stray beats outside the ring");
        end
    endtask

    // ================================================================ u_run helpers
    reg [31:0] junk_c = 32'h4D2F_91A7;
    // a 16 bit pixel value that is a bijection of the pixel index inside a frame (a lost/duplicated/misplaced pixel shows)
    function [15:0] pxc(input integer k, input integer i);
        reg [15:0] x;
        begin
            x = i[15:0] ^ {k[7:0], k[7:0]} ^ 16'h6C3B;
            x = (x * 16'h9E37) + 16'h5A5B;
            x = x ^ (x >> 7);
            pxc = x;
        end
    endfunction
    function [255:0] exp_c(input integer k, input integer b);
        integer q;
        reg [255:0] v;
        begin
            v = 256'd0;
            for (q = 0; q < 16; q = q + 1) v[q*16 +: 16] = pxc(k, b * 16 + q);
            exp_c = v;
        end
    endfunction
    task dma_desc_C(input [7:0] idx, input [63:0] d);
        begin
            @(negedge dma_clk);
            dmaC_desc_we = 1; dmaC_desc_idx = idx; dmaC_desc_data = d;
            @(negedge dma_clk);
            dmaC_desc_we = 0;
        end
    endtask
    task start_dma_C;
        begin
            @(negedge dma_clk);
            dmaC_start_valid = 1; dmaC_start_ch = 1; dmaC_start_idx = 8'd0;
            @(negedge dma_clk);
            dmaC_start_valid = 0;
        end
    endtask
    task wait_wr_C(input integer n, input integer limit);
        integer c;
        begin
            c = 0;
            while (u_mem_c.n_wr_commit < n && c < limit) begin
                @(posedge dma_clk); c = c + 1;
            end
        end
    endtask
    integer stray_c;
    task scan_stray_C(input integer first, input integer n, output integer cnt);
        integer k;
        begin
            cnt = 0;
            for (k = 0; k < MEM_BEATS; k = k + 1)
                if ((k < first || k >= first + n) && (u_mem_c.mem[k] !== 256'd0)) cnt = cnt + 1;
        end
    endtask
    // one camera clock of the u_run path (falling edge); ackv/al carry an ACK in this clock, junk otherwise
    task cam_cyc_c(input v, input d, input [15:0] p, input a, input [31:0] al);
        begin
            @(negedge cam_clk);
            junk_c = {junk_c[30:0], junk_c[31] ^ junk_c[21] ^ junk_c[1] ^ junk_c[0]};
            vs_c = v; de_c = d;
            rgb_c = d ? p : junk_c[15:0];
            ackv_c = a;
            acklen_c = a ? al : (junk_c[16] ? ({16'd0, junk_c[15:0]} % 32'd1025) : (junk_c ^ 32'hA5A5_5A5A));
        end
    endtask
    task idle_c(input integer n);
        integer q;
        begin for (q = 0; q < n; q = q + 1) cam_cyc_c(1'b0, 1'b0, 16'd0, 1'b0, 32'd0); end
    endtask
    // VS (2 clocks), one gap clock, then 224 pixels with de in EVERY clock; the camera never looks at cam_stall
    task frame_c(input integer k, input integer accepted, input [31:0] exp_base, input integer exp_seq);
        integer q, fs0, eof0;
        begin
            fs0 = c_fs_n; eof0 = c_eof_n;
            cam_cyc_c(1'b1, 1'b0, 16'd0, 1'b0, 32'd0);
            cam_cyc_c(1'b1, 1'b0, 16'd0, 1'b0, 32'd0);
            cam_cyc_c(1'b0, 1'b0, 16'd0, 1'b0, 32'd0);
            if (accepted != 0) begin
                chk_eq(fbase_c, exp_base, "run: frame_base (wrap, no straddle)");
                chk_eq(fseq_c, exp_seq, "run: frame_seq");
                chk_eq(c_fs_n - fs0, 1, "run: frame_start pulse");
            end else begin
                chk_eq(c_fs_n - fs0, 0, "run: no frame_start for a dropped VS");
                check(ovf_c === 1'b1, "run: overflow set by the dropped VS");
                check(busy_c === 1'b0, "run: dropped VS leaves the writer idle");
            end
            for (q = 0; q < 224; q = q + 1) cam_cyc_c(1'b0, 1'b1, pxc(k, q), 1'b0, 32'd0);
            idle_c(1);
            if (accepted != 0) begin
                q = 0;
                while (c_eof_n == eof0 && q < 4000) begin idle_c(1); q = q + 1; end
                chk_eq(c_eof_n - eof0, 1, "run: one frame_eof edge");
                idle_c(40);
                check(busy_c === 1'b0, "run: writer idle after the frame");
            end else begin
                idle_c(60);
                chk_eq(c_eof_n - eof0, 0, "run: no frame_eof edge for a dropped VS");
            end
        end
    endtask
    task cmp_frame_C(input integer k, input [31:0] base_addr);
        integer q, bad;
        begin
            bad = 0;
            for (q = 0; q < 14; q = q + 1)
                if (u_mem_c.mem[(base_addr >> 5) + q] !== exp_c(k, q)) bad = bad + 1;
            chk_eq(bad, 0, "run: frame in the DDR model equals the reference");
        end
    endtask
    task ack_c(input integer n, input integer exp_rd, input integer exp_free);
        begin
            cam_cyc_c(1'b0, 1'b0, 16'd0, 1'b1, n);
            idle_c(3);
            chk_eq(rd_ptr_c32, exp_rd, "run: rd_ptr after ACK");
            chk_eq(free_c32, exp_free, "run: free_bytes after ACK");
        end
    endtask

    // ================================================================ bridge scenario units (FIFO_AW 6 / 7 / 9)
    reg         unit_start = 1'b0;
    wire [2:0]  unit_done;
    wire [31:0] ub1_checks, ub2_checks, ub3_checks, ub1_errors, ub2_errors, ub3_errors;
    tb_eits_p10_cam_bridge_unit #(.W(32), .H(7),  .RING(1024), .AW(6), .ID(1)) u_b1 (
        .cclk(cam_clk), .dclk(dma_clk), .start(unit_start), .done(unit_done[0]), .n_checks(ub1_checks), .n_errors(ub1_errors));
    tb_eits_p10_cam_bridge_unit #(.W(32), .H(28), .RING(8192), .AW(9), .ID(2)) u_b2 (
        .cclk(cam_clk), .dclk(dma_clk), .start(unit_start), .done(unit_done[1]), .n_checks(ub2_checks), .n_errors(ub2_errors));
    tb_eits_p10_cam_bridge_unit #(.W(32), .H(8),  .RING(512),  .AW(7), .ID(3)) u_b3 (
        .cclk(cam_clk), .dclk(dma_clk), .start(unit_start), .done(unit_done[2]), .n_checks(ub3_checks), .n_errors(ub3_errors));

    // ================================================================ main
    integer i;
    integer f;
    integer p;
    reg [63:0] desc;
    reg [255:0] expb;
    reg [31:0] daddr;
    initial begin
        vs_a = 0; de_a = 0; rgb_a = 0; ack_a = 0;
        vs_b = 0; de_b = 0; rgb_b = 0; ack_b = 0; gate_b = 1'b0;
        dmaA_desc_we = 0; dmaA_desc_idx = 0; dmaA_desc_data = 0;
        dmaA_start_valid = 0; dmaA_start_ch = 0; dmaA_start_idx = 0;
        dmaA_ld_ready = 1;
        dmaB_desc_we = 0; dmaB_desc_idx = 0; dmaB_desc_data = 0;
        dmaB_start_valid = 0; dmaB_start_ch = 0; dmaB_start_idx = 0;
        dmaB_ld_ready = 1;
        vs_c = 0; de_c = 0; rgb_c = 0; ackv_c = 0; acklen_c = 0;
        dmaC_desc_we = 0; dmaC_desc_idx = 0; dmaC_desc_data = 0;
        dmaC_start_valid = 0; dmaC_start_ch = 0; dmaC_start_idx = 0;
        dmaC_ld_ready = 1;

        repeat (8) @(posedge dma_clk);
        cam_rst_n = 1; dma_rst_n = 1; rst_n = 1;
        repeat (10) @(posedge dma_clk);

        // ---------------- u_main descriptors: 2 frames of 16 beats
        desc = {8'hFF, 8'h03, 16'd16, RING_A + 32'h0000_0200};
        dma_desc_A(8'd1, desc);
        desc = {8'd1,   8'h01, 16'd16, RING_A};
        dma_desc_A(8'd0, desc);
        start_dma_A;

        // frame 0
        send_vs_A;
        check(fstart_a == 1'b1, "main frame_start 0");
        check(fbase_a == RING_A, "main frame_base 0");
        check(fseq_a == 32'd1, "main frame_seq 1");
        frame_A(16'h1000);
        wait_wr_A(16, 200000);
        check(feof_a == 1'b1, "main frame_eof 0");

        // frame 1
        send_vs_A;
        check(fbase_a == RING_A + 32'h0000_0200, "main frame_base 1");
        check(fseq_a == 32'd2, "main frame_seq 2");
        frame_A(16'h2000);
        wait_wr_A(32, 200000);
        check(feof_a == 1'b1, "main frame_eof 1");
        repeat (20) @(posedge dma_clk);
        cmp_frame_A(9'd0, 16'h1000);
        cmp_frame_A(9'd1, 16'h2000);
        check(!dmaA_ch3_error, "main dma ch3 no error");

        // frame 3 without ACK: ring is 2 frames, so this must overflow
        send_vs_A;
        repeat (5) @(posedge cam_clk);
        check(ovf_a == 1'b1, "main ring overflow");
        check(fstart_a == 1'b0, "main no start on overflow");
        check(fseq_a == 32'd2, "main seq unchanged on overflow");

        // u_main DDR side: model counters, err[4:0], idle state, 32 beats exactly
        repeat (20) @(posedge dma_clk);
        check_ddr_A(32);

        // ---------------- u_fill: 32 frames fill the 512-deep FIFO
        for (f = 0; f < 32; f = f + 1) begin
            daddr = RING_B + f[31:0] * 32'd512;
            desc = {8'hFF, 8'h03, 16'd16, daddr};
            if (f != 31)
                desc = {(f[7:0] + 8'd1), 8'h01, 16'd16, daddr};
            dma_desc_B(f[7:0], desc);
        end

        for (f = 0; f < 32; f = f + 1) begin
            send_vs_B;
            frame_B(f[15:0] * 16'd16);
        end
        repeat (20) @(posedge cam_clk);
        check(full_b == 1'b1, "fill fifo full");
        check(fseq_b == 32'd32, "fill frame_seq 32");
        check(fbase_b == RING_B + 32'd31 * 32'd512, "fill frame_base 31");

        // start the DMA chain, then release the ODMA gate so the prefilled
        // st FIFO is consumed in order.
        start_dma_B;
        repeat (3) @(posedge dma_clk);
        @(negedge dma_clk); gate_b = 1'b1;
        wait_wr_B(512, 500000);
        repeat (50) @(posedge dma_clk);
        check(u_mem_b.n_wr_commit == 512, "fill 512 beats written");
        check(empty_b == 1'b1, "fill fifo empty after drain");
        // full 256-bit compare of all 512 beats
        for (f = 0; f < 32; f = f + 1) begin
            for (i = 0; i < 16; i = i + 1) begin
                expb = 256'd0;
                for (p = 0; p < 16; p = p + 1)
                    expb[p*16 +: 16] = f[15:0] * 16'd16 + i * 16 + p;
                if (u_mem_b.mem[(RING_B >> 5) + f * 16 + i] !== expb) begin
                    errors = errors + 1;
                    $display("FAIL: fill frame %0d beat %0d exp=%064x got=%064x",
                             f, i, expb, u_mem_b.mem[(RING_B >> 5) + f * 16 + i]);
                end
                checks = checks + 1;
            end
        end
        check(!dmaB_ch3_error, "fill dma ch3 no error");

        // u_fill DDR side: model counters, err[4:0], idle state, 512 beats exactly
        repeat (20) @(posedge dma_clk);
        check_ddr_B(512);

        // ---------------- u_run: never-stopping camera through the bridge and the real ODMA/arbiter into the DDR model, wrap of a ring
        //                  that is not a multiple of the frame (448 B frames, 1 KiB ring: slots at 0 and 448, 128 B tail)
        dma_desc_C(8'd0, {8'd1,  8'h01, 16'd14, RING_C});
        dma_desc_C(8'd1, {8'd2,  8'h01, 16'd14, RING_C + 32'd448});
        dma_desc_C(8'd2, {8'd3,  8'h01, 16'd14, RING_C});               // third frame: back to the ring base
        dma_desc_C(8'd3, {8'hFF, 8'h03, 16'd14, RING_C + 32'd448});
        start_dma_C;
        check(rd_ptr_c32 === 32'd0 && free_c32 === 32'd1024 && ovf_c === 1'b0 && busy_c === 1'b0, "run: ring state after reset");
        frame_c(0, 1, RING_C,                 1);          // slot 0
        wait_wr_C(14, 100000);
        cmp_frame_C(0, RING_C);
        chk_eq(wr_ptr_c32, 448, "run: wr_ptr after frame 1");
        chk_eq(free_c32, 576, "run: free_bytes after frame 1");
        frame_c(1, 1, RING_C + 32'd448,       2);          // slot 1
        wait_wr_C(28, 100000);
        cmp_frame_C(1, RING_C + 32'd448);
        chk_eq(wr_ptr_c32, 896, "run: wr_ptr after frame 2 (end of the last slot)");
        chk_eq(free_c32, 128, "run: free_bytes after frame 2 (tail only)");
        frame_c(99, 0, 32'd0, 0);                          // ring full: dropped, its pixels are ignored
        chk_eq(u_mem_c.n_wr_commit, 28, "run: a dropped frame writes nothing");
        chk_eq(fseq_c, 2, "run: dropped VS keeps frame_seq");
        ack_c(448, 448, 576);                              // frame 1 released
        frame_c(2, 1, RING_C,                 3);          // the third frame returns to the ring base (not at 896: that would straddle the end)
        wait_wr_C(42, 100000);
        cmp_frame_C(2, RING_C);
        chk_eq(wr_ptr_c32, 448, "run: wr_ptr after the wrapped frame");
        chk_eq(free_c32, 0, "run: free_bytes: 2 frames + ring tail in use");
        ack_c(576, 0, 576);                                // frame 2 + the 128 B tail: (frame_base 3 - RD_PTR) mod ring
        frame_c(3, 1, RING_C + 32'd448,       4);          // fourth frame in slot 1
        wait_wr_C(56, 100000);
        cmp_frame_C(3, RING_C + 32'd448);
        cmp_frame_C(2, RING_C);                            // the third frame is intact
        ack_c(448, 448, 576);                              // frame 3 released
        ack_c(448, 896, 1024);                             // frame 4 released: ring empty, RD_PTR = WR_PTR
        chk_eq(wr_ptr_c32, 896, "run: wr_ptr at the end");
        repeat (40) @(posedge dma_clk);
        chk_eq(u_mem_c.n_oob,        0, "run: model n_oob");
        chk_eq(u_mem_c.n_misal,      0, "run: model n_misal");
        chk_eq(u_mem_c.n_bad_cmd,    0, "run: model n_bad_cmd");
        chk_eq(u_mem_c.n_mask_nz,    0, "run: model n_mask_nz");
        chk_eq(u_mem_c.n_end_bad,    0, "run: model n_end_bad");
        chk_eq(u_mem_c.n_wc_over,    0, "run: model n_wc_over");
        chk_eq(u_mem_c.n_wd_over,    0, "run: model n_wd_over");
        chk_eq(u_mem_c.n_wr_cmd,     56, "run: model write commands");
        chk_eq(u_mem_c.n_wr_dat,     56, "run: model write data beats");
        chk_eq(u_mem_c.n_wr_commit,  56, "run: model committed writes");
        chk_eq(u_mem_c.n_rd_cmd,     0, "run: model read commands");
        chk_eq(ui_viol_c,            0, "run: UI master protocol violations");
        chk_eq({27'd0, errC},        0, "run: subsystem err[4:0]");
        chk_eq({27'd0, busyC},       0, "run: arbiter client_busy idle");
        chk_eq({24'd0, creditC[3*8 +: 8]}, 2, "run: client 3 credit back to 2");
        check(!dmaC_ch3_busy, "run: dma ch3 idle at end");
        check(dmaC_ch3_done, "run: dma ch3 done at end");
        check(!dmaC_ch3_error, "run: dma ch3 no error");
        scan_stray_C(RING_C >> 5, 32, stray_c);            // only the 1 KiB ring may hold data
        chk_eq(stray_c, 0, "run: stray beats outside the ring");
        check(empty_c === 1'b1 && full_c === 1'b0, "run: FIFO empty at the end");

        // ---------------- bridge scenario units (run concurrently, every domain reset by its own unit)
        @(negedge cam_clk); unit_start = 1'b1;
        wait (unit_done == 3'b111);
        repeat (4) @(posedge cam_clk);
        checks = checks + ub1_checks + ub2_checks + ub3_checks;
        errors = errors + ub1_errors + ub2_errors + ub3_errors;

        $display("TB_P10_CAMCDC: %0s checks=%0d errors=%0d",
                 (errors == 0) ? "PASS" : "FAIL", checks, errors);
        if (errors != 0) $fatal(1, "TB_P10_CAMCDC: %0d check(s) failed", errors);
        $finish;
    end

    initial begin
        #100_000_000;
        $display("TB_P10_CAMCDC: FAIL timeout checks=%0d errors=%0d",
                 checks, errors + 1);
        $fatal(1, "TB_P10_CAMCDC: global timeout");
    end
endmodule

// ====================================================================================================================
// Scenario unit of the FIX round VB for eits_p10_cam_cdc_bridge (writer + 2**AW x 256 async FIFO): a never-stopping camera
// on cclk, a behavioural DMA sink on dclk (always ready / random / bursts / blocked), the ring wrap of a ring that is not a
// multiple of the frame, the FIFO capacity (the FIFO absorbs 2**AW beats, the writer keeps two more, the rest is dropped
// whole) and recovery.  The FIFO depth is a parameter (FIFO_AW): AW = 6 / 7 / 9 are instantiated by the testbench (the
// as-built bridge passed a fixed DEPTH(512) to the FIFO and did not elaborate for AW != 9, VB-F4).
// Expectations come from this file's own pixel function and ring model (plain integers, Spec ICD D.7, INTERFACE.md 4.19/4.22).
// ====================================================================================================================
module tb_eits_p10_cam_bridge_unit #(
    parameter integer W    = 32,
    parameter integer H    = 7,
    parameter integer RING = 1024,
    parameter integer AW   = 6,
    parameter integer ID   = 1
) (
    input  wire        cclk,
    input  wire        dclk,
    input  wire        start,
    output reg         done,
    output reg  [31:0] n_checks,
    output reg  [31:0] n_errors
);
    localparam integer NPIX    = W * H;
    localparam integer BEATS   = NPIX / 16;
    localparam integer FBYTES  = NPIX * 2;
    localparam integer NSLOT   = RING / FBYTES;
    localparam integer SLOTEND = NSLOT * FBYTES;
    localparam integer TAIL    = RING - SLOTEND;
    localparam integer DEPTH   = 1 << AW;
    localparam [31:0]  RBASE   = 32'h2000_0000;
    localparam integer CAPMAX  = DEPTH + 4 * BEATS + 64;

    // ---------------------------------------------------------------- DUT
    reg         cam_rst_n = 1'b0, dma_rst_n = 1'b0;
    reg         vs = 1'b0, de = 1'b0;
    reg  [15:0] rgb565 = 16'd0;
    reg         ack_valid = 1'b0;
    reg  [31:0] ack_len = 32'd0;
    reg         st_ready = 1'b1;
    wire [31:0] wr_ptr, rd_ptr, free_bytes, frame_base, frame_seq;
    wire        frame_start, frame_eof, overflow, busy, cam_stall, st_valid, fifo_full, fifo_empty;
    wire [255:0] st_data;

    eits_p10_cam_cdc_bridge #(.W_ACTIVE(W), .H_ACTIVE(H), .RING_SIZE(RING), .FIFO_AW(AW)) u_dut (
        .cmos_pclk(cclk), .cmos_rst_n(cam_rst_n), .vs(vs), .de(de), .rgb565(rgb565),
        .ring_base(RBASE), .ack_valid(ack_valid), .ack_len(ack_len),
        .wr_ptr(wr_ptr), .rd_ptr(rd_ptr), .free_bytes(free_bytes),
        .frame_start(frame_start), .frame_eof(frame_eof), .overflow(overflow), .busy(busy),
        .frame_base(frame_base), .frame_seq(frame_seq), .cam_stall(cam_stall),
        .dma_clk(dclk), .dma_rst_n(dma_rst_n),
        .odma_st_valid(st_valid), .odma_st_ready(st_ready), .odma_st_data(st_data),
        .fifo_full(fifo_full), .fifo_empty(fifo_empty)
    );

    // ---------------------------------------------------------------- checks
    initial begin n_checks = 32'd0; n_errors = 32'd0; done = 1'b0; end
    task chk(input c, input [8*104-1:0] m);
        begin
            n_checks = n_checks + 32'd1;
            if (!c) begin
                n_errors = n_errors + 32'd1;
                $display("FAIL: [bridge unit %0d %0dx%0d ring %0d AW %0d] %0s t=%0t", ID, W, H, RING, AW, m, $time);
            end
        end
    endtask
    task chk_eq(input integer got, input integer exp, input [8*104-1:0] m);
        begin
            n_checks = n_checks + 32'd1;
            if (got !== exp) begin
                n_errors = n_errors + 32'd1;
                $display("FAIL: [bridge unit %0d %0dx%0d ring %0d AW %0d] %0s got=%0d exp=%0d t=%0t", ID, W, H, RING, AW, m, got, exp, $time);
            end
        end
    endtask

    // ---------------------------------------------------------------- reference pixel stream (bijection of the index)
    function [15:0] pxv(input integer pat, input integer i);
        reg [15:0] x;
        begin
            x = i[15:0] ^ {pat[7:0], pat[7:0]} ^ 16'h3C5A;
            x = (x * 16'h9E37) + 16'h5A5B;
            x = x ^ (x >> 7);
            pxv = x;
        end
    endfunction
    function [255:0] exp_beat(input integer pat, input integer b);
        integer k;
        reg [255:0] v;
        begin
            v = 256'd0;
            for (k = 0; k < 16; k = k + 1) v[16*k +: 16] = pxv(pat, b * 16 + k);
            exp_beat = v;
        end
    endfunction

    // ---------------------------------------------------------------- camera primitives (falling edge of cclk)
    reg         ack_now = 1'b0;
    reg  [31:0] ack_now_len = 32'd0;
    reg  [31:0] junk = 32'h2468_ACE1;
    integer     cyc_cnt = 0;
    task junk_step;
        begin junk = {junk[30:0], junk[31] ^ junk[21] ^ junk[1] ^ junk[0]}; end
    endtask
    task cyc(input v, input d, input [15:0] p);
        begin
            @(negedge cclk);
            cyc_cnt = cyc_cnt + 1;
            junk_step;
            vs = v; de = d;
            rgb565 = d ? p : junk[15:0];
            ack_valid = ack_now;
            ack_len = ack_now ? ack_now_len : (junk[16] ? ({16'd0, junk[15:0]} % (RING + 1)) : (junk ^ 32'h5A5A_A5A5));
            ack_now = 1'b0;
        end
    endtask
    task idle(input integer n);
        integer k;
        begin for (k = 0; k < n; k = k + 1) cyc(1'b0, 1'b0, 16'd0); end
    endtask

    // ---------------------------------------------------------------- DMA-side sink (falling edge of dclk)
    integer sink_mode = 0;                // 0 always ready, 1 random 50 %, 2 random bursts (<= 12 clocks low), 3 ready only once valid is seen
    integer blk = 0;                      // dma clocks the sink is blocked (counts down); blk_hold keeps it blocked until released
    reg     blk_hold = 1'b0;
    integer burst_left = 0;
    reg [31:0] srng = 32'h0DDBA11F;
    always @(negedge dclk) begin
        srng = {srng[30:0], srng[31] ^ srng[21] ^ srng[1] ^ srng[0]};
        if (blk_hold) st_ready = 1'b0;
        else if (blk > 0) begin
            st_ready = 1'b0;
            blk = blk - 1;
        end else begin
            case (sink_mode)
                0: st_ready = 1'b1;
                1: st_ready = srng[7];
                3: st_ready = (st_valid === 1'b1);       // a consumer that waits for valid: valid must not depend on ready
                default: begin
                    if (burst_left > 0) begin st_ready = 1'b0; burst_left = burst_left - 1; end
                    else begin
                        st_ready = 1'b1;
                        if (srng[10:8] == 3'd0) burst_left = 1 + ({28'd0, srng[14:11]} % 32'd12);
                    end
                end
            endcase
        end
    end

    // ---------------------------------------------------------------- monitors
    integer     cap_n = 0;
    reg [255:0] cap [0:CAPMAX-1];
    integer     n_eof = 0, n_fs = 0, fs_hi = 0, n_hold = 0, ff_seen = 0, n_x = 0, ff_clocks = 0;
    reg         eof_q = 1'b0, fs_q = 1'b0, hold_pend = 1'b0;
    reg [255:0] hold_d = 256'd0;
    always @(posedge dclk) begin     // DMA side: hold rule, capture
        if (dma_rst_n) begin
            if (hold_pend && !(st_valid === 1'b1 && st_data === hold_d)) n_hold = n_hold + 1;
            hold_pend = (st_valid === 1'b1) && !st_ready;
            hold_d = st_data;
            if (st_valid === 1'b1 && st_ready) begin
                if (cap_n < CAPMAX) cap[cap_n] = st_data;
                cap_n = cap_n + 1;
            end
            if ((^{st_valid, fifo_empty}) === 1'bx) n_x = n_x + 1;
        end else hold_pend = 1'b0;
    end
    always @(posedge cclk) begin     // camera side
        if (cam_rst_n) begin
            if (frame_eof === 1'b1 && !eof_q) n_eof = n_eof + 1;
            eof_q = (frame_eof === 1'b1);
            if (frame_start === 1'b1) begin fs_hi = fs_hi + 1; if (!fs_q) n_fs = n_fs + 1; end
            fs_q = (frame_start === 1'b1);
            if (fifo_full === 1'b1) begin ff_seen = ff_seen + 1; ff_clocks = ff_clocks + 1; end
            if ((^{frame_start, frame_eof, overflow, cam_stall, busy, fifo_full}) === 1'bx) n_x = n_x + 1;
        end else begin eof_q = 1'b0; fs_q = 1'b0; end
    end

    // ---------------------------------------------------------------- ring model (plain integers)
    integer m_used, m_rd, m_wr, m_seq, m_acc, o_h, o_t;
    reg     m_ovf;
    integer o_base [0:63];
    integer o_acc  [0:63];
    function integer m_wrap_now(input integer dummy);
        begin m_wrap_now = (TAIL != 0 && m_wr == SLOTEND) ? 1 : 0; end
    endfunction
    function integer m_need(input integer dummy);
        begin m_need = FBYTES + ((TAIL != 0 && m_wr == SLOTEND) ? TAIL : 0); end
    endfunction
    task m_reset;
        begin m_used = 0; m_rd = 0; m_wr = 0; m_seq = 0; m_acc = 0; o_h = 0; o_t = 0; m_ovf = 1'b0; end
    endtask
    integer acc_f, off_f;
    task m_vs;
        begin
            if (m_used + m_need(0) <= RING) begin
                acc_f = 1;
                off_f = (m_wrap_now(0) != 0) ? 0 : m_wr;
                m_used = m_used + m_need(0);
                m_wr = (off_f + FBYTES) % RING;
                m_seq = m_seq + 1;
                o_base[o_t % 64] = off_f; o_acc[o_t % 64] = m_acc;
                o_t = o_t + 1; m_acc = m_acc + 1;
            end else begin
                acc_f = 0; off_f = 0; m_ovf = 1'b1;
            end
        end
    endtask
    task m_ack(input integer n);
        begin
            if (n <= m_used) begin m_used = m_used - n; m_rd = (m_rd + n) % RING; end
        end
    endtask
    function integer ack_len_of(input integer variant);
        integer tgt, n;
        begin
            if (variant == 0) begin
                if (o_t - o_h > 1) tgt = o_base[(o_h + 1) % 64];
                else tgt = (o_base[o_h % 64] + FBYTES) % RING;
                n = (tgt - m_rd + RING) % RING;
                if (n == 0) n = RING;
            end else begin
                n = FBYTES + ((TAIL != 0 && o_acc[o_h % 64] >= NSLOT && (o_acc[o_h % 64] % NSLOT) == 0) ? TAIL : 0);
            end
            ack_len_of = n;
        end
    endfunction
    task check_ring(input [8*40-1:0] tag);
        begin
            chk_eq(free_bytes, RING - m_used, "free_bytes");
            chk_eq(rd_ptr, m_rd, "rd_ptr");
            chk_eq(wr_ptr, m_wr, "wr_ptr");
            chk(overflow === m_ovf, "overflow flag (sticky)");
        end
    endtask
    task do_ack(input integer n);
        begin
            ack_now = 1'b1; ack_now_len = n;
            cyc(1'b0, 1'b0, 16'd0);
            m_ack(n);
            cyc(1'b0, 1'b0, 16'd0);
            check_ring("after ACK");
        end
    endtask
    task do_ack_oldest(input integer variant);
        integer n;
        begin
            n = ack_len_of(variant);
            o_h = o_h + 1;
            do_ack(n);
        end
    endtask

    // ---------------------------------------------------------------- frame driver
    integer pat_ctr = 0;
    integer rng2 = 32'h2468_ACE1;
    task drain(input integer limit);       // the frame ended and every beat left the FIFO (camera clocks)
        integer c;
        begin
            c = 0;
            while (c < limit && (busy === 1'b1 || st_valid === 1'b1 || fifo_empty !== 1'b1)) begin cyc(1'b0, 1'b0, 16'd0); c = c + 1; end
            idle(40);
        end
    endtask
    // prof: 0 ZERO (de every clock, no blanking), 1 LINES, 2 HALF, 3 RAND
    task pixels(input integer pat, input integer prof, input integer first, input integer count);
        integer i;
        begin
            for (i = first; i < first + count; i = i + 1) begin
                case (prof)
                    0: cyc(1'b0, 1'b1, pxv(pat, i));
                    1: begin cyc(1'b0, 1'b1, pxv(pat, i)); if ((i % W) == W - 1) idle(5); end
                    2: begin cyc(1'b0, 1'b1, pxv(pat, i)); idle(1); end
                    default: begin
                           rng2 = {rng2[30:0], rng2[31] ^ rng2[21] ^ rng2[1] ^ rng2[0]};
                           if (rng2[3:0] == 4'd0) idle(1 + {30'd0, rng2[5:4]});
                           cyc(1'b0, 1'b1, pxv(pat, i));
                       end
                endcase
            end
        end
    endtask
    task begin_frame;
        begin cap_n = 0; n_eof = 0; n_fs = 0; fs_hi = 0; ff_seen = 0; end
    endtask
    task vs_pulse(input integer len);
        integer g;
        begin for (g = 0; g < len; g = g + 1) cyc(1'b1, 1'b0, 16'd0); cyc(1'b0, 1'b0, 16'd0); end
    endtask
    task check_vs_effect;
        begin
            if (acc_f != 0) begin
                chk_eq(frame_base, RBASE + off_f, "frame_base = ring_base + slot (wrap to the ring base)");
                chk_eq(frame_seq, m_seq, "frame_seq");
                chk(busy === 1'b1, "busy during the frame");
                chk(frame_base + FBYTES <= RBASE + RING, "frame inside the ring (no straddle)");
            end else begin
                chk(busy === 1'b0, "dropped VS: busy stays low");
            end
            chk_eq(n_fs, acc_f, "frame_start pulses of the VS");
            chk_eq(fs_hi, acc_f, "frame_start is one clock wide");
            check_ring("after VS");
        end
    endtask
    task check_frame_done(input integer pat, input integer accepted);
        integer b, bad;
        begin
            if (accepted != 0) begin
                chk_eq(cap_n, BEATS, "beats of the frame at the DMA side");
                bad = 0;
                for (b = 0; b < BEATS && b < CAPMAX; b = b + 1) if (cap[b] !== exp_beat(pat, b)) bad = bad + 1;
                chk_eq(bad, 0, "every beat equals the reference packing");
                chk_eq(n_eof, 1, "exactly one frame_eof rising edge");
                chk(busy === 1'b0, "idle after the frame: busy low");
                chk_eq(ff_seen, 0, "fifo_full never asserted while the DMA keeps up (T-05)");
            end else begin
                chk_eq(cap_n, 0, "dropped frame: no beat");
                chk_eq(n_eof, 0, "dropped frame: no frame_eof edge");
            end
            chk(fifo_empty === 1'b1 && fifo_full === 1'b0 && st_valid === 1'b0, "idle: FIFO empty, not full, no beat pending");
            chk(cam_stall === 1'b0, "idle: cam_stall low");
        end
    endtask
    task run_frame(input integer pat, input integer prof);
        begin
            m_vs;
            begin_frame;
            vs_pulse(2);
            check_vs_effect;
            pixels(pat, prof, 0, NPIX);
            drain(6000);
            check_frame_done(pat, acc_f);
        end
    endtask
    task flow(input integer variant, input integer nframes, input integer pbase);
        integer k;
        begin
            for (k = 0; k < nframes; k = k + 1) begin
                while ((m_used + m_need(0) > RING) && (o_t > o_h)) do_ack_oldest(variant);
                run_frame(pat_ctr, (pbase + k) % 4);
                pat_ctr = pat_ctr + 1;
            end
        end
    endtask
    task release_all(input integer variant);
        begin
            while (o_t > o_h) do_ack_oldest(variant);
            check_ring("ring empty");
            chk_eq(free_bytes, RING, "free_bytes = ring size when empty");
            chk(rd_ptr === wr_ptr, "rd_ptr = wr_ptr when empty");
        end
    endtask
    // ONE reset event for both domains: both resets are asserted together and released together (INTERFACE.md section 5)
    task do_reset(input integer cam_clocks);
        begin
            @(negedge cclk);
            cam_rst_n = 1'b0; vs = 1'b0; de = 1'b0; ack_valid = 1'b0;
            @(negedge dclk);
            dma_rst_n = 1'b0;
            repeat (cam_clocks) @(negedge cclk);
            cam_rst_n = 1'b1;
            @(negedge dclk);
            dma_rst_n = 1'b1;
            m_reset;
            begin_frame;
            idle(20);
        end
    endtask

    // lossy frame analysis at pixel level (a stream of whole frames in a row: frame k beat b = global beat k*BEATS+b)
    integer inv [0:65535];
    task analyse_prefix(input integer first_pat, input integer nbeats_expected, input [8*40-1:0] tag);
        integer g, b, bad, f;
        begin
            chk_eq(cap_n, nbeats_expected, "delivered beats (FIFO depth + the two writer beats)");
            bad = 0;
            for (g = 0; g < cap_n && g < CAPMAX; g = g + 1) begin
                f = g / BEATS; b = g % BEATS;
                if (cap[g] !== exp_beat(first_pat + f, b)) bad = bad + 1;
            end
            chk_eq(bad, 0, "delivered beats are the first beats of the stream, in order");
        end
    endtask

    // ---------------------------------------------------------------- scenarios
    integer v, sm, k2, nfr, pat0;
    initial begin
        wait (start === 1'b1);
        m_reset;
        sink_mode = 0;
        do_reset(8);
        idle(10);

        // ---- BU1 state after reset
        chk_eq(free_bytes, RING, "reset: free_bytes = ring size");
        chk(overflow === 1'b0 && busy === 1'b0 && frame_eof === 1'b0 && frame_start === 1'b0 && cam_stall === 1'b0, "reset: flags low");
        chk(fifo_empty === 1'b1 && fifo_full === 1'b0 && st_valid === 1'b0, "reset: FIFO empty, not full");

        // ---- BU2 never-stopping camera through the bridge: fill, drop on a full ring, wrap, every profile x sink behaviour
        for (v = 0; v < 2; v = v + 1) begin
            do_reset(8);
            for (k2 = 0; k2 < NSLOT; k2 = k2 + 1) begin run_frame(pat_ctr, 0); pat_ctr = pat_ctr + 1; end
            run_frame(pat_ctr, 0);                       // ring full: dropped
            pat_ctr = pat_ctr + 1;
            do_ack_oldest(v);
            run_frame(pat_ctr, 1);                       // returns to the ring base
            pat_ctr = pat_ctr + 1;
            chk_eq(frame_base, RBASE, "frame after the last slot restarts at the ring base");
            flow(v, 2 * NSLOT + 2, 0);
            release_all(v);
        end
        for (sm = 0; sm < 4; sm = sm + 1) begin
            sink_mode = sm;
            do_reset(8);
            flow(sm % 2, NSLOT + 3, sm);
            release_all(sm % 2);
        end
        sink_mode = 0;

        // ---- BU3 FIFO capacity: the DMA side is blocked, the camera does not stop.  The FIFO absorbs DEPTH beats and the writer
        //          two more (output + hold register); every further beat is dropped whole, the frame still ends after the sink
        //          resumes and the next frame is exact.
        do_reset(8);
        pat0 = pat_ctr;
        blk_hold = 1'b1;
        chk(((DEPTH % BEATS) + 2) < BEATS, "unit geometry: the frame after the last that fits loses a beat");
        nfr = DEPTH / BEATS + 1;                         // the frames that fit the FIFO, then one that overruns it
        for (k2 = 0; k2 < nfr; k2 = k2 + 1) begin
            while ((m_used + m_need(0) > RING) && (o_t > o_h)) do_ack_oldest(0);
            m_vs;
            if (k2 == 0) begin_frame;
            vs_pulse(2);
            pixels(pat_ctr, 0, 0, NPIX);
            // the last frame cannot end (the writer is full): wait for the camera-side drain of the others only
            if (k2 < nfr - 1) begin
                c_wait_end(4000);
                chk(busy === 1'b0, "frame ended into the FIFO while it has room");
            end
            pat_ctr = pat_ctr + 1;
        end
        idle(60);
        chk(fifo_full === 1'b1, "FIFO full with the DMA blocked");
        chk(fifo_empty === 1'b0 && st_valid === 1'b1, "FIFO not empty, beat offered while the DMA is blocked");
        chk(cam_stall === 1'b1, "cam_stall high while the writer cannot hand over a beat");
        chk(busy === 1'b1, "the last frame cannot end while its beats are stuck");
        chk_eq(n_eof, nfr - 1, "frame_eof of the frames that fitted");
        blk_hold = 1'b0;
        drain(20000);
        analyse_prefix(pat0, DEPTH + 2, "capacity");
        chk_eq(n_eof, nfr, "frame_eof of the last frame after the sink resumed");
        chk(busy === 1'b0, "the lossy frame ended");
        // recovery: the frames after the loss are exact
        while (o_t > o_h) do_ack_oldest(0);
        run_frame(pat_ctr, 0); pat_ctr = pat_ctr + 1;
        do_ack_oldest(0);
        run_frame(pat_ctr, 1); pat_ctr = pat_ctr + 1;
        release_all(0);

        // ---- BU4 reset (both domains, one event) in the middle of a frame with beats queued, then clean frames
        do_reset(8);
        blk_hold = 1'b1;
        m_vs; begin_frame; vs_pulse(2);
        pixels(pat_ctr, 0, 0, NPIX / 2);
        do_reset(8);
        blk_hold = 1'b0;
        idle(80);
        chk(busy === 1'b0 && st_valid === 1'b0 && fifo_empty === 1'b1 && fifo_full === 1'b0, "after reset: idle, FIFO empty");
        chk_eq(free_bytes, RING, "after reset: free_bytes = ring size");
        pat_ctr = pat_ctr + 1;
        run_frame(pat_ctr, 0); pat_ctr = pat_ctr + 1;
        do_ack_oldest(0);
        run_frame(pat_ctr, 1); pat_ctr = pat_ctr + 1;
        release_all(0);

        chk_eq(n_hold, 0, "valid/ready hold rule on odma_st_*");
        chk_eq(n_x, 0, "no X/Z on the control outputs");
        done = 1'b1;
    end

    task c_wait_end(input integer limit);   // camera clocks until busy drops
        integer c;
        begin
            c = 0;
            while (c < limit && busy === 1'b1) begin cyc(1'b0, 1'b0, 16'd0); c = c + 1; end
            idle(2);
        end
    endtask
endmodule
