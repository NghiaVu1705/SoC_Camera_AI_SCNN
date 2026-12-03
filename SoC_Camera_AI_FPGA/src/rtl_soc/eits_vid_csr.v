/* verilator lint_off DECLFILENAME */
// eits_vid_csr.v - khối điều khiển và trạng thái VID của ảnh V2 (slot 0xE803_0000 của EXTS; BRIEF mục 4, ARCH_fast 7.1).
//
// Tệp này chứa sáu module (không module nào khác của dự án dùng các tên này):
//   eits_vid_tog_x   đổi một biến cải (toggle) thành xung một nhịp ở miền đích
//   eits_vid_vctl    miền video_clk : chọn nguồn mỗi khung, hai bộ CRC (vào/ra VFB), bộ so sánh vòng (loop), cờ dính, ước lượng "DVI released"
//   eits_vid_dctl    miền dma_clk   : bộ giám sát native UI (eits_vid_ddr_mon), cờ dính ddr_rst, gói số liệu PERF
//   eits_vid_cctl    miền clk (oscillator 50 MHz): đo T_LOCK / T_CALIB, gói trạng thái bộ tuần tự DDR3
//   eits_vid_pctl    miền cmos_pclk : đổi hai xung sự kiện của cầu camera thành biến cải
//   eits_vid_csr     bộ thanh ghi ở miền AHB (exts_hclk) + mọi chỗ bắt chéo miền + nối bốn đơn vị trên
// Top eits_soc_top_v2 chỉ tạo MỘT instance eits_vid_csr (tên phẳng u_vid_csr) và đưa các tín hiệu thô vào cổng của nó.
//
// Nguyên tắc (BRIEF mục 3.12.c): MỌI lần đọc thanh ghi VID kết thúc mà không phụ thuộc video_clk / dma_clk / ddr_hclk / cmos_pclk còn
// sống. Dữ liệu đọc chỉ lấy từ flip-flop miền AHB (bản chụp eits_vid_snap, đầu ra eits_vid_sync1, thanh ghi AHB). Ghi CTRL chỉ cập nhật
// thanh ghi AHB và đảo một bit; việc chuyển sang miền khác không bao giờ chặn truy cập AHB. Hệ quả: miền chết (mất xung clock) giữ giá trị
// cuối cùng đã giao, và một lệnh CLR đang chờ sẽ tới nơi khi clock chạy lại.
//
// Bằng chứng: hành vi dưới đây được kiểm bằng mô phỏng RTL (sim/tb_vid_csr.v, chạy bằng sim/run_vid_unit.sh vid_csr; chỉ thư mục đầu ra nằm ngoài repo) với mô hình thay thế của IP hãng.
// Khối đã được tổng hợp, đặt chỗ và đi dây (P&R, STA) trong các ảnh V2 đã lưu (0 vi phạm setup/hold, STATUS_20261107.md mục 5); chưa có board.

// ===================================================================================================================
// eits_vid_tog_x: biến cải (flip-flop nguồn đổi trạng thái ở MỖI sự kiện) -> xung một nhịp dst_clk.
// Chỉ dùng khi hai sự kiện cách nhau tối thiểu khoảng 3 chu kỳ dst_clk (hai lần đảo liên tiếp nhanh hơn có thể triệt tiêu nhau).
// Flip-flop của eits_vid_sync1 khởi động ở 0, nên tog = 0 lúc cấp nguồn không sinh xung giả.
// ===================================================================================================================
module eits_vid_tog_x (
    input  wire dst_clk,
    input  wire tog,
    output wire pulse
);
    wire s;
    eits_vid_sync1 u_s (.clk(dst_clk), .d(tog), .q(s));
    /* verilator lint_off PROCASSINIT */
    reg s_q = 1'b0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge dst_clk) s_q <= s;
    assign pulse = s ^ s_q;
endmodule

// ===================================================================================================================
// eits_vid_vctl: điều khiển ở miền video_clk (74,1667 MHz).
//
// Cổng (video = video_clk; hclk = exts_hclk 50 MHz, miền AHB; clk50 = oscillator 50 MHz)
//   hclk, video_clk  các clock; hclk là đích của các bản chụp trạng thái
//   rst_n          (video) reset đồng bộ, tích cực thấp (video_timing_resetn: hạ bất đồng bộ ở top, nhả đồng bộ sau 3 cạnh)
//   vs, de         (video) đồng bộ dọc cực DƯƠNG và active-video của vga_timing; cạnh lên của vs là nhịp chọn nguồn mỗi khung
//   src_mode_h     (hclk)  CTRL.SRC_MODE: 0 AUTO, 1 BARS, 2 PRBS, 3 CAMERA (qua eits_vid_snap sang video_clk)
//   loop_en_h      (hclk)  CTRL.LOOP_EN (2-FF sang video_clk)
//   clr_tog_h      (hclk)  biến cải, đổi ở mỗi lần ghi CTRL.CLR (sang video_clk thành xung clr_v)
//   shell_run_c    (clk50) shell DDR3 đang RUN (2-FF sang video_clk)
//   cam_ok_h       (hclk)  camera đã cấu hình và PCLK sống (2-FF sang video_clk)
//   vin_*          (video) đầu vào VFB SAU bộ chọn nguồn: vs, de, dữ liệu RGB565, cờ vin_fifo_full
//   vout_*         (video) đầu ra VFB: vs (đã trễ đúng bằng den), den, dữ liệu, cờ vout_fifo_empty
//   dvi_rst_n      (async) yêu cầu chạy bất đồng bộ của eits_dvi_tx_wrapper (= por_ok & tmds_lock_q)
//   dvi_de         (video) I_rgb_de của eits_dvi_tx_wrapper (de đã trễ hai nhịp)
//   sel_bars       (video) flip-flop: HDMI hiện thanh màu (nguồn đang dùng = 0), áp dụng ở cạnh vs
//   sel_cam        (video) flip-flop chính sách: đầu vào VFB lấy từ cầu camera (nguồn đang dùng = 2); ngược lại (BARS, PRBS) đầu vào VFB là PRBS.
//                  Top áp nó vào bộ chọn của VFB chỉ khi cả hai vs ứng viên đang thấp (sel_cam_m ở eits_soc_top_v2, REV-CDC #3), trễ tối đa 5 dòng
//   dvi_rel_v      (video) bản sao điều kiện nhả reset phía pixel của eits_dvi_tx_wrapper (xem dưới)
//   in_h / out_h   (hclk)  [15:0] số khung, [47:16] CRC-32 khung gần nhất, [71:48] số từ 16 bit của khung đó (một bản chụp nhất quán)
//   loop_h         (hclk)  [15:0] số lần KHỚP, [31:16] số lần LỆCH (bão hoà ở 0xFFFF)
//   flags_h        (hclk)  [0] cờ dính vin_fifo_full, [1] cờ dính vout_fifo_empty, [2] cờ dính loop mismatch, [3] dvi_rel, [5:4] nguồn đang dùng
// Tham số IGN_FRAMES (mặc định 4, nhỏ hơn 8): số khung đầu ra bị bỏ qua sau khi vòng được "armed".
//
// Nguồn đang dùng (act_src): lấy mẫu MỘT LẦN MỖI KHUNG ở cạnh lên vs nên không xé hình. 0 BARS, 1 PRBS, 2 CAMERA.
//   AUTO: shell không RUN -> BARS; RUN và camera sống -> CAMERA; còn lại -> PRBS. Sau reset nguồn là BARS cho đến cạnh vs đầu tiên.
//   Đầu vào VFB: act_src == CAMERA -> cầu camera, ngược lại -> PRBS (kể cả khi đang hiện BARS: VFB luôn được nuôi khi không dùng camera).
//   Khi đổi nguồn, vài khung của nguồn cũ còn nằm trong bộ đệm ba khung của VFB; khung đầu của camera có thể ngắn (chỉ ảnh hưởng thẩm mỹ).
//
// Cờ dính của VFB (xoá bằng CLR): chỉ thu khi shell đã RUN và đã qua một khung đầy đủ (run_frames == 2):
//   vin_fifo_full   khi vin_de = 1 : tràn FIFO vào trong lúc đang ghi (mất dữ liệu)
//   vout_fifo_empty khi de = 1     : FIFO ra rỗng trong lúc có yêu cầu đọc (underrun)
//   [UNKNOWN] ý nghĩa chính xác của hai cờ của IP VFB (mã hoá); điều kiện chỉ ghi "trong lúc đang ghi / đọc" để tránh báo giả.
//
// Bộ so sánh vòng (loop): tại mỗi biên khung ĐẦU RA (xung upd của bộ CRC ra; xung do CLR sinh ra bị loại), nếu đã armed (shell RUN và
//   đầu vào VFB là PRBS) thì bỏ qua IGN_FRAMES khung đầu sau khi armed (mất armed -> đếm lại từ 0); sau đó, nếu loop_en, so CRC-32 và số từ
//   của khung vào gần nhất với khung ra vừa xong: bằng nhau -> khớp, khác -> lệch (và đặt cờ dính). Chỉ so khi cả hai bộ CRC đã chốt ít nhất
//   một khung (frame_cnt khác 0), để CLR rơi vào giữa hai biên khung vào/ra không sinh lệch giả. Mọi khung PRBS giống hệt nhau (eits_vid_pat
//   nạp lại seed mỗi khung) nên CRC vào = CRC ra ở trạng thái ổn định. Vòng cũng chạy được khi HDMI đang hiện BARS (VFB vẫn được nuôi PRBS).
//
// dvi_rel_v: eits_dvi_tx_wrapper (bản nosclk của luồng V2, rtl/vid/eits_dvi_tx_wrapper_nosclk.v) không xuất core_release. dvi_rel_v lặp lại
//   ĐÚNG điều kiện của nó: ống 3 cạnh video_clk sau khi dvi_rst_n nhả, rồi đặt ở nhịp đầu tiên có dvi_de = 0 (bản nosclk không còn điều kiện
//   phía serial_clk; bản PRED nguyên văn có thêm 3 cạnh serial_clk + 2 cạnh pixel mà dvi_rel_v không tái tạo, nó chỉ có thể muộn hơn vài nhịp
//   pixel). Là bản sao điều kiện (tb_vid_csr so với core_release thật của wrapper), không phải đo trực tiếp lõi DVI của hãng: STATUS[9] nói
//   "wrapper đã nhả reset", không nói "TMDS đang ra".
// ===================================================================================================================
module eits_vid_vctl #(
    parameter integer IGN_FRAMES = 4,
    parameter [0:0]   TRIM_DIAG  = 1'b0
) (
    input  wire        hclk,
    input  wire        video_clk,
    input  wire        rst_n,

    input  wire        vs,
    input  wire        de,

    input  wire [1:0]  src_mode_h,
    input  wire        loop_en_h,
    input  wire        clr_tog_h,
    input  wire        shell_run_c,
    input  wire        cam_ok_h,

    input  wire        vin_vs,
    input  wire        vin_de,
    input  wire [15:0] vin_data,
    input  wire        vin_fifo_full,
    input  wire        vout_vs,
    input  wire        vout_den,
    input  wire [15:0] vout_data,
    input  wire        vout_fifo_empty,

    input  wire        dvi_rst_n,
    input  wire        dvi_de,

    output wire        sel_bars,
    output wire        sel_cam,
    output wire        dvi_rel_v,

    output wire [71:0] in_h,
    output wire [71:0] out_h,
    output wire [31:0] loop_h,
    output wire [5:0]  flags_h
);
    localparam [1:0] SRC_BARS = 2'd0, SRC_PRBS = 2'd1, SRC_CAM = 2'd2;

    // ---------------------------------------------------------------- điều khiển từ miền AHB
    wire [1:0] src_mode_v;
    wire       clr_v, run_v, cam_ok_v;
    /* verilator lint_off UNUSEDSIGNAL */
    wire       mode_valid_nc;
    /* verilator lint_on UNUSEDSIGNAL */
    eits_vid_snap #(.WIDTH(2)) u_x_mode (
        .src_clk(hclk), .src_data(src_mode_h), .dst_clk(video_clk), .dst_data(src_mode_v), .dst_valid(mode_valid_nc));
    eits_vid_tog_x u_x_clr  (.dst_clk(video_clk), .tog(clr_tog_h), .pulse(clr_v));
    eits_vid_sync1 u_x_run  (.clk(video_clk), .d(shell_run_c), .q(run_v));
    eits_vid_sync1 u_x_cam  (.clk(video_clk), .d(cam_ok_h),    .q(cam_ok_v));

    // ---------------------------------------------------------------- nguồn đang dùng, lấy mẫu ở cạnh lên vs
    /* verilator lint_off PROCASSINIT */
    reg       vs_q    = 1'b0;
    reg [1:0] act_src = SRC_BARS;
    reg       bars_q  = 1'b1;
    reg       cam_q   = 1'b0;
    /* verilator lint_on PROCASSINIT */
    wire       vs_rise  = vs & ~vs_q;
    wire [1:0] auto_src = run_v ? (cam_ok_v ? SRC_CAM : SRC_PRBS) : SRC_BARS;
    wire [1:0] want     = (src_mode_v == 2'd0) ? auto_src :
                          (src_mode_v == 2'd1) ? SRC_BARS :
                          (src_mode_v == 2'd2) ? SRC_PRBS : SRC_CAM;

    always @(posedge video_clk) begin
        vs_q <= vs;
        if (!rst_n) begin
            act_src <= SRC_BARS;
            bars_q  <= 1'b1;
            cam_q   <= 1'b0;
        end else if (vs_rise) begin
            act_src <= want;
            bars_q  <= (want == SRC_BARS);
            cam_q   <= (want == SRC_CAM);
        end
    end
    assign sel_bars = bars_q;
    assign sel_cam  = cam_q;

    // ---------------------------------------------------------------- số khung kể từ lúc RUN (cho phép thu cờ dính của VFB)
    /* verilator lint_off PROCASSINIT */
    reg [1:0] run_frames = 2'd0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge video_clk) begin
        if (!rst_n || !run_v)                       run_frames <= 2'd0;
        else if (vs_rise && (run_frames != 2'd2))   run_frames <= run_frames + 2'd1;
    end
    wire coll_en = (run_frames == 2'd2);

    // ---------------------------------------------------------------- cờ dính của VFB
    /* verilator lint_off PROCASSINIT */
    reg st_full  = 1'b0;
    reg st_empty = 1'b0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge video_clk) begin
        if (clr_v) begin
            st_full  <= 1'b0;
            st_empty <= 1'b0;
        end else begin
            if (coll_en && vin_de && vin_fifo_full)  st_full  <= 1'b1;
            if (coll_en && de && vout_fifo_empty)    st_empty <= 1'b1;
        end
    end

    // ---------------------------------------------------------------- ước lượng "DVI released"
    /* verilator lint_off PROCASSINIT */
    reg [2:0] rel_pipe = 3'b000;
    reg       rel_q    = 1'b0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge video_clk or negedge dvi_rst_n) begin
        if (!dvi_rst_n) begin
            rel_pipe <= 3'b000;
            rel_q    <= 1'b0;
        end else begin
            rel_pipe <= {rel_pipe[1:0], 1'b1};
            if (rel_pipe[2] && !dvi_de) rel_q <= 1'b1;
        end
    end
    assign dvi_rel_v = rel_q;

    // ---------------------------------------------------------------- bộ đếm khung & CRC (rút gọn cho P10 khi TRIM_DIAG=1)
    /* verilator lint_off PROCASSINIT */
    reg [15:0] m_cnt = 16'd0;
    reg [15:0] x_cnt = 16'd0;
    /* verilator lint_on PROCASSINIT */
    wire st_mis_w;
    generate
        if (TRIM_DIAG) begin : g_vctl_trim
            /* verilator lint_off PROCASSINIT */
            reg        vin_vs_i  = 1'b0;
            reg        vin_vs_q  = 1'b0;
            reg        vout_vs_i = 1'b0;
            reg        vout_vs_q = 1'b0;
            reg [15:0] frm_in_q  = 16'd0;
            reg [15:0] frm_out_q = 16'd0;
            /* verilator lint_on PROCASSINIT */
            always @(posedge video_clk) begin
                vin_vs_i  <= vin_vs;
                vout_vs_i <= vout_vs;
                if (!rst_n) begin
                    vin_vs_q  <= 1'b0;
                    vout_vs_q <= 1'b0;
                    frm_in_q  <= 16'd0;
                    frm_out_q <= 16'd0;
                end else begin
                    vin_vs_q  <= vin_vs_i;
                    vout_vs_q <= vout_vs_i;
                    if (clr_v)                       frm_in_q  <= 16'd0;
                    else if (vin_vs_i & ~vin_vs_q)   frm_in_q  <= frm_in_q + 16'd1;
                    if (clr_v)                       frm_out_q <= 16'd0;
                    else if (vout_vs_i & ~vout_vs_q) frm_out_q <= frm_out_q + 16'd1;
                end
            end
            wire [31:0] frm_both_h;
            /* verilator lint_off UNUSEDSIGNAL */
            wire vfrm_nc;
            wire unused_vctl_trim = &{1'b0, loop_en_h, vin_data, vout_den, vout_data, m_cnt, x_cnt};
            /* verilator lint_on UNUSEDSIGNAL */
            eits_vid_snap #(.WIDTH(32)) u_snap_frm (
                .src_clk(video_clk), .src_data({frm_out_q, frm_in_q}), .dst_clk(hclk), .dst_data(frm_both_h), .dst_valid(vfrm_nc));
            assign in_h     = {56'd0, frm_both_h[15:0]};
            assign out_h    = {56'd0, frm_both_h[31:16]};
            assign loop_h   = 32'd0;
            assign st_mis_w = 1'b0;
        end else begin : g_vctl_full
            localparam [2:0] IGN_N = IGN_FRAMES[2:0];
            wire loop_en_v;
            eits_vid_sync1 u_x_loop (.clk(video_clk), .d(loop_en_h), .q(loop_en_v));

            // ---------------------------------------------------------------- hai bộ CRC (đầu vào / đầu ra VFB)
            wire [31:0] crc_in, crc_out;
            wire [15:0] frm_in, frm_out;
            wire [23:0] wrd_in, wrd_out;
            /* verilator lint_off UNUSEDSIGNAL */
            wire        upd_in_nc;
            /* verilator lint_on UNUSEDSIGNAL */
            wire        upd_out;
            eits_vid_crc #(.FRAME_W(16), .WORDS_W(24)) u_crc_in (
                .clk(video_clk), .rst_n(rst_n), .clr(clr_v), .vs(vin_vs), .de(vin_de), .data(vin_data),
                .crc_last(crc_in), .frame_cnt(frm_in), .words_last(wrd_in), .upd(upd_in_nc));
            eits_vid_crc #(.FRAME_W(16), .WORDS_W(24)) u_crc_out (
                .clk(video_clk), .rst_n(rst_n), .clr(clr_v), .vs(vout_vs), .de(vout_den), .data(vout_data),
                .crc_last(crc_out), .frame_cnt(frm_out), .words_last(wrd_out), .upd(upd_out));

            // ---------------------------------------------------------------- bộ so sánh vòng
            /* verilator lint_off PROCASSINIT */
            reg        clr_q  = 1'b0;
            reg [2:0]  ign    = 3'd0;
            reg        st_mis = 1'b0;
            /* verilator lint_on PROCASSINIT */
            wire arm_pre  = run_v & ~cam_q;                       // shell RUN và đầu vào VFB là PRBS
            wire out_bnd  = upd_out & ~clr_q;                     // biên khung đầu ra (xung upd do CLR sinh ra bị loại)
            wire cmp_ok   = (frm_in != 16'd0) && (frm_out != 16'd0);
            wire match    = (crc_in == crc_out) && (wrd_in == wrd_out);
            wire ign_done = (ign == IGN_N);

            always @(posedge video_clk) begin
                clr_q <= clr_v;
                if (!rst_n || !arm_pre)                ign <= 3'd0;
                else if (out_bnd && !ign_done)         ign <= ign + 3'd1;

                if (!rst_n || clr_v) begin
                    m_cnt  <= 16'd0;
                    x_cnt  <= 16'd0;
                    st_mis <= 1'b0;
                end else if (out_bnd && arm_pre && ign_done && loop_en_v && cmp_ok) begin
                    if (match) begin
                        if (m_cnt != 16'hFFFF) m_cnt <= m_cnt + 16'd1;
                    end else begin
                        st_mis <= 1'b1;
                        if (x_cnt != 16'hFFFF) x_cnt <= x_cnt + 16'd1;
                    end
                end
            end
            assign st_mis_w = st_mis;

            /* verilator lint_off UNUSEDSIGNAL */
            wire v1_nc, v2_nc, v3_nc;
            /* verilator lint_on UNUSEDSIGNAL */
            eits_vid_snap #(.WIDTH(72)) u_snap_in (
                .src_clk(video_clk), .src_data({wrd_in, crc_in, frm_in}), .dst_clk(hclk), .dst_data(in_h), .dst_valid(v1_nc));
            eits_vid_snap #(.WIDTH(72)) u_snap_out (
                .src_clk(video_clk), .src_data({wrd_out, crc_out, frm_out}), .dst_clk(hclk), .dst_data(out_h), .dst_valid(v2_nc));
            eits_vid_snap #(.WIDTH(32)) u_snap_loop (
                .src_clk(video_clk), .src_data({x_cnt, m_cnt}), .dst_clk(hclk), .dst_data(loop_h), .dst_valid(v3_nc));
        end
    endgenerate

    /* verilator lint_off UNUSEDSIGNAL */
    wire v4_nc;
    /* verilator lint_on UNUSEDSIGNAL */
    eits_vid_snap #(.WIDTH(6)) u_snap_flags (
        .src_clk(video_clk), .src_data({act_src, rel_q, st_mis_w, st_empty, st_full}), .dst_clk(hclk), .dst_data(flags_h), .dst_valid(v4_nc));
endmodule

// ===================================================================================================================
// eits_vid_dctl: miền dma_clk (clk_out của DDR3 IP, 100 MHz): bộ giám sát native UI, cờ dính ddr_rst, bản chụp PERF.
//
// Cổng
//   hclk, dma_clk
//   ddr_resetn   (dma, hạ bất đồng bộ / nhả đồng bộ) reset của VFB (top nối vfb_rst_n = vfb_rst_q: mạng thô ddr_resetn & fresh_calib của vỏ DDR3 đã qua ba flip-flop dma_clk, hạ bất đồng bộ ngay, nhả đồng bộ sau 3 nhịp; ở biến thể SHELL VFB bị giữ reset suốt
//                hiệu chuẩn DDR3, tới 250 ms); bộ giám sát chỉ ghi nhận sau 16 nhịp dma_clk kể từ khi nó lên, vì đầu ra đã đăng ký của VFB còn giữ giá trị
//                trạng thái reset vài nhịp sau khi nhả (trạng thái reset của đầu ra VFB là [UNKNOWN]; REV-CDC #2)
//   core_rel_c   (clk50) generated_core_resetn: mức "đã nhả reset lõi DDR3" (2-FF sang dma_clk)
//   ddr_rst_d    (dma)  generated_ddr_rst của lõi DDR3
//   mon_en_h     (hclk) CTRL.MON_EN (2-FF sang dma_clk, giá trị khởi động 1)
//   clr_tog_h    (hclk) biến cải CLR (sang dma_clk thành xung clr_d): xoá cờ, obs, mọi thống kê của bộ giám sát và cờ ddr_rst
//   ui_*         (dma)  các tín hiệu điều khiển của native UI (nối cùng dây với VFB <-> DDR3, chỉ đọc; bus dữ liệu 256 bit không được giám sát)
//   skew_h  [127:0] {skew_other, skew_lag, skew_coinc, skew_lead}
//   lat_h   [95:0]  {lat_cnt, lat_sum, lat_max[15:0], lat_min[15:0]}
//   win_h   [79:0]  {win_cnt[15:0], win_wr, win_rd}
//   flags_h [9:0]   {st_ddr_rst, obs[2:0], flags[5:0]}      (các bản chụp sang hclk; mỗi nhóm là một bản chụp nhất quán)
//
// st_ddr_rst: cờ dính "generated_ddr_rst lên cao sau khi nhả reset lõi" (quan sát cho CAUSE_GENERATED_DDR_RST của bộ tuần tự SHELL, ARCH_fast 4.2(d));
//   tính ở đây cho CẢ HAI biến thể SHELL và MIN. Bắt cả xung ngắn ở miền dma_clk; nếu dma_clk dừng thì cờ giữ nguyên.
// ===================================================================================================================
module eits_vid_dctl #(
    parameter integer WIN_LOG2  = 26,
    parameter [0:0]   TRIM_DIAG = 1'b0
) (
    input  wire         hclk,
    input  wire         dma_clk,
    input  wire         ddr_resetn,
    input  wire         core_rel_c,
    input  wire         ddr_rst_d,
    input  wire         mon_en_h,
    input  wire         clr_tog_h,

    input  wire [2:0]   ui_cmd,
    input  wire         ui_cmd_en,
    input  wire [28:0]  ui_addr,
    input  wire         ui_cmd_ready,
    input  wire         ui_wr_en,
    input  wire         ui_wr_rdy,
    input  wire         ui_wr_end,
    input  wire [31:0]  ui_wr_mask,
    input  wire         ui_rd_valid,
    input  wire         ui_rd_end,

    output wire [127:0] skew_h,
    output wire [95:0]  lat_h,
    output wire [79:0]  win_h,
    output wire [9:0]   flags_h
);
    wire clr_d_raw, core_rel_d;
    eits_vid_tog_x                    u_x_clr (.dst_clk(dma_clk), .tog(clr_tog_h), .pulse(clr_d_raw));
    eits_vid_sync1                    u_x_rel (.clk(dma_clk), .d(core_rel_c), .q(core_rel_d));

    /* verilator lint_off PROCASSINIT */
    reg st_ddr_rst = 1'b0;
    /* verilator lint_on PROCASSINIT */

    wire        mon_go_w;
    wire        clr_d_stat_w;
    wire        clr_d_win_w;
    wire [5:0]  m_flags;
    wire [2:0]  m_obs;
    wire [31:0] m_sk_lead, m_sk_coinc, m_sk_lag, m_sk_other, m_lsum, m_lcnt, m_wrd, m_wwr;
    wire [15:0] m_lmin, m_lmax, m_wcnt;

    // Keep u_mon at u_dctl.u_mon for tb_soc_top_v2 defparam compatibility; when TRIM_DIAG=1
    // all inputs are tied 0 and all outputs are ignored so synthesis prunes u_mon to 0 cells.
    eits_vid_ddr_mon_core #(.WIN_LOG2(WIN_LOG2)) u_mon (
        .clk(dma_clk),
        .en(TRIM_DIAG ? 1'b0 : mon_go_w),
        .clr_stat(TRIM_DIAG ? 1'b0 : clr_d_stat_w),
        .clr_win(TRIM_DIAG ? 1'b0 : clr_d_win_w),
        .cmd(TRIM_DIAG ? 3'd0 : ui_cmd),
        .cmd_en(TRIM_DIAG ? 1'b0 : ui_cmd_en),
        .addr(TRIM_DIAG ? 29'd0 : ui_addr),
        .cmd_ready(TRIM_DIAG ? 1'b0 : ui_cmd_ready),
        .wr_data_en(TRIM_DIAG ? 1'b0 : ui_wr_en),
        .wr_data_rdy(TRIM_DIAG ? 1'b0 : ui_wr_rdy),
        .wr_data_end(TRIM_DIAG ? 1'b0 : ui_wr_end),
        .wr_data_mask(TRIM_DIAG ? 32'd0 : ui_wr_mask),
        .rd_data_valid(TRIM_DIAG ? 1'b0 : ui_rd_valid),
        .rd_data_end(TRIM_DIAG ? 1'b0 : ui_rd_end),
        .flags(m_flags), .obs(m_obs),
        .skew_lead(m_sk_lead), .skew_coinc(m_sk_coinc), .skew_lag(m_sk_lag), .skew_other(m_sk_other),
        .lat_min(m_lmin), .lat_max(m_lmax), .lat_sum(m_lsum), .lat_cnt(m_lcnt),
        .win_rd(m_wrd), .win_wr(m_wwr), .win_cnt(m_wcnt));

    generate
        if (TRIM_DIAG) begin : g_dctl_trim
            assign mon_go_w     = 1'b0;
            assign clr_d_stat_w = 1'b0;
            assign clr_d_win_w  = 1'b0;
            always @(posedge dma_clk) begin
                if (clr_d_raw)                     st_ddr_rst <= 1'b0;
                else if (core_rel_d && ddr_rst_d)  st_ddr_rst <= 1'b1;
            end
            wire st_ddr_rst_h;
            eits_vid_sync1 u_s_drst (.clk(hclk), .d(st_ddr_rst), .q(st_ddr_rst_h));
            assign skew_h  = 128'd0;
            assign lat_h   = 96'd0;
            assign win_h   = 80'd0;
            assign flags_h = {st_ddr_rst_h, 9'd0};
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused_dctl_trim = &{1'b0, ddr_resetn, mon_en_h, ui_cmd, ui_cmd_en, ui_addr,
                                      ui_cmd_ready, ui_wr_en, ui_wr_rdy, ui_wr_end, ui_wr_mask,
                                      ui_rd_valid, ui_rd_end, m_flags, m_obs, m_sk_lead, m_sk_coinc,
                                      m_sk_lag, m_sk_other, m_lsum, m_lcnt, m_wrd, m_wwr, m_lmin,
                                      m_lmax, m_wcnt};
            /* verilator lint_on UNUSEDSIGNAL */
        end else begin : g_dctl_full
            wire mon_en_d;
            eits_vid_sync1 #(.INIT_VAL(1'b1)) u_x_mon (.clk(dma_clk), .d(mon_en_h), .q(mon_en_d));
            /* verilator lint_off PROCASSINIT */
            (* syn_keep = 1, syn_preserve = 1 *) reg clr_d_stat = 1'b0;
            (* syn_keep = 1, syn_preserve = 1 *) reg clr_d_win  = 1'b0;
            /* verilator lint_on PROCASSINIT */
            always @(posedge dma_clk) begin
                clr_d_stat <= clr_d_raw;
                clr_d_win  <= clr_d_raw;
            end
            assign clr_d_stat_w = clr_d_stat;
            assign clr_d_win_w  = clr_d_win;

            // hold-off 16 nhịp sau khi VFB nhả reset (REV-CDC #2): bộ giám sát không được đọc đầu ra còn ở trạng thái reset của VFB
            /* verilator lint_off PROCASSINIT */
            reg [3:0] ho = 4'd0;
            /* verilator lint_on PROCASSINIT */
            always @(posedge dma_clk or negedge ddr_resetn) begin
                if (!ddr_resetn)         ho <= 4'd0;
                else if (ho != 4'd15)    ho <= ho + 4'd1;
            end
            assign mon_go_w = mon_en_d & (ho == 4'd15);

            always @(posedge dma_clk) begin
                if (clr_d_stat)                    st_ddr_rst <= 1'b0;
                else if (core_rel_d && ddr_rst_d)  st_ddr_rst <= 1'b1;
            end

            /* verilator lint_off UNUSEDSIGNAL */
            wire d1_nc, d2_nc, d3_nc, d4_nc;
            /* verilator lint_on UNUSEDSIGNAL */
            eits_vid_snap #(.WIDTH(128)) u_snap_skew (
                .src_clk(dma_clk), .src_data({m_sk_other, m_sk_lag, m_sk_coinc, m_sk_lead}), .dst_clk(hclk), .dst_data(skew_h), .dst_valid(d1_nc));
            eits_vid_snap #(.WIDTH(96)) u_snap_lat (
                .src_clk(dma_clk), .src_data({m_lcnt, m_lsum, m_lmax, m_lmin}), .dst_clk(hclk), .dst_data(lat_h), .dst_valid(d2_nc));
            eits_vid_snap #(.WIDTH(80)) u_snap_win (
                .src_clk(dma_clk), .src_data({m_wcnt, m_wwr, m_wrd}), .dst_clk(hclk), .dst_data(win_h), .dst_valid(d3_nc));
            eits_vid_snap #(.WIDTH(10)) u_snap_flags (
                .src_clk(dma_clk), .src_data({st_ddr_rst, m_obs, m_flags}), .dst_clk(hclk), .dst_data(flags_h), .dst_valid(d4_nc));
        end
    endgenerate
endmodule

// ===================================================================================================================
// eits_vid_cctl: miền clk (oscillator 50 MHz, liên tục): đo thời gian khởi động DDR3 và gói trạng thái bộ tuần tự.
//
//   hclk, clk50, por_ok      por_ok = mức "đã nhả reset" (debounce 2 ms) của eits_clk_rst; bộ đếm 32 bit đếm xung clk50 kể từ lúc por_ok lên (bão hoà)
//   qual_lock    (clk50)     qualified_pll_lock của shell: lần đầu lên -> t_lock <= bộ đếm (0 = chưa xảy ra)
//   fresh_calib_d (dma)      fresh_calib_valid_ddr: 2-FF sang clk50, lần đầu lên -> t_calib <= bộ đếm (0 = chưa xảy ra)
//   state / cause / detail   (clk50) shell_state, shell_diag_cause_ref, shell_diag_detail_ref
//   shell_h [79:0]  (hclk)   {t_calib[31:0], t_lock[31:0], cause[3:0], detail[7:0], state[3:0]}: một bản chụp nhất quán
// t_lock / t_calib chỉ đo lần đầu sau mỗi lần por_ok lên (CLR không xoá chúng). Sau một lần khởi động lại của shell chúng giữ giá trị lần đầu.
// ===================================================================================================================
module eits_vid_cctl (
    input  wire        hclk,
    input  wire        clk50,
    input  wire        por_ok,
    input  wire        qual_lock,
    input  wire        fresh_calib_d,
    input  wire [3:0]  state,
    input  wire [3:0]  cause,
    input  wire [7:0]  detail,
    output wire [79:0] shell_h
);
    wire fresh_c;
    eits_vid_sync1 u_x_fresh (.clk(clk50), .d(fresh_calib_d), .q(fresh_c));

    /* verilator lint_off PROCASSINIT */
    reg [31:0] tcnt      = 32'd0;
    reg [31:0] t_lock    = 32'd0;
    reg [31:0] t_calib   = 32'd0;
    reg        lock_got  = 1'b0;
    reg        calib_got = 1'b0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge clk50) begin
        if (!por_ok) begin
            tcnt      <= 32'd0;
            t_lock    <= 32'd0;
            t_calib   <= 32'd0;
            lock_got  <= 1'b0;
            calib_got <= 1'b0;
        end else begin
            if (tcnt != 32'hFFFF_FFFF) tcnt <= tcnt + 32'd1;
            if (!lock_got && qual_lock) begin
                lock_got <= 1'b1;
                t_lock   <= tcnt;
            end
            if (!calib_got && fresh_c) begin
                calib_got <= 1'b1;
                t_calib   <= tcnt;
            end
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    wire c1_nc;
    /* verilator lint_on UNUSEDSIGNAL */
    eits_vid_snap #(.WIDTH(80)) u_snap_shell (
        .src_clk(clk50), .src_data({t_calib, t_lock, cause, detail, state}), .dst_clk(hclk), .dst_data(shell_h), .dst_valid(c1_nc));
endmodule

// ===================================================================================================================
// eits_vid_pctl: miền cmos_pclk: đổi hai xung một chu kỳ của cầu camera (line_bad, overflow) thành biến cải, rồi sang hclk thành xung.
// Mỗi loại chỉ phát tối đa một xung mỗi dòng camera (>= 1280 nhịp PCLK), nên không mất sự kiện. Nếu PCLK dừng, biến cải đứng nguyên.
// ===================================================================================================================
module eits_vid_pctl (
    input  wire hclk,
    input  wire cmos_pclk,
    input  wire line_bad,
    input  wire overflow,
    output wire bad_ev_h,
    output wire ovf_ev_h
);
    /* verilator lint_off PROCASSINIT */
    reg tog_bad = 1'b0;
    reg tog_ovf = 1'b0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge cmos_pclk) begin
        if (line_bad) tog_bad <= ~tog_bad;
        if (overflow) tog_ovf <= ~tog_ovf;
    end
    eits_vid_tog_x u_x_bad (.dst_clk(hclk), .tog(tog_bad), .pulse(bad_ev_h));
    eits_vid_tog_x u_x_ovf (.dst_clk(hclk), .tog(tog_ovf), .pulse(ovf_ev_h));
endmodule

// ===================================================================================================================
// eits_vid_csr: khối VID đầy đủ. Thanh ghi miền AHB (offset từ 0xE803_0000, truy cập từ 32 bit), BRIEF mục 4:
//   000 ID RO 0x5649_4431 | 004 CAPS RO [0] engine [1] seq MIN [2] perf [3] cascade
//   008 CTRL RW [1:0] SRC_MODE [2] LOOP_EN [3] CLR (ghi 1 = xung, đọc 0) [4] MON_EN, reset 0x10
//   00C STATUS RO | 010 STICKY RO (xoá bằng CTRL.CLR) | 014 SHELL_DIAG RO | 018 T_LOCK | 01C T_CALIB
//   020 VIN_FRAMES | 024 VOUT_FRAMES | 028 CRC_IN | 02C CRC_OUT | 030 LOOP_CNT | 040..07C PERF (V2_ARCH.md, mục "VID PERF map")
// Offset khác trong slot đọc 0 không lỗi; ghi vào thanh ghi RO bị bỏ qua không lỗi (vid_err luôn 0, vid_ready luôn 1).
// vid_rdata là tổ hợp thuần của vid_addr và các thanh ghi miền AHB (eits_exts_ahb_slave lấy mẫu nó ở nhịp S_WAIT, như với SYS).
//
// STICKY (CTRL.CLR xoá tất cả; nguồn của từng bit):
//   [0] vin_fifo_full  [1] vout_fifo_empty  [6] loop mismatch   cờ dính nằm ở miền video_clk, xoá bằng xung CLR đã chuyển sang miền đó
//   [7] lỗi giao thức raw-UI = OR của 6 cờ của bộ giám sát       [8] ddr_rst lên sau khi nhả      cờ dính nằm ở miền dma_clk (CLR chuyển sang đó)
//   [2] line_bad  [3] overflow     sự kiện của cầu camera, bắt ở miền AHB từ biến cải của miền cmos_pclk
//   [4] shell cause != 0           sự kiện (cạnh lên của "cause != 0" trong bản chụp shell); SHELL_DIAG vẫn giữ nguyên nhân đầu tiên
//   [5] rời RUN sau khi đã RUN     sự kiện (cạnh xuống của "shell_state == 7" trong bản chụp)
//   [9] pll_stop thấp sau RUN      mức 2-FF của generated_pll_stop trong lúc shell RUN, cờ dính ở miền AHB (bỏ qua 3 nhịp ngay sau CLR để xả 2-FF)
//   Bộ phát hiện sự kiện ở miền AHB (bit 2..5 và 9) chỉ hoạt động sau 63 nhịp hclk kể từ khi nhả hresetn, để các bản chụp cũ còn lại sau reset
//   không sinh sự kiện giả. Hệ quả: một CLR ngay sau reset vẫn đúng nhưng sự kiện trong 63 nhịp đầu bị bỏ.
// ===================================================================================================================
module eits_vid_csr #(
    parameter [0:0]   CAP_ENGINE  = 1'b0,
    parameter [0:0]   CAP_SEQ_MIN = 1'b0,
    parameter [0:0]   CAP_PERF    = 1'b1,
    parameter [0:0]   CAP_CASCADE = 1'b0,
    parameter integer WIN_LOG2    = 26,
    parameter integer IGN_FRAMES  = 4,
    parameter [0:0]   TRIM_DIAG   = 1'b0
) (
    // ---------------------------------------------------------------- miền AHB (exts_hclk)
    input  wire        hclk,
    input  wire        hresetn,
    input  wire        vid_wr,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire        vid_rd,           // không dùng: không thanh ghi nào đọc có tác dụng phụ
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [15:0] vid_addr,
    input  wire [31:0] vid_wdata,
    output wire [31:0] vid_rdata,
    output wire        vid_ready,
    output wire        vid_err,
    input  wire        cam_cfg_done,     // mức từ eits_cam_sub (miền hclk)
    input  wire        cam_pclk_alive,
    output wire        shell_run_h,      // shell_state == 7 trong bản chụp (SYS.STATUS[2])
    output wire        err_any_h,        // OR của STICKY[7:0] (flip-flop hclk), cho LED lỗi

    // ---------------------------------------------------------------- miền clk (oscillator 50 MHz)
    input  wire        clk50,
    input  wire        por_ok,
    input  wire        raw_pll_lock,     // chân LOCK của PLL chính (bất đồng bộ)
    input  wire        qualified_pll_lock,
    input  wire [3:0]  shell_state,
    input  wire [3:0]  shell_diag_cause,
    input  wire [7:0]  shell_diag_detail,
    input  wire        shell_run,        // flip-flop clk50: shell_state == 7
    input  wire        tmds_lock_q,
    input  wire        generated_pll_stop, // mức bất đồng bộ từ lõi DDR3

    // ---------------------------------------------------------------- miền cmos_pclk
    input  wire        cmos_pclk,
    input  wire        bridge_line_bad,
    input  wire        bridge_overflow,

    // ---------------------------------------------------------------- miền dma_clk
    input  wire        dma_clk,
    input  wire        ddr_resetn,
    input  wire        fresh_calib,
    input  wire        generated_core_resetn,
    input  wire        generated_ddr_rst,
    input  wire [2:0]  ui_cmd,
    input  wire        ui_cmd_en,
    input  wire [28:0] ui_addr,
    input  wire        ui_cmd_ready,
    input  wire        ui_wr_en,
    input  wire        ui_wr_rdy,
    input  wire        ui_wr_end,
    input  wire [31:0] ui_wr_mask,
    input  wire        ui_rd_valid,
    input  wire        ui_rd_end,

    // ---------------------------------------------------------------- miền video_clk
    input  wire        video_clk,
    input  wire        video_rst_n,
    input  wire        vs,
    input  wire        de,
    input  wire        vin_vs,
    input  wire        vin_de,
    input  wire [15:0] vin_data,
    input  wire        vin_fifo_full,
    input  wire        vout_vs,
    input  wire        vout_den,
    input  wire [15:0] vout_data,
    input  wire        vout_fifo_empty,
    input  wire        dvi_rst_n,
    input  wire        dvi_de,
    output wire        sel_bars,
    output wire        sel_cam,
    output wire        dvi_rel_v
);
    localparam [4:0] WIN_LOG2_W    = WIN_LOG2[4:0];
    // P10 AI-engine SoC passes TRIM_DIAG=1 explicitly to trim native-UI perf monitor and
    // dual video CRC-32/loop snapshots (zero sim-vs-synth drift; V2B and tb_vid_csr stay full).
    localparam [0:0] TRIM_P10_DIAG = TRIM_DIAG;
    localparam [0:0] CAP_PERF_EFF  = TRIM_P10_DIAG ? 1'b0 : CAP_PERF;

    // ---------------------------------------------------------------- CTRL và biến cải CLR (miền AHB)
    /* verilator lint_off PROCASSINIT */
    reg [1:0] ctrl_src  = 2'd0;
    reg       ctrl_loop = 1'b0;
    reg       ctrl_mon  = 1'b1;
    reg       clr_tog   = 1'b0;      // không reset: hai bên cùng khởi động ở 0; reset mức không thể làm lệch biến cải
    /* verilator lint_on PROCASSINIT */
    wire wr_ctrl = vid_wr && (vid_addr == 16'h0008);
    wire wr_clr  = wr_ctrl && vid_wdata[3];

    // ---------------------------------------------------------------- các đơn vị theo miền
    wire [79:0]  shell_h;
    wire [71:0]  vin_h, vout_h;
    wire [31:0]  loop_h;
    wire [5:0]   vflags_h;
    wire [127:0] skew_h;
    wire [95:0]  lat_h;
    wire [79:0]  win_h;
    wire [9:0]   mflags_h;
    wire         bad_ev, ovf_ev;
    /* verilator lint_off PROCASSINIT */
    reg          cam_ok_q = 1'b0;
    /* verilator lint_on PROCASSINIT */

    eits_vid_cctl u_cctl (
        .hclk(hclk), .clk50(clk50), .por_ok(por_ok), .qual_lock(qualified_pll_lock), .fresh_calib_d(fresh_calib),
        .state(shell_state), .cause(shell_diag_cause), .detail(shell_diag_detail), .shell_h(shell_h));

    eits_vid_vctl #(.IGN_FRAMES(IGN_FRAMES), .TRIM_DIAG(TRIM_P10_DIAG)) u_vctl (
        .hclk(hclk), .video_clk(video_clk), .rst_n(video_rst_n), .vs(vs), .de(de),
        .src_mode_h(ctrl_src), .loop_en_h(ctrl_loop), .clr_tog_h(clr_tog),
        .shell_run_c(shell_run), .cam_ok_h(cam_ok_q),
        .vin_vs(vin_vs), .vin_de(vin_de), .vin_data(vin_data), .vin_fifo_full(vin_fifo_full),
        .vout_vs(vout_vs), .vout_den(vout_den), .vout_data(vout_data), .vout_fifo_empty(vout_fifo_empty),
        .dvi_rst_n(dvi_rst_n), .dvi_de(dvi_de),
        .sel_bars(sel_bars), .sel_cam(sel_cam), .dvi_rel_v(dvi_rel_v),
        .in_h(vin_h), .out_h(vout_h), .loop_h(loop_h), .flags_h(vflags_h));

    eits_vid_dctl #(.WIN_LOG2(WIN_LOG2), .TRIM_DIAG(TRIM_P10_DIAG)) u_dctl (
        .hclk(hclk), .dma_clk(dma_clk), .ddr_resetn(ddr_resetn), .core_rel_c(generated_core_resetn), .ddr_rst_d(generated_ddr_rst),
        .mon_en_h(ctrl_mon), .clr_tog_h(clr_tog),
        .ui_cmd(ui_cmd), .ui_cmd_en(ui_cmd_en), .ui_addr(ui_addr), .ui_cmd_ready(ui_cmd_ready),
        .ui_wr_en(ui_wr_en), .ui_wr_rdy(ui_wr_rdy), .ui_wr_end(ui_wr_end), .ui_wr_mask(ui_wr_mask),
        .ui_rd_valid(ui_rd_valid), .ui_rd_end(ui_rd_end),
        .skew_h(skew_h), .lat_h(lat_h), .win_h(win_h), .flags_h(mflags_h));

    eits_vid_pctl u_pctl (
        .hclk(hclk), .cmos_pclk(cmos_pclk), .line_bad(bridge_line_bad), .overflow(bridge_overflow),
        .bad_ev_h(bad_ev), .ovf_ev_h(ovf_ev));

    // ---------------------------------------------------------------- mức 1 bit sang miền AHB
    wire raw_h, qual_h, tmds_h, fresh_h, stop_h;
    eits_vid_sync1                    u_s_raw   (.clk(hclk), .d(raw_pll_lock),       .q(raw_h));
    eits_vid_sync1                    u_s_qual  (.clk(hclk), .d(qualified_pll_lock), .q(qual_h));
    eits_vid_sync1                    u_s_tmds  (.clk(hclk), .d(tmds_lock_q),        .q(tmds_h));
    eits_vid_sync1                    u_s_fresh (.clk(hclk), .d(fresh_calib),        .q(fresh_h));
    eits_vid_sync1 #(.INIT_VAL(1'b1)) u_s_stop  (.clk(hclk), .d(generated_pll_stop), .q(stop_h));

    // ---------------------------------------------------------------- các trường của các bản chụp
    wire [3:0]  sh_state  = shell_h[3:0];
    wire [7:0]  sh_detail = shell_h[11:4];
    wire [3:0]  sh_cause  = shell_h[15:12];
    wire [31:0] t_lock    = shell_h[47:16];
    wire [31:0] t_calib   = shell_h[79:48];
    wire [15:0] vin_frames  = vin_h[15:0];
    wire [31:0] crc_in      = vin_h[47:16];
    wire [23:0] vin_words   = vin_h[71:48];
    wire [15:0] vout_frames = vout_h[15:0];
    wire [31:0] crc_out     = vout_h[47:16];
    wire [23:0] vout_words  = vout_h[71:48];
    wire        run_h       = (sh_state == 4'h7);
    assign shell_run_h = run_h;

    wire [31:0] sk_lead   = skew_h[31:0];
    wire [31:0] sk_coinc  = skew_h[63:32];
    wire [31:0] sk_lag    = skew_h[95:64];
    wire [31:0] sk_other  = skew_h[127:96];
    wire [15:0] lat_min_s = lat_h[15:0];
    wire [15:0] lat_max_s = lat_h[31:16];
    wire [31:0] lat_sum_s = lat_h[63:32];
    wire [31:0] lat_cnt_s = lat_h[95:64];
    wire [15:0] lat_min_v = (lat_cnt_s == 32'd0) ? 16'hFFFF : lat_min_s;   // 0xFFFF = chưa có mẫu, kể cả lúc bản chụp đầu chưa tới
    wire [31:0] win_rd_s  = win_h[31:0];
    wire [31:0] win_wr_s  = win_h[63:32];
    wire [15:0] win_cnt_s = win_h[79:64];
    wire [5:0]  mon_flags = mflags_h[5:0];
    wire [2:0]  mon_obs   = mflags_h[8:6];
    wire        st_ddr_rst = mflags_h[9];

    wire [1:0] act_src_h = vflags_h[5:4];
    wire       dvi_rel_h = vflags_h[3];

    // ---------------------------------------------------------------- cờ dính ở miền AHB
    /* verilator lint_off PROCASSINIT */
    reg [5:0] arm_cnt = 6'd0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge hclk) begin
        if (!hresetn)                 arm_cnt <= 6'd0;
        else if (arm_cnt != 6'd63)    arm_cnt <= arm_cnt + 6'd1;
    end
    wire ev_arm = (arm_cnt == 6'd63);

    /* verilator lint_off PROCASSINIT */
    reg       st_bad     = 1'b0;
    reg       st_ovf     = 1'b0;
    reg       st_cause   = 1'b0;
    reg       st_left    = 1'b0;
    reg       st_stop    = 1'b0;
    reg       cause_nz_q = 1'b0;
    reg       run_q      = 1'b0;
    reg [1:0] blank      = 2'd0;
    /* verilator lint_on PROCASSINIT */
    wire cause_nz_h = (sh_cause != 4'd0);

    always @(posedge hclk) begin
        cause_nz_q <= cause_nz_h;
        run_q      <= run_h;
        if (blank != 2'd0) blank <= blank - 2'd1;
        if (ev_arm) begin
            if (bad_ev)                                st_bad   <= 1'b1;
            if (ovf_ev)                                st_ovf   <= 1'b1;
            if (cause_nz_h && !cause_nz_q)             st_cause <= 1'b1;
            if (run_q && !run_h)                       st_left  <= 1'b1;
            if (run_h && !stop_h && (blank == 2'd0))   st_stop  <= 1'b1;
        end
        if (!hresetn || wr_clr) begin       // xoá thắng sự kiện cùng nhịp
            st_bad   <= 1'b0;
            st_ovf   <= 1'b0;
            st_cause <= 1'b0;
            st_left  <= 1'b0;
            st_stop  <= 1'b0;
            blank    <= 2'd3;
        end
    end

    wire [9:0] sticky = {st_stop, st_ddr_rst, (|mon_flags), vflags_h[2], st_left, st_cause, st_ovf, st_bad, vflags_h[1], vflags_h[0]};

    // ---------------------------------------------------------------- ghi CTRL / biến cải CLR
    always @(posedge hclk) begin
        if (!hresetn) begin
            ctrl_src  <= 2'd0;
            ctrl_loop <= 1'b0;
            ctrl_mon  <= 1'b1;
        end else if (wr_ctrl) begin
            ctrl_src  <= vid_wdata[1:0];
            ctrl_loop <= vid_wdata[2];
            ctrl_mon  <= vid_wdata[4];
        end
        if (hresetn && wr_clr) clr_tog <= ~clr_tog;
    end

    // ---------------------------------------------------------------- mức đã đăng ký cho LED lỗi và cho miền video
    /* verilator lint_off PROCASSINIT */
    reg err_q = 1'b0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge hclk) begin
        err_q    <= |sticky[7:0];
        cam_ok_q <= cam_cfg_done & cam_pclk_alive;
    end
    assign err_any_h = err_q;

    // ---------------------------------------------------------------- đọc (AND-OR liên tục, không dùng always @*)
    wire [31:0] status_w = {18'd0, act_src_h, cam_pclk_alive, cam_cfg_done, dvi_rel_h, tmds_h, sh_state, run_h, fresh_h, qual_h, raw_h};
    wire [31:0] sticky_w = {22'd0, sticky};
    wire [31:0] diag_w   = {20'd0, sh_cause, sh_detail};
    wire [31:0] caps_w   = {28'd0, CAP_CASCADE, CAP_PERF_EFF, CAP_SEQ_MIN, CAP_ENGINE};
    wire [31:0] ctrl_w   = {27'd0, ctrl_mon, 1'b0, ctrl_loop, ctrl_src};

    wire in_blk = (vid_addr[15:7] == 9'd0);                // 0x000..0x07C
    wire [4:0] wa = vid_addr[6:2];                          // chỉ số từ
    wire s_id    = in_blk && (wa == 5'd0);
    wire s_caps  = in_blk && (wa == 5'd1);
    wire s_ctrl  = in_blk && (wa == 5'd2);
    wire s_stat  = in_blk && (wa == 5'd3);
    wire s_stk   = in_blk && (wa == 5'd4);
    wire s_diag  = in_blk && (wa == 5'd5);
    wire s_tlock = in_blk && (wa == 5'd6);
    wire s_tcal  = in_blk && (wa == 5'd7);
    wire s_vinf  = in_blk && (wa == 5'd8);
    wire s_voutf = in_blk && (wa == 5'd9);
    wire s_crci  = in_blk && (wa == 5'd10);
    wire s_crco  = in_blk && (wa == 5'd11);
    wire s_loop  = in_blk && (wa == 5'd12);
    wire s_p0    = in_blk && (wa == 5'd16);
    wire s_p1    = in_blk && (wa == 5'd17);
    wire s_p2    = in_blk && (wa == 5'd18);
    wire s_p3    = in_blk && (wa == 5'd19);
    wire s_p4    = in_blk && (wa == 5'd20);
    wire s_p5    = in_blk && (wa == 5'd21);
    wire s_p6    = in_blk && (wa == 5'd22);
    wire s_p7    = in_blk && (wa == 5'd23);
    wire s_p8    = in_blk && (wa == 5'd24);
    wire s_p9    = in_blk && (wa == 5'd25);
    wire s_p10   = in_blk && (wa == 5'd26);
    wire s_p11   = in_blk && (wa == 5'd27);
    wire s_p12   = in_blk && (wa == 5'd28);
    wire s_p13   = in_blk && (wa == 5'd29);
    wire s_p14   = in_blk && (wa == 5'd30);
    wire s_p15   = in_blk && (wa == 5'd31);

    assign vid_rdata =
          ({32{s_id}}    & 32'h5649_4431)
        | ({32{s_caps}}  & caps_w)
        | ({32{s_ctrl}}  & ctrl_w)
        | ({32{s_stat}}  & status_w)
        | ({32{s_stk}}   & sticky_w)
        | ({32{s_diag}}  & diag_w)
        | ({32{s_tlock}} & t_lock)
        | ({32{s_tcal}}  & t_calib)
        | ({32{s_vinf}}  & {16'd0, vin_frames})
        | ({32{s_voutf}} & {16'd0, vout_frames})
        | ({32{s_crci}}  & crc_in)
        | ({32{s_crco}}  & crc_out)
        | ({32{s_loop}}  & loop_h)
        | ({32{s_p0}}    & sk_lead)
        | ({32{s_p1}}    & sk_coinc)
        | ({32{s_p2}}    & sk_lag)
        | ({32{s_p3}}    & sk_other)
        | ({32{s_p4}}    & {16'd0, lat_min_v})
        | ({32{s_p5}}    & {16'd0, lat_max_s})
        | ({32{s_p6}}    & lat_sum_s)
        | ({32{s_p7}}    & lat_cnt_s)
        | ({32{s_p8}}    & win_rd_s)
        | ({32{s_p9}}    & win_wr_s)
        | ({32{s_p10}}   & {16'd0, win_cnt_s})
        | ({32{s_p11}}   & {26'd0, mon_flags})
        | ({32{s_p12}}   & {29'd0, mon_obs})
        | ({32{s_p13}}   & {8'd0, vin_words})
        | ({32{s_p14}}   & {8'd0, vout_words})
        | ({32{s_p15}}   & {27'd0, WIN_LOG2_W});
    assign vid_ready = 1'b1;
    assign vid_err   = 1'b0;

    /* verilator lint_off UNUSEDSIGNAL */
    wire unused_ok = &{1'b0, vid_wdata[31:5], vid_addr[1:0]};
    /* verilator lint_on UNUSEDSIGNAL */
endmodule
