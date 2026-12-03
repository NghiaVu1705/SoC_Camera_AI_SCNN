`timescale 1ns/1ps
// vfb_behav_model - mô hình hành vi của IP Gowin Video Frame Buffer 2.4, module EITS_VFB_RGB565_TRIPLE_720P (RGB565, ba khung đệm, burst 32, FIFO 2048,
// Image_Size 0x80000), thay cho lõi mã hoá trong mô phỏng hệ thống. Danh sách cổng đúng như ip/gowin/vfb_rgb565_triple_720p_fpg676/..._tmp.v (28 cổng).
// Ngữ nghĩa lấy từ báo cáo A1 §3 (hợp đồng frontend của tiền nhiệm, README của IP): KHÔNG phải đo trên IP thật; mọi chỗ khác biệt có thể có đều [UNKNOWN].
//
// Đầu vào video (I_vin0_clk): cạnh xuống của I_vin0_vs_n (vs dương ở top) mở một khung; khi I_vin0_de = 1 điểm ảnh I_vin0_data được ghép 16 điểm/beat 256 bit
//   (điểm k của beat ở bit [16k +: 16]), mỗi beat đi vào FIFO ghi (WF_BEATS beat, mặc định 256 = 8 KiB) cùng địa chỉ native của nó
//   (khe * SLOT_STRIDE + 8 * số beat trong khung; khung 1280x720 = IMG_BEATS = 57 600 beat; beat vượt IMG_BEATS bị bỏ). FIFO đầy: beat bị bỏ, đếm n_drop_full
//   (địa chỉ vẫn tiến: để lại "lỗ" trong ảnh), O_vin0_fifo_full = 1 khi FIFO đầy. Khung rỗng (vs liền vs, không có điểm ảnh) không đổi khe.
// Ba khung đệm do MỘT bộ quản lý khe (trong miền dma, xử lý tuần tự hai loại sự kiện nên không phụ thuộc thứ tự cạnh vs của hai bên):
//   * sự kiện "hết khung ghi" (vs kế tiếp có điểm ảnh): latest = khe vừa ghi, latest_seq = tổng số beat đã đẩy vào FIFO tới lúc đó; wslot mới = khe thấp nhất khác rslot
//     và khác latest (luôn có vì chỉ có 2 khe bị loại trong 3);
//   * sự kiện "đầu khung hiển thị" (vs ở đầu ra): rslot = latest (nếu đã có), xả FIFO đọc, và việc ĐỌC chỉ bắt đầu khi lõi DDR3 đã nhận hết beat tới latest_seq
//     (đọc-sau-ghi): độ trễ hiển thị là một khung và không bao giờ đọc một khe đang ghi.
// Đường DMA (I_dma_clk): phát burst BURST lệnh liền nhau (ghi: lệnh cmd = 0 kèm wr_data, wr_data_end = wr_data_en, mask = 0; đọc: cmd = 1); lệnh và dữ liệu của MỘT beat
//   được trình CÙNG LÚC và mỗi bên giữ cho tới khi được nhận riêng (valid/ready); beat tiếp theo chỉ trình khi cả hai đã được nhận. Ghi và đọc luân phiên nhau (một burst
//   mỗi lần); ghi chạy khi FIFO có >= BURST beat hoặc có khung vừa kết thúc (xả nốt); đọc chạy khi FIFO đọc còn chỗ, khung hiển thị còn beat và cổng đọc-sau-ghi đã mở.
//   Chỉ làm việc khi I_rst_n = 1 và I_init_calib_complete = 1.
// Đầu ra video (I_vout0_clk): I_vout0_de là yêu cầu đọc: mỗi nhịp de = 1 lấy một điểm ảnh ra (hết FIFO: điểm ảnh 0 và n_underrun tăng), và
//   O_vout0_den / O_vout0_data xuất hiện đúng HAI nhịp I_vout0_clk SAU I_vout0_de (độ trễ den = 2, như top giả định: Pout_*_dn[1]); O_vout0_data = 0 khi den = 0.
//   O_vout0_fifo_empty = 1 khi FIFO đọc rỗng (mức, thanh ghi). Khung hiển thị đầu tiên sau reset (chưa có khung nào hoàn tất) đọc khe 0 còn trống: toàn điểm ảnh 0.
// Reset (I_rst_n = 0, bất đồng bộ): xoá mọi con trỏ, hàng đợi, latest = -1, rslot = wslot = 0, đầu ra video 0, đầu ra DDR3 không hoạt động (cmd_en = wr_data_en = wr_data_end = 0).
//   Móc rst_out_hostile = 1: trong reset wr_data_end = 1 (khác wr_data_en): mô phỏng khả năng IP thật có trạng thái reset của đầu ra không "nghỉ" ([UNKNOWN]).
// Móc kiểm thử (reg/integer, testbench ghi qua tên phân cấp):
//   fault_en, fault_pix, fault_xor : khi fault_en = 1, điểm ảnh thứ fault_pix của mỗi khung hiển thị bị XOR với fault_xor (hỏng một bit trong đường đọc)
//   fault_drop                     : 1 = hạ O_vout0_den cho điểm ảnh fault_pix của khung hiển thị (thiếu một từ: số từ ở đầu ra đổi)
//   inj_full, inj_empty            : ép mức O_vin0_fifo_full / O_vout0_fifo_empty = 1 (không ảnh hưởng dữ liệu)
//   inj_mask                       : 1 = O_wr_data_mask = 32'h1 (mô hình DDR3 đếm n_mask_nz, bộ giám sát đặt cờ [3])
//   rst_out_hostile                : xem trên;  trace: 1 = in một dòng ở mỗi sự kiện khung (gỡ lỗi)
// Bộ đếm: vin_frames, vout_frames, n_wr_beats, n_rd_cmds, n_rd_beats, n_drop_full, n_drop_img, n_underrun, n_rf_over, n_rd_stale, n_rd_unexp; trạng thái wslot, rslot, latest.
// Hai bộ đếm kiểm keo ở top (testbench kiểm bằng 0 ở cuối mọi kịch bản): n_run_nocalib = số nhịp dma_clk mà VFB ra khỏi reset khi init_calib_complete = 0;
// n_rd_end_bad = số nhịp dma_clk (DDR3 đã hiệu chỉnh) mà I_rd_data_end khác I_rd_data_valid (mô hình DDR3 luôn trả valid = end).
module EITS_VFB_RGB565_TRIPLE_720P #(
    parameter integer IMG_BEATS   = 57600,
    parameter integer SLOT_STRIDE = 524288,
    parameter integer WF_BEATS    = 256,
    parameter integer RF_BEATS    = 256,
    parameter integer BURST       = 32
) (
    input  wire         I_rst_n,
    input  wire         I_dma_clk,
    input  wire [0:0]   I_wr_halt,
    input  wire [0:0]   I_rd_halt,
    input  wire         I_vin0_clk,
    input  wire         I_vin0_vs_n,
    input  wire         I_vin0_de,
    input  wire [15:0]  I_vin0_data,
    output wire         O_vin0_fifo_full,
    input  wire         I_vout0_clk,
    input  wire         I_vout0_vs_n,
    input  wire         I_vout0_de,
    output reg          O_vout0_den,
    output reg  [15:0]  O_vout0_data,
    output wire         O_vout0_fifo_empty,
    input  wire         I_cmd_ready,
    output reg  [2:0]   O_cmd,
    output reg          O_cmd_en,
    output reg  [28:0]  O_addr,
    input  wire         I_wr_data_rdy,
    output reg          O_wr_data_en,
    output reg          O_wr_data_end,
    output reg  [255:0] O_wr_data,
    output wire [31:0]  O_wr_data_mask,
    input  wire         I_rd_data_valid,
    input  wire         I_rd_data_end,
    input  wire [255:0] I_rd_data,
    input  wire         I_init_calib_complete
);
    // ------------------------------------------------------------------ móc và bộ đếm
    reg        fault_en = 1'b0, fault_drop = 1'b0;
    integer    fault_pix = 1000;
    reg [15:0] fault_xor = 16'h0001;
    reg        inj_full = 1'b0, inj_empty = 1'b0, rst_out_hostile = 1'b0, trace = 1'b0;

    integer vin_frames = 0, vout_frames = 0, n_wr_beats = 0, n_rd_cmds = 0, n_rd_beats = 0;
    integer n_drop_full = 0, n_drop_img = 0, n_underrun = 0, n_rf_over = 0, n_rd_stale = 0, n_rd_unexp = 0;
    // nhịp dma_clk mà VFB không ở trạng thái reset (I_rst_n = 1) trong khi DDR3 chưa hiệu chỉnh (init_calib_complete = 0): ý định của keo là reset VFB tới hết hiệu chỉnh
    integer n_run_nocalib = 0;
    always @(posedge I_dma_clk) if (I_rst_n === 1'b1 && I_init_calib_complete !== 1'b1) n_run_nocalib = n_run_nocalib + 1;
    // nhịp dma_clk (DDR3 đã hiệu chỉnh) mà I_rd_data_end khác I_rd_data_valid: mô hình DDR3 trả đúng MỘT nhịp valid = end cho mỗi lệnh đọc; bắt đầu ra rd_data_end bị bỏ hở / nối nhầm ở top
    integer n_rd_end_bad = 0;
    always @(posedge I_dma_clk) if (I_init_calib_complete === 1'b1 && (I_rd_data_end !== I_rd_data_valid)) n_rd_end_bad = n_rd_end_bad + 1;

    reg inj_mask = 1'b0;                      // móc: 1 = lái wr_data_mask = 1 (khác 0) để thử đường cờ giao thức của bộ giám sát
    assign O_wr_data_mask = inj_mask ? 32'h0000_0001 : 32'd0;

    // ------------------------------------------------------------------ FIFO và trạng thái (mỗi biến chỉ MỘT tiến trình ghi)
    reg [255:0] wf_data [0:WF_BEATS-1];
    reg [28:0]  wf_addr [0:WF_BEATS-1];
    reg [255:0] rf_data [0:RF_BEATS-1];
    integer w_wp = 0, w_seq = 0, fe_seq = 0;        // miền vin
    integer w_rp = 0, issue_seq = 0;                // miền dma
    integer r_wp = 0;                               // miền dma
    integer r_rp = 0;                               // miền vout
    integer wslot = 0, rslot = 0, latest = -1, latest_seq = 0, rd_wait_seq = 0;   // miền dma (bộ quản lý khe)
    reg     fe_tog = 1'b0;                          // vin: hết một khung ghi có điểm ảnh
    reg     fe_seen = 1'b0;                         // dma
    reg     wflush_tog = 1'b0;                      // vin: cần xả nốt beat của khung vừa ghi
    reg     wflush_seen = 1'b0;                     // dma
    reg     rs_tog = 1'b0;                          // vout: bắt đầu một khung hiển thị
    reg     rs_seen = 1'b0;                         // dma
    reg     full_r = 1'b0, empty_r = 1'b1;

    assign O_vin0_fifo_full   = full_r | inj_full;
    assign O_vout0_fifo_empty = empty_r | inj_empty;

    // ------------------------------------------------------------------ miền vin
    wire        vin_vs = ~I_vin0_vs_n;
    reg         vin_vs_q = 1'b0;
    reg [255:0] acc = 256'd0;
    integer     acc_n = 0, frame_pix = 0, frame_beat = 0, kk = 0;

    task push_beat;
        begin
            if ((w_wp - w_rp) >= WF_BEATS) begin
                n_drop_full = n_drop_full + 1;
            end else if (frame_beat >= IMG_BEATS) begin
                n_drop_img = n_drop_img + 1;
            end else begin
                wf_data[w_wp % WF_BEATS] = acc;
                wf_addr[w_wp % WF_BEATS] = wslot * SLOT_STRIDE + 8 * frame_beat;
                w_wp  = w_wp + 1;
                w_seq = w_seq + 1;
            end
            frame_beat = frame_beat + 1;
        end
    endtask

    always @(posedge I_vin0_clk or negedge I_rst_n) begin
        if (!I_rst_n) begin
            vin_vs_q <= vin_vs;
            w_wp = 0; w_seq = 0; fe_seq = 0;
            acc_n = 0; frame_pix = 0; frame_beat = 0; acc = 256'd0;
            fe_tog <= 1'b0; wflush_tog <= 1'b0;
            full_r <= 1'b0;
        end else begin
            vin_vs_q <= vin_vs;
            if (vin_vs && !vin_vs_q) begin
                if (frame_pix > 0) begin
                    if (acc_n != 0) begin
                        for (kk = acc_n; kk < 16; kk = kk + 1) acc[16*kk +: 16] = 16'h0000;
                        push_beat;
                        acc_n = 0;
                    end
                    fe_seq = w_seq;
                    fe_tog     <= ~fe_tog;
                    wflush_tog <= ~wflush_tog;
                    vin_frames = vin_frames + 1;
                end
                frame_pix = 0; frame_beat = 0; acc_n = 0;
            end
            if (I_vin0_de) begin
                acc[16*acc_n +: 16] = I_vin0_data;
                acc_n = acc_n + 1;
                frame_pix = frame_pix + 1;
                if (acc_n == 16) begin
                    push_beat;
                    acc_n = 0;
                end
            end
            full_r <= ((w_wp - w_rp) >= WF_BEATS);
        end
    end

    // ------------------------------------------------------------------ miền dma
    localparam integer K_NONE = 0, K_WR = 1, K_RD = 2;
    localparam integer OQ = 256;
    integer oq_epoch [0:OQ-1];
    integer oq_wp = 0, oq_rp = 0, rd_epoch = 0, rd_beats_left = 0, rd_addr = 0;
    integer kind = 0, burst_left = 0, wcount = 0, rd_n = 0, space = 0, ns = 0;
    reg     cmd_pend = 1'b0, dat_pend = 1'b0, wb_busy = 1'b0, turn_rd = 1'b0, rd_active = 1'b0;
    reg     cmd_acc, dat_acc, want_wr, want_rd, flush_pend;
    reg [2:0]   o_cmd;
    reg [28:0]  o_addr;
    reg [255:0] o_data;
    integer ep;

    always @(posedge I_dma_clk or negedge I_rst_n) begin
        if (!I_rst_n) begin
            kind = 0; burst_left = 0; cmd_pend = 1'b0; dat_pend = 1'b0; wb_busy = 1'b0; turn_rd = 1'b0; rd_active = 1'b0;
            w_rp = 0; issue_seq = 0; r_wp = 0; oq_wp = 0; oq_rp = 0; rd_epoch = 0; rd_beats_left = 0; rd_addr = 0;
            wslot = 0; rslot = 0; latest = -1; latest_seq = 0; rd_wait_seq = 0;
            fe_seen <= 1'b0; wflush_seen <= 1'b0; rs_seen <= 1'b0;
            O_cmd <= 3'd0; O_cmd_en <= 1'b0; O_addr <= 29'd0;
            O_wr_data_en <= 1'b0; O_wr_data_end <= rst_out_hostile; O_wr_data <= 256'd0;
        end else begin
            // 1) dữ liệu đọc trả về (theo đúng thứ tự lệnh; nhãn epoch loại dữ liệu của khung hiển thị cũ)
            if (I_rd_data_valid) begin
                if (oq_wp != oq_rp) begin
                    ep = oq_epoch[oq_rp % OQ];
                    oq_rp = oq_rp + 1;
                    if (ep == rd_epoch) begin
                        if ((r_wp - r_rp) < RF_BEATS) begin
                            rf_data[r_wp % RF_BEATS] = I_rd_data;
                            r_wp = r_wp + 1;
                            n_rd_beats = n_rd_beats + 1;
                        end else n_rf_over = n_rf_over + 1;
                    end else n_rd_stale = n_rd_stale + 1;
                end else n_rd_unexp = n_rd_unexp + 1;
            end
            // 2) bộ quản lý khe: hai loại sự kiện, xử lý tuần tự theo thứ tự cố định
            if (fe_tog != fe_seen) begin
                fe_seen <= fe_tog;
                latest = wslot; latest_seq = fe_seq;
                ns = 0;
                while (ns == rslot || ns == latest) ns = ns + 1;
                wslot = ns;
                if (trace) $display("VFB %0t frame written: latest=%0d seq=%0d -> wslot=%0d (rslot=%0d)", $time, latest, latest_seq, wslot, rslot);
            end
            if (rs_tog != rs_seen) begin
                rs_seen <= rs_tog;
                if (latest >= 0) begin rslot = latest; rd_wait_seq = latest_seq; end
                else rd_wait_seq = 0;
                rd_epoch = rd_epoch + 1;
                rd_beats_left = IMG_BEATS;
                rd_addr = rslot * SLOT_STRIDE;
                r_wp = r_rp;
                rd_active = 1'b1;
                if (trace) $display("VFB %0t display frame: rslot=%0d wait_seq=%0d (latest=%0d, wslot=%0d, issue=%0d)", $time, rslot, rd_wait_seq, latest, wslot, issue_seq);
            end
            // 3) lệnh / dữ liệu được nhận ở cạnh này (giá trị trình ra trước cạnh)
            cmd_acc = cmd_pend && I_cmd_ready;
            dat_acc = dat_pend && I_wr_data_rdy;
            if (cmd_acc) begin
                cmd_pend = 1'b0;
                if (kind == K_RD) begin
                    oq_epoch[oq_wp % OQ] = rd_epoch;
                    oq_wp = oq_wp + 1;
                    rd_addr = rd_addr + 8;
                    rd_beats_left = rd_beats_left - 1;
                    n_rd_cmds = n_rd_cmds + 1;
                end
            end
            if (dat_acc) dat_pend = 1'b0;
            if (kind == K_WR && wb_busy && !cmd_pend && !dat_pend) begin
                wb_busy = 1'b0;
                w_rp = w_rp + 1;
                issue_seq = issue_seq + 1;
                n_wr_beats = n_wr_beats + 1;
            end
            // 4) chọn burst kế tiếp
            flush_pend = (wflush_tog != wflush_seen);
            if (kind == K_NONE && I_init_calib_complete) begin
                wcount  = w_wp - w_rp;
                want_wr = (wcount >= BURST) || (wcount > 0 && flush_pend);
                rd_n    = (rd_beats_left < BURST) ? rd_beats_left : BURST;
                space   = RF_BEATS - (r_wp - r_rp) - (oq_wp - oq_rp);
                want_rd = rd_active && (rd_n > 0) && (space >= rd_n) && (issue_seq >= rd_wait_seq);
                if (want_rd && (!want_wr || turn_rd)) begin
                    kind = K_RD; burst_left = rd_n; turn_rd = 1'b0;
                end else if (want_wr) begin
                    kind = K_WR; burst_left = (wcount < BURST) ? wcount : BURST; turn_rd = 1'b1;
                end else if (flush_pend && wcount == 0 && !wb_busy) begin
                    wflush_seen <= wflush_tog;
                end
            end
            // 5) trình beat / lệnh kế tiếp (ngay ở cạnh vừa nhận xong beat trước: liền nhau)
            if (kind == K_WR) begin
                if (!wb_busy && burst_left > 0 && (w_wp - w_rp) > 0) begin
                    wb_busy = 1'b1; cmd_pend = 1'b1; dat_pend = 1'b1; burst_left = burst_left - 1;
                    o_cmd = 3'b000; o_addr = wf_addr[w_rp % WF_BEATS]; o_data = wf_data[w_rp % WF_BEATS];
                    O_wr_data <= o_data;
                end else if (!wb_busy && burst_left == 0) begin
                    kind = K_NONE;
                end
            end else if (kind == K_RD) begin
                if (!cmd_pend && burst_left > 0) begin
                    cmd_pend = 1'b1; burst_left = burst_left - 1;
                    o_cmd = 3'b001; o_addr = rd_addr[28:0];
                end else if (!cmd_pend && burst_left == 0) begin
                    kind = K_NONE;
                end
            end
            O_cmd_en      <= cmd_pend;
            O_wr_data_en  <= dat_pend;
            O_wr_data_end <= dat_pend;
            if (cmd_pend) begin O_cmd <= o_cmd; O_addr <= o_addr; end
        end
    end

    // ------------------------------------------------------------------ miền vout
    wire        vout_vs = ~I_vout0_vs_n;
    reg         vout_vs_q = 1'b0;
    reg         d1_de = 1'b0;
    reg  [15:0] d1_data = 16'd0, pre;
    reg         kill;
    integer     px_idx = 0, out_pix = 0;

    always @(posedge I_vout0_clk or negedge I_rst_n) begin
        if (!I_rst_n) begin
            vout_vs_q <= vout_vs;
            r_rp = 0; px_idx = 0; out_pix = 0;
            rs_tog <= 1'b0;
            d1_de <= 1'b0; d1_data <= 16'd0; O_vout0_den <= 1'b0; O_vout0_data <= 16'd0;
            empty_r <= 1'b1;
        end else begin
            vout_vs_q <= vout_vs;
            if (vout_vs && !vout_vs_q) begin
                px_idx = 0; out_pix = 0;
                rs_tog <= ~rs_tog;
                vout_frames = vout_frames + 1;
            end
            pre  = 16'd0;
            kill = 1'b0;
            if (I_vout0_de) begin
                if ((r_wp - r_rp) > 0) begin
                    pre = rf_data[r_rp % RF_BEATS][16*px_idx +: 16];
                    px_idx = px_idx + 1;
                    if (px_idx == 16) begin px_idx = 0; r_rp = r_rp + 1; end
                end else begin
                    n_underrun = n_underrun + 1;
                end
                if (fault_en && out_pix == fault_pix) begin
                    if (fault_drop) kill = 1'b1;
                    else            pre  = pre ^ fault_xor;
                end
                out_pix = out_pix + 1;
            end
            d1_de        <= I_vout0_de & ~kill;
            d1_data      <= pre;
            O_vout0_den  <= d1_de;
            O_vout0_data <= d1_de ? d1_data : 16'd0;
            empty_r      <= ((r_wp - r_rp) == 0);
        end
    end

    wire unused_ok = &{1'b0, I_wr_halt, I_rd_halt, I_rd_data_end};
endmodule
