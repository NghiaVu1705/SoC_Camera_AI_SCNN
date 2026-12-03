`timescale 1ns/1ps
// Camera writer -> 512x256 async FIFO -> ODMA client 3 (real eits_p10_ddr_subsys) ->
// standard native-UI DDR model -> eits_p10_preprocess -> S8 CHW tensor.  One full
// 1280x720 RGB565 frame is streamed from the same source hex used by the Python golden,
// then the coarse preprocess output is compared beat-exact with exp_coarse.hex.
//
// DDR side (CR-P0-12, INTERFACE.md 4.5 / 4.8): the memory is the executable standard
// Verification/soc_sim/models/ddr3_native_model.v with its default parameters (the runner
// pulls it in on demand).  Native UI: cmd 000 = write, 001 = read, addr = byte address >> 2,
// mask 1 = byte NOT written, one 256-bit beat per command.  The camera frame travels through
// the real subsystem and the native UI.  The preprocess master ports (arbiter clients 2 and
// 3 in the SoC; the SoC glue is not part of this TB) are served by the two local client
// models below, which access the model memory through a hierarchical back-door
// u_mem.mem[beat], beat = byte address >> 5; those back-door accesses are range checked
// against the model window and never reach the native UI, so the model counters only see
// the camera ODMA stream.  The model only covers the byte window [0, 6 MiB) and counts
// every protocol violation of the native UI; this TB asserts n_oob, n_misal, n_bad_cmd,
// n_mask_nz, n_end_bad, n_wc_over and n_wd_over stay 0 and that the subsystem err[4:0]
// stays 0.
// hclk/hresetn are tied to the UI clock/reset and the CPU window is unused (hsel=0).
//
// Required plusarg: +SRCDIR=<dir>, the directory written by
//   tools/gen_preprocess_vectors.py --out <dir>
// (this TB reads src_frame.hex and exp_coarse.hex).  There is no built-in
// default: a missing plusarg or an unreadable vector file prints
// "TB_P10_CAMPRE: FAIL ..." and terminates with a non-zero exit status.  The
// runner Verification/p10rtl/run_rtl_p10_tbs.sh regenerates the vectors and
// passes +SRCDIR itself.
module tb_eits_p10_cam_preprocess;
    // vector directory, taken from +SRCDIR= (no default)
    string srcdir;

    reg cam_clk = 0;
    reg dma_clk = 0;
    always #3.5 cam_clk = ~cam_clk;
    always #5   dma_clk = ~dma_clk;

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

    // equality check that reports the offending value and the phase tag ctx
    reg [8*8-1:0] ctx;
    task chk_eq(input integer got, input integer exp, input [8*48-1:0] what);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL: [%0s] %0s got=%0d exp=%0d t=%0t", ctx, what, got, exp, $time);
            end
        end
    endtask

    reg cam_rst_n = 0, dma_rst_n = 0;

    // ---------------------------------------------------------------- memory map
    // The standard model covers the byte window [0, 0x0060_0000) (196 608 beats of 32 B).  The camera
    // raw frame sits in the upper half of the window, the coarse tensor below it; the two regions
    // do not overlap.  (The 8 MiB camera ring of u_cam extends past the window end; only its first
    // frame is ever written, and the stray-beat scan and n_oob would flag anything else.)
    localparam [31:0]  RAW_BASE     = 32'h0040_0000;   // camera raw frame = PRE_SRC
    localparam [31:0]  DST_BASE     = 32'h0010_0000;   // coarse tensor    = PRE_DST
    localparam [31:0]  WIN_BYTES    = 32'h0060_0000;   // byte window of the standard model
    localparam integer RAW_BEATS    = 57600;           // 1280 x 720 x 2 B / 32 B
    localparam integer TENSOR_BEATS = 23040;           // 3 x 384 x 640 B / 32 B
    localparam integer MEM_BEATS    = 196608;          // default MEM_BEATS of ddr3_native_model

    reg [255:0] src_beats [0:57599];
    reg [255:0] exp_mem [0:23039];

    // ---------------------------------------------------------------- camera bridge
    reg         vs, de;
    reg  [15:0] rgb565;
    wire [31:0] wr_ptr, rd_ptr, free_bytes, frame_base, frame_seq;
    wire        frame_start, frame_eof, overflow, busy, cam_stall;
    wire        odma_st_valid, odma_st_ready;
    wire [255:0] odma_st_data;
    wire        fifo_full, fifo_empty;

    eits_p10_cam_cdc_bridge #(
        .W_ACTIVE(16'd1280), .H_ACTIVE(16'd720), .RING_SIZE(32'h0080_0000)
    ) u_cam (
        .cmos_pclk(cam_clk), .cmos_rst_n(cam_rst_n),
        .vs(vs), .de(de), .rgb565(rgb565),
        .ring_base(RAW_BASE), .ack_valid(1'b0), .ack_len(32'd0),
        .wr_ptr(wr_ptr), .rd_ptr(rd_ptr), .free_bytes(free_bytes),
        .frame_start(frame_start), .frame_eof(frame_eof), .overflow(overflow),
        .busy(busy), .frame_base(frame_base), .frame_seq(frame_seq),
        .cam_stall(cam_stall),
        .dma_clk(dma_clk), .dma_rst_n(dma_rst_n),
        .odma_st_valid(odma_st_valid), .odma_st_ready(odma_st_ready),
        .odma_st_data(odma_st_data), .fifo_full(fifo_full),
        .fifo_empty(fifo_empty)
    );

    // ---------------------------------------------------------------- DDR subsys + standard native model
    reg          dma_desc_we;
    reg  [7:0]   dma_desc_idx;
    reg  [63:0]  dma_desc_data;
    reg          dma_start_valid, dma_start_ch;
    reg  [7:0]   dma_start_idx;
    wire         dma_ld_valid;
    reg          dma_ld_ready;
    wire [255:0] dma_ld_data;
    wire         dma_ld_last;
    wire         dma_ch2_busy, dma_ch2_done, dma_ch2_error;
    wire         dma_ch3_busy, dma_ch3_done, dma_ch3_error;
    wire         dma_irq_done, dma_irq_error;
    wire [31:0]  dma_status;

    wire [2:0]   ui_cmd;
    wire         ui_cmd_en;
    wire [28:0]  ui_addr;
    wire         ui_cmd_ready;
    wire         ui_wr_rdy;
    wire [255:0] ui_wr_data;
    wire         ui_wr_en, ui_wr_end;
    wire [31:0]  ui_wr_mask;
    wire [255:0] ui_rd_data;
    wire         ui_rd_valid, ui_rd_end;
    wire         ui_burst;
    wire [4:0]   client_busy;
    wire [39:0]  client_credit;
    wire [4:0]   ddr_err;

    ddr3_native_model u_mem (
        .clk(dma_clk), .rst_n(dma_rst_n),
        .cmd(ui_cmd), .cmd_en(ui_cmd_en), .addr(ui_addr), .cmd_ready(ui_cmd_ready),
        .wr_data_rdy(ui_wr_rdy), .wr_data(ui_wr_data), .wr_data_en(ui_wr_en),
        .wr_data_end(ui_wr_end), .wr_data_mask(ui_wr_mask),
        .rd_data(ui_rd_data), .rd_data_valid(ui_rd_valid), .rd_data_end(ui_rd_end)
    );

    eits_p10_ddr_subsys u_ddr (
        .clk(dma_clk), .rst_n(dma_rst_n),
        .vfb_cmd_en(1'b0), .vfb_cmd_ready(), .vfb_cmd(3'd0), .vfb_addr(29'd0),
        .vfb_wr_data_en(1'b0), .vfb_wr_data_rdy(), .vfb_wr_data(256'd0),
        .vfb_wr_data_mask(32'd0), .vfb_rd_data_valid(), .vfb_rd_data(),
        .vfb_rd_data_end(),
        .dma_desc_we(dma_desc_we), .dma_desc_idx(dma_desc_idx),
        .dma_desc_data(dma_desc_data),
        .dma_start_valid(dma_start_valid), .dma_start_ch(dma_start_ch),
        .dma_start_idx(dma_start_idx),
        .dma_ld_valid(dma_ld_valid), .dma_ld_ready(dma_ld_ready),
        .dma_ld_data(dma_ld_data), .dma_ld_last(dma_ld_last),
        .dma_st_valid(odma_st_valid), .dma_st_ready(odma_st_ready),
        .dma_st_data(odma_st_data),
        .dma_ch2_busy(dma_ch2_busy), .dma_ch2_done(dma_ch2_done),
        .dma_ch2_error(dma_ch2_error),
        .dma_ch3_busy(dma_ch3_busy), .dma_ch3_done(dma_ch3_done),
        .dma_ch3_error(dma_ch3_error),
        .dma_irq_done(dma_irq_done), .dma_irq_error(dma_irq_error),
        .dma_status(dma_status),
        .hclk(dma_clk), .hresetn(dma_rst_n),
        .hsel(1'b0), .haddr(32'd0), .htrans(2'd0), .hwrite(1'b0),
        .hsize(3'd0), .hburst(3'd0), .hprot(4'd0), .hwdata(64'd0),
        .hrdata(), .hready(), .hresp(),
        .mi_cmd(ui_cmd), .mi_cmd_en(ui_cmd_en), .mi_addr(ui_addr),
        .mi_cmd_ready(ui_cmd_ready), .mi_wr_data_rdy(ui_wr_rdy),
        .mi_wr_data(ui_wr_data), .mi_wr_data_en(ui_wr_en),
        .mi_wr_data_end(ui_wr_end), .mi_wr_data_mask(ui_wr_mask),
        .mi_rd_data(ui_rd_data), .mi_rd_data_valid(ui_rd_valid),
        .mi_rd_data_end(ui_rd_end), .mi_burst(ui_burst),
        .client_busy(client_busy), .client_credit(client_credit),
        .err(ddr_err)
    );

    // passive monitor of the native-UI master side (INTERFACE.md 4.5): mi_burst held 1, mi_wr_data_end =
    // mi_wr_data_en, commands are 000 (write) / 001 (read) with a beat-aligned address, no X on the strobes
    integer ui_viol;
    wire ui_bad = $isunknown({ui_cmd_en, ui_wr_en, ui_burst, ui_wr_end}) ||
                  (ui_burst !== 1'b1) || (ui_wr_end !== ui_wr_en) ||
                  (ui_cmd_en && ($isunknown({ui_cmd, ui_addr}) || (ui_cmd > 3'd1) || (ui_addr[2:0] != 3'd0)));
    always @(posedge dma_clk) begin
        if (!dma_rst_n) ui_viol <= 0;
        else if (ui_bad) ui_viol <= ui_viol + 1;
    end

    // ---------------------------------------------------------------- preprocess + DDR client 2/3
    reg         psel, penable, pwrite;
    reg  [7:0]  paddr;
    reg  [31:0] pwdata;
    wire [31:0] prdata;
    wire        pready, pslverr, pre_busy, pre_done, pre_error,
                pre_done_pulse, pre_error_pulse;

    // Back-door accounting of the two client models: accesses outside the model window or not
    // 32-byte aligned (bd_bad_*), and accesses outside the expected source / tensor region (*_out).
    integer bd_bad_r, bd_bad_w, src_out, dst_out, mask_bad;

    // client 2 read model
    wire        src_req_valid, src_req_ready;
    wire [31:0] src_req_addr;
    wire [7:0]  src_req_beats, src_req_tag;
    reg         src_rdata_valid, src_rdata_last, src_rsp_done;
    reg  [255:0] src_rdata;
    reg  [7:0]  src_rdata_tag;
    reg  [31:0] r_addr;
    reg  [7:0]  r_beats, r_count;
    reg         r_busy, r_gap, r_rsp_pend;
    wire [31:0] r_cur = r_addr + {19'd0, r_count, 5'd0};

    assign src_req_ready = !r_busy;
    always @(posedge dma_clk) begin
        if (!dma_rst_n) begin
            src_rdata_valid <= 1'b0; src_rdata <= 256'd0;
            src_rdata_last <= 1'b0; src_rdata_tag <= 8'd0;
            src_rsp_done <= 1'b0;
            r_addr <= 32'd0; r_beats <= 8'd0; r_count <= 8'd0;
            r_busy <= 1'b0; r_gap <= 1'b0; r_rsp_pend <= 1'b0;
            bd_bad_r <= 0; src_out <= 0;
        end else begin
            src_rdata_valid <= 1'b0; src_rdata_last <= 1'b0;
            src_rsp_done <= 1'b0;
            if (r_rsp_pend) begin
                src_rsp_done <= 1'b1; r_rsp_pend <= 1'b0;
            end
            if (!r_busy) begin
                if (src_req_valid) begin
                    r_addr <= src_req_addr;
                    r_beats <= (src_req_beats == 8'd0) ? 8'd1 : src_req_beats;
                    r_count <= 8'd0; r_busy <= 1'b1; r_gap <= 1'b0;
                end
            end else if (r_gap) begin
                r_gap <= 1'b0;
            end else begin
                src_rdata_valid <= 1'b1;
                src_rdata <= u_mem.mem[r_cur >> 5];
                if (r_cur >= WIN_BYTES || r_cur[4:0] != 5'd0) bd_bad_r <= bd_bad_r + 1;
                if (r_cur < RAW_BASE || r_cur >= RAW_BASE + RAW_BEATS * 32) src_out <= src_out + 1;
                src_rdata_last <= (r_count + 8'd1 == r_beats);
                if (r_count + 8'd1 == r_beats) begin
                    r_busy <= 1'b0; r_rsp_pend <= 1'b1;
                end else begin
                    r_count <= r_count + 8'd1;
                    if (r_count[2:0] == 3'd7) r_gap <= 1'b1;
                end
            end
        end
    end

    // client 3 write model
    wire        dst_req_valid, dst_req_ready;
    wire [31:0] dst_req_addr;
    wire [7:0]  dst_req_beats, dst_req_tag;
    wire        dst_wdata_valid, dst_wdata_ready;
    wire [255:0] dst_wdata;
    wire [31:0] dst_wmask;
    wire        dst_rsp_done;
    reg  [31:0] w_addr;
    reg  [7:0]  w_beats, w_count;
    reg         w_busy, w_ready, w_rsp_pend;
    integer     tensor_writes;
    wire [31:0] w_cur = w_addr + {19'd0, w_count, 5'd0};
    // dst_wmask is a BYTE ENABLE (1 = write, INTERFACE.md 4.5); expanded to a bit mask for the merge write
    function [255:0] be256(input [31:0] be);
        integer b;
        begin
            for (b = 0; b < 32; b = b + 1) be256[8*b +: 8] = {8{be[b]}};
        end
    endfunction
    assign dst_req_ready = !w_busy;
    assign dst_wdata_ready = w_busy && w_ready;
    always @(posedge dma_clk) begin
        if (!dma_rst_n) begin
            w_addr <= 32'd0; w_beats <= 8'd0; w_count <= 8'd0;
            w_busy <= 1'b0; w_ready <= 1'b0; w_rsp_pend <= 1'b0;
            tensor_writes <= 0;
            bd_bad_w <= 0; dst_out <= 0; mask_bad <= 0;
        end else begin
            if (w_rsp_pend) w_rsp_pend <= 1'b0;
            if (!w_busy) begin
                w_ready <= 1'b0;
                if (dst_req_valid) begin
                    w_addr <= dst_req_addr;
                    w_beats <= (dst_req_beats == 8'd0) ? 8'd1 : dst_req_beats;
                    w_count <= 8'd0; w_busy <= 1'b1; w_ready <= 1'b0;
                end
            end else if (!w_ready) begin
                w_ready <= 1'b1;
            end else if (dst_wdata_valid) begin
                u_mem.mem[w_cur >> 5] <= (u_mem.mem[w_cur >> 5] & ~be256(dst_wmask)) |
                                         (dst_wdata & be256(dst_wmask));
                if (dst_wmask !== 32'hFFFF_FFFF) mask_bad <= mask_bad + 1;
                if (w_cur >= WIN_BYTES || w_cur[4:0] != 5'd0) bd_bad_w <= bd_bad_w + 1;
                if (w_cur < DST_BASE || w_cur >= DST_BASE + TENSOR_BEATS * 32) dst_out <= dst_out + 1;
                tensor_writes <= tensor_writes + 1;
                if (w_count + 8'd1 == w_beats) begin
                    w_busy <= 1'b0; w_ready <= 1'b0; w_rsp_pend <= 1'b1;
                end else begin
                    w_count <= w_count + 8'd1;
                end
            end
        end
    end
    reg dst_rsp_done_r;
    assign dst_rsp_done = dst_rsp_done_r;
    always @(posedge dma_clk) begin
        if (!dma_rst_n) dst_rsp_done_r <= 1'b0;
        else dst_rsp_done_r <= w_rsp_pend;
    end

    eits_p10_preprocess u_pre (
        .clk(dma_clk), .rst_n(dma_rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite),
        .paddr(paddr), .pwdata(pwdata), .prdata(prdata),
        .pready(pready), .pslverr(pslverr),
        .src_req_valid(src_req_valid), .src_req_ready(src_req_ready),
        .src_req_addr(src_req_addr), .src_req_beats(src_req_beats),
        .src_req_tag(src_req_tag),
        .src_rdata_valid(src_rdata_valid), .src_rdata(src_rdata),
        .src_rdata_last(src_rdata_last), .src_rdata_tag(src_rdata_tag),
        .src_rsp_done(src_rsp_done),
        .dst_req_valid(dst_req_valid), .dst_req_ready(dst_req_ready),
        .dst_req_addr(dst_req_addr), .dst_req_beats(dst_req_beats),
        .dst_req_tag(dst_req_tag),
        .dst_wdata_valid(dst_wdata_valid), .dst_wdata_ready(dst_wdata_ready),
        .dst_wdata(dst_wdata), .dst_wmask(dst_wmask),
        .dst_rsp_done(dst_rsp_done),
        .busy(pre_busy), .done(pre_done), .error(pre_error),
        .done_pulse(pre_done_pulse), .error_pulse(pre_error_pulse)
    );

    // ---------------------------------------------------------------- APB
    task apb_write(input [7:0] a, input [31:0] d);
        begin
            @(negedge dma_clk);
            psel = 1; penable = 0; pwrite = 1; paddr = a; pwdata = d;
            @(negedge dma_clk); penable = 1;
            @(posedge dma_clk); while (!pready) @(posedge dma_clk);
            @(negedge dma_clk); psel = 0; penable = 0; pwrite = 0;
        end
    endtask

    task apb_read(input [7:0] a, output [31:0] d);
        begin
            @(negedge dma_clk);
            psel = 1; penable = 0; pwrite = 0; paddr = a;
            @(negedge dma_clk); penable = 1;
            @(posedge dma_clk); d = prdata;
            @(negedge dma_clk); psel = 0; penable = 0;
        end
    endtask

    // ---------------------------------------------------------------- camera stream
    integer row, bx, p;
    string path;

    // A missing vector file must fail loudly (non-zero exit status) instead of
    // letting $readmemh leave the expectation memory at X.
    task automatic require_file(input string p);
        integer f;
        begin
            f = $fopen(p, "r");
            if (f == 0) begin
                $display("TB_P10_CAMPRE: FAIL cannot open vector file %0s", p);
                $fatal(1, "TB_P10_CAMPRE: cannot open vector file");
            end
            $fclose(f);
        end
    endtask
    task send_frame;
        begin
            @(negedge cam_clk); vs = 1;
            @(negedge cam_clk); vs = 0;
            de = 0;
            for (row = 0; row < 720; row = row + 1) begin
                for (bx = 0; bx < 80; bx = bx + 1) begin
                    for (p = 0; p < 16; p = p + 1) begin
                        @(negedge cam_clk);
                        // The writer samples every cycle with DE asserted.
                        // Idle the stimulus while waiting so the last pixel
                        // is not presented again as a new one.
                        while (cam_stall) begin
                            de = 0;
                            @(negedge cam_clk);
                        end
                        rgb565 = src_beats[row * 80 + bx][16*p +: 16];
                        de = 1;
                    end
                end
            end
            @(negedge cam_clk); de = 0;
            while (!frame_eof) @(posedge cam_clk);
        end
    endtask

    // beats committed to the model memory (one command + one data beat per write)
    task wait_writes(input integer n, input integer limit);
        integer c;
        begin
            c = 0;
            while (u_mem.n_wr_commit < n && c < limit) begin
                @(posedge dma_clk); c = c + 1;
            end
        end
    endtask

    task wait_pre(input integer limit, output ok);
        integer c;
        reg [31:0] st;
        reg started;
        begin
            ok = 0; c = 0; started = 0;
            while (c < limit) begin
                @(posedge dma_clk); c = c + 1;
                if (pre_busy) started = 1;
                if (started && !pre_busy && (pre_done || pre_error)) c = limit;
            end
            apb_read(8'h40, st);
            ok = (pre_done && !pre_error);
        end
    endtask

    // non-zero beats of the model memory outside the camera frame region and, when with_tensor is set,
    // outside the tensor region as well: stray or aliased writes of the native UI / the back-door
    task scan_stray(input with_tensor, output integer cnt);
        integer k;
        reg in_raw, in_dst;
        begin
            cnt = 0;
            for (k = 0; k < MEM_BEATS; k = k + 1) begin
                in_raw = (k >= (RAW_BASE >> 5)) && (k < (RAW_BASE >> 5) + RAW_BEATS);
                in_dst = with_tensor && (k >= (DST_BASE >> 5)) && (k < (DST_BASE >> 5) + TENSOR_BEATS);
                if (!in_raw && !in_dst && (u_mem.mem[k] !== 256'd0)) cnt = cnt + 1;
            end
        end
    endtask

    // native-UI side checks: model protocol counters, exact beat accounting of the camera ODMA write
    // stream, subsystem error flags, arbiter/DMA idle state, no stray beats in the model memory
    integer stray;
    task check_ddr_native(input with_tensor);
        begin
            chk_eq($size(u_mem.mem),   MEM_BEATS, "model MEM_BEATS is the default");
            chk_eq(u_mem.n_oob,        0, "model n_oob");
            chk_eq(u_mem.n_misal,      0, "model n_misal");
            chk_eq(u_mem.n_bad_cmd,    0, "model n_bad_cmd");
            chk_eq(u_mem.n_mask_nz,    0, "model n_mask_nz");
            chk_eq(u_mem.n_end_bad,    0, "model n_end_bad");
            chk_eq(u_mem.n_wc_over,    0, "model n_wc_over");
            chk_eq(u_mem.n_wd_over,    0, "model n_wd_over");
            chk_eq(u_mem.n_wr_cmd,     RAW_BEATS, "model write commands");
            chk_eq(u_mem.n_wr_dat,     RAW_BEATS, "model write data beats");
            chk_eq(u_mem.n_wr_commit,  RAW_BEATS, "model committed writes");
            chk_eq(u_mem.n_rd_cmd,     0, "model read commands");
            chk_eq(u_mem.n_rd_ret,     0, "model read returns");
            chk_eq(ui_viol,            0, "UI master protocol violations");
            chk_eq({27'd0, ddr_err},   0, "subsystem err[4:0]");
            chk_eq({27'd0, client_busy}, 0, "arbiter client_busy idle");
            chk_eq({24'd0, client_credit[3*8 +: 8]}, 2, "client 3 credit back to 2");
            check(!dma_ch3_busy, "dma ch3 idle");
            check(dma_ch3_done, "dma ch3 done");
            check(!dma_ch2_busy && !dma_ch2_error, "dma ch2 untouched");
            scan_stray(with_tensor, stray);
            chk_eq(stray,              0, "stray beats outside the regions");
        end
    endtask

    integer i;
    reg [31:0] st;
    reg ok;
    reg [63:0] desc;

    initial begin
        ctx = "setup";
        vs = 0; de = 0; rgb565 = 0;
        dma_desc_we = 0; dma_desc_idx = 0; dma_desc_data = 0;
        dma_start_valid = 0; dma_start_ch = 0; dma_start_idx = 0;
        dma_ld_ready = 1;
        psel = 0; penable = 0; pwrite = 0; paddr = 0; pwdata = 0;

        if (!$value$plusargs("SRCDIR=%s", srcdir)) begin
            $display("TB_P10_CAMPRE: FAIL missing +SRCDIR=<dir> (gen_preprocess_vectors.py --out output)");
            $fatal(1, "TB_P10_CAMPRE: missing +SRCDIR");
        end
        require_file({srcdir, "/src_frame.hex"});
        require_file({srcdir, "/exp_coarse.hex"});
        path = {srcdir, "/src_frame.hex"};
        $readmemh(path, src_beats, 0, 57599);
        path = {srcdir, "/exp_coarse.hex"};
        $readmemh(path, exp_mem, 0, 23039);

        repeat (8) @(posedge dma_clk);
        cam_rst_n = 1; dma_rst_n = 1;
        repeat (10) @(posedge dma_clk);

        // one 1280x720 frame through writer -> FIFO -> ODMA -> DDR
        desc = {8'hFF, 8'h03, 16'd57600, RAW_BASE};
        @(negedge dma_clk);
        dma_desc_we = 1; dma_desc_idx = 8'd0; dma_desc_data = desc;
        @(negedge dma_clk); dma_desc_we = 0;
        @(negedge dma_clk);
        dma_start_valid = 1; dma_start_ch = 1; dma_start_idx = 8'd0;
        @(negedge dma_clk); dma_start_valid = 0;

        send_frame;
        check(frame_base == RAW_BASE, "camera frame_base");
        check(frame_seq == 32'd1, "camera frame_seq");
        wait_writes(57600, 4000000);
        check(u_mem.n_wr_commit == 57600, "camera beats written to DDR");
        check(!dma_ch3_error, "camera dma no error");

        // camera raw frame in DDR must equal the source beats
        for (i = 0; i < 57600; i = i + 1) begin
            if (u_mem.mem[(RAW_BASE >> 5) + i] !== src_beats[i]) begin
                errors = errors + 1;
                if (errors < 8)
                    $display("FAIL: camera beat %0d exp=%064x got=%064x",
                             i, src_beats[i], u_mem.mem[(RAW_BASE >> 5) + i]);
            end
            checks = checks + 1;
        end
        $display("TB_P10_CAMPRE: camera path checks done errors=%0d", errors);

        // camera ODMA path through the native UI: protocol counters, beat accounting, err, idle state
        repeat (20) @(posedge dma_clk);
        ctx = "camera";
        check_ddr_native(1'b0);

        // coarse preprocess from DDR -> tensor
        apb_write(8'h04, RAW_BASE);
        apb_write(8'h08, DST_BASE);
        apb_write(8'h0C, {16'd384, 16'd640});
        apb_write(8'h10, {16'd0, 16'd0});
        apb_write(8'h14, {16'd720, 16'd1280});
        apb_write(8'h18, {16'd512, 16'd512});
        apb_write(8'h20, 32'd65536);
        apb_write(8'h30, 32'd65536);
        apb_write(8'h44, 32'd1);
        apb_write(8'h00, 32'd1);
        wait_pre(4000000, ok);
        check(ok, "preprocess job done");
        check(!pre_error, "preprocess no error");

        for (i = 0; i < 23040; i = i + 1) begin
            if (u_mem.mem[(DST_BASE >> 5) + i] !== exp_mem[i]) begin
                errors = errors + 1;
                if (errors < 16)
                    $display("FAIL: tensor beat %0d exp=%064x got=%064x",
                             i, exp_mem[i], u_mem.mem[(DST_BASE >> 5) + i]);
            end
            checks = checks + 1;
        end
        check(tensor_writes == 23040, "tensor write beat count");

        // back-door accesses of the preprocess client models stay inside the model window, aligned, and
        // inside the source frame / tensor region respectively
        ctx = "preproc";
        chk_eq(bd_bad_r, 0, "preprocess src reads inside the window");
        chk_eq(bd_bad_w, 0, "preprocess dst writes inside the window");
        chk_eq(src_out,  0, "preprocess src reads inside the frame");
        chk_eq(dst_out,  0, "preprocess dst writes inside the tensor");
        chk_eq(mask_bad, 0, "preprocess dst_wmask is a full byte enable");

        // the preprocess phase does not touch the native UI: the counters and err[4:0] must be unchanged
        repeat (20) @(posedge dma_clk);
        ctx = "final";
        check_ddr_native(1'b1);

        repeat (20) @(posedge dma_clk);
        $display("TB_P10_CAMPRE: %0s checks=%0d errors=%0d",
                 (errors == 0) ? "PASS" : "FAIL", checks, errors);
        if (errors != 0) $fatal(1, "TB_P10_CAMPRE: %0d check(s) failed", errors);
        $finish;
    end

    initial begin
        #200_000_000;
        $display("TB_P10_CAMPRE: FAIL timeout checks=%0d errors=%0d",
                 checks, errors + 1);
        $fatal(1, "TB_P10_CAMPRE: global timeout");
    end
endmodule
