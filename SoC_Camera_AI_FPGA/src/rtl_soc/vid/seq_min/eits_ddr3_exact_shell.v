// eits_ddr3_exact_shell (biến thể MIN) - vỏ DDR3 chính xác theo part, bộ tuần tự TỐI THIỂU (ARCH_fast 4.3).
//
// Cùng tên module và CÙNG danh sách cổng với vỏ của bản kế thừa (PRED/src/memory/eits_ddr3_exact_shell.v; 68 cổng, cùng tên, độ rộng,
// hướng và thứ tự), cùng tên instance (u_main_pll, u_reset_ctrl, u_ddr3_exact) và cùng hai instance của hãng nối như bản kế thừa:
// Gowin_PLL (PLL_ADV 50 -> 24/40/400 MHz kèm PLL_INIT) và EITS_DDR3_HYNIX_400M (Gowin DDR3 6.0, native UI 1:4, DQ32). Vì vậy mọi
// đường dẫn của CST/SDC viết cho vỏ kế thừa đều đúng nguyên văn khi top đặt vỏ này tên u_eits_ddr3_shell:
//   u_eits_ddr3_shell/u_ddr3_exact/gw3_top/u_ddr_phy_top/{u_dll,fclkdiv}     u_eits_ddr3_shell/u_main_pll/u_pll/PLL_inst
// Khác biệt duy nhất so với vỏ kế thừa: eits_ddr_reset_ctrl (1.135 dòng, kèm phân loại khởi động lại, chẩn đoán và theo dõi hãng) được
// thay bằng bộ tuần tự eits_ddr_seq_min (instance u_reset_ctrl) khoảng 220 dòng không kể chú thích và dòng trống, FSM đúng như ARCH_fast 4.3. KHÔNG bao giờ biên dịch cùng
// lúc với biến thể SHELL (cùng tên module); luồng build chọn file bằng EITS_DDR_SEQ=min|shell. pll_init.v vẫn chỉ có một định nghĩa.
// Không có timescale (như phần RTL còn lại của SoC); nối pass-through native UI và chân DDR3 là nguyên văn, không đổi độ rộng/cực/địa chỉ.
//
// ---------------------------------------------------------------- FSM (miền ref_clk_50m, 50 MHz liên tục)
//   shell_state  tên           điều kiện vào                                    ra khi
//   0 HOLD        giữ reset     system_resetn = 0 (async)                        system_resetn = 1: sang PLL_RESET ở cạnh clock đầu tiên
//   1 PLL_RESET   pll_reset = 1 sau HOLD hoặc sau mọi khởi động lại             đủ 256 nhịp (bộ đếm 0..255) -> LOCK_WAIT
//   2 LOCK_WAIT   pll_reset = 0 (PLL_INIT chạy ~13-16 ms rồi lock tăng)         100.000 mẫu lock ĐÃ ĐỒNG BỘ liên tiếp ở mức cao (bộ đếm trước
//                                                                               cạnh = 99.999 và mẫu hiện tại cao; mẫu thấp nào cũng xoá bộ
//                                                                               đếm: quy tắc 2 ms của erratum vendor UG306 5.1, "lock glitch") ->
//                                                                               CORE_RELEASE; hết 2.500.000 nhịp (50 ms) mà chưa đạt -> PLL_RESET
//   4 CORE_RELEASE generated_core_resetn = 1 (đúng một nhịp)                     -> CALIB_WAIT (nếu lock đã mất: PLL_RESET)
//   5 CALIB_WAIT  chờ init_calib_complete (2-FF)                                 mức cao -> RUN; hết 12.500.000 nhịp (250 ms) -> PLL_RESET
//   7 RUN         fresh_calib_valid_ddr = 1 và ddr_resetn nhả sau 3 nhịp dma_clk  mất lock -> PLL_RESET; mất init_calib_complete -> PLL_RESET
//   Mã trạng thái là tập con của mã trong eits_ddr_reset_ctrl (RUN = 7, nên shell_run = (shell_state == 4'h7) dùng được cho cả hai biến thể);
//   các mã 3 và 6 không dùng, mã 8 và 9 của bản kế thừa không có (mọi khởi động lại của MIN đi qua PLL_RESET). Mã bất hợp lệ -> PLL_RESET.
//   Mất lock được kiểm ở CORE_RELEASE, CALIB_WAIT và RUN (sau khi đã đạt chuẩn 2 ms thì mọi mẫu lock thấp là mất lock, không dung sai).
//   Ưu tiên khi nhiều sự kiện cùng nhịp: mất lock > hết giờ calib; mất lock > mất calib; đạt chuẩn lock thắng hết giờ lock.
//   Mọi khởi động lại đều đi PLL_RESET => PLL, XCLK 24 MHz của camera và memory_clk đều dừng và khởi động lại (camera về PWDN, cam_sub
//   tự cấu hình lại khi qualified_pll_lock lên lại).
// Chuẩn lock 2 ms cho lõi DDR3: rst_n của lõi chỉ nhả (generated_core_resetn = 1) sau khi lock đã đạt chuẩn; pll_lock của lõi luôn là lock THÔ.
// pll_stop của lõi nối thẳng vào enclk2 của PLL, không đảo (nối kiểu cũ "Sipeed" cộng với bảo vệ erratum); generated_ddr_rst KHÔNG
// được dùng để điều khiển bất cứ thứ gì (chỉ quan sát), đúng như quy tắc "ddr_rst không bao giờ nuôi rst_n".
//
// ---------------------------------------------------------------- ý nghĩa các cổng ra trong MIN (miền clock trong ngoặc; "ref" = ref_clk_50m, "ddr" = ddr_clk)
//   camera_clk_24m, snn_clk_40m, memory_clk   nối thẳng clkout0/1/2 của u_main_pll (snn_clk_40m không dùng ở V2)
//   ddr_clk                                   clk_out của lõi DDR3 (= dma_clk 100 MHz)
//   pll_reset (ref)                           flip-flop; 1 trong HOLD và PLL_RESET; nối vào Gowin_PLL.reset (tích cực CAO)
//   pll_enclk2                                = generated_pll_stop (nối thẳng, tổ hợp)
//   generated_core_resetn (ref)               flip-flop; 1 từ CORE_RELEASE đến hết RUN; nối vào rst_n của lõi DDR3 (tích cực thấp)
//   ddr_resetn (ddr)                          nguồn của reset VFB (top đăng ký thêm ba nhịp): ở mức 0 khi chưa RUN; async hạ ngay khi rời RUN; nhả đồng bộ sau 3 cạnh ddr_clk khi vào RUN
//   fresh_calib_valid_ddr (ddr)               cùng mạng với ddr_resetn trong MIN (RUN và đã nhả); top tạo mạng thô vfb_rst_raw_n = ddr_resetn & fresh_calib_valid_ddr, đăng ký qua ba flip-flop dma_clk
//                                              thành vfb_rst_n (hạ bất đồng bộ ngay, nhả sau 3 nhịp dma_clk) và nối init_calib_complete của VFB = fresh_calib_valid_ddr
//   qualified_pll_lock (ref), main_pll_epoch_resetn_src   = 1 từ khi lock đạt chuẩn 2 ms đến khi vào PLL_RESET (flip-flop cùng với core_resetn)
//   shell_ready (ref)                         = 1 trong RUN
//   ddr_fabric_epoch_resetn_src, cnn_common_resetn_src (ref)  RUN và đã nhả sau 3 cạnh ref_clk_50m
//   cnn_resetn, vendor_fault_armed (ddr)      = ddr_resetn
//   shell_state[3:0] (ref)                    mã trạng thái ở bảng trên
//   raw_pll_lock                              lock THÔ của u_main_pll (đã gồm PLL_INIT.O_LOCK)
//   generated_pll_stop, generated_ddr_rst, generated_calib_complete   pll_stop / ddr_rst / init_calib_complete của lõi DDR3 (quan sát)
//   shell_diag_sticky_ref (ref)               = (shell_diag_cause_ref != 0)
//   shell_diag_cause_ref[3:0] (ref)           NGUYÊN NHÂN KHỞI ĐỘNG LẠI ĐẦU TIÊN, dính đến khi diag_w1c_ref hoặc reset: 0 không có,
//                                              2 hết giờ lock, 3 mất lock, 5 hết giờ calib, 7 mất calib, 0xA trạng thái bất hợp lệ
//                                              (cùng mã với eits_ddr_reset_ctrl: 2 PLL_LOCK_TIMEOUT, 3 PLL_LOSS, 5 CALIB_TIMEOUT, 7 CALIB_LOSS, A ILLEGAL_STATE)
//   shell_diag_detail_ref[7:0] (ref)          [7:4] trạng thái ở thời điểm xảy ra nguyên nhân đầu tiên (mã của bảng FSM; với 0xA là mã bất hợp lệ)
//                                              [3] đã có ít nhất một khởi động lại nữa sau lần đầu (dính)
//                                              [2] init_calib_complete đã ở mức cao ngay lúc nhả reset lõi (dấu hiệu giá trị "cũ", dính)
//                                              [1] generated_pll_stop từng THẤP sau khi vào RUN (dính; quan sát ARCH_fast 4.2(d), bắt cả xung ngắn ở miền ddr)
//                                              [0] generated_ddr_rst từng CAO sau khi nhả reset lõi (dính; quan sát 4.2(d), bắt cả xung ngắn ở miền ddr)
//                                              Bit [1:0] không bị xoá bởi diag_w1c_ref (chỉ bởi diag_w1c_ddr hoặc reset); nên top vẫn dùng generated_* thô
//                                              để tự tính cờ dính của VID CSR cho cả hai biến thể SHELL và MIN.
//   restart_req_ready_ref                     = 0 (MIN không nhận yêu cầu khởi động lại thủ công)
//   adapter_diag_sticky_ddr, adapter_diag_code_ddr   = 0 (MIN không có adapter)
//   ddr_addr[15] = 0 (chân A15 của bo, M6, lõi chỉ lái A[14:0]); ddr_addr[14:0], ddr_ba, ddr_*_n, ddr_ck_p/n, ddr_cke, ddr_odt,
//   ddr_reset_n, ddr_dm, ddr_dq, ddr_dqs_p/n = các chân của lõi (nối nguyên văn)
//   mi_* = native UI nối thẳng vào lõi, không biến đổi (mask không đảo: cặp VFB/DDR3 của hãng)
// Cổng vào MIN BỎ QUA (giữ để tương thích chân): restart_req_valid_ref, adapter_fault, adapter_fault_code, fabric_watchdog_fault,
//   fabric_watchdog_code (top buộc 0); mi_sr_req, mi_ref_req, mi_burst nối thẳng vào lõi (top buộc 0, 0, 1). diag_w1c_ref xoá cause/detail[7:2]
//   (SHELL cũng xoá ngân hàng chẩn đoán); diag_w1c_ddr xoá detail[1:0]; cả hai top buộc 0 ở V2.
//
// ---------------------------------------------------------------- crossing
//   lock thô -> ref (2-FF raw_lock_sync1_ref/2), init_calib_complete -> ref (2-FF calib_sync1_ref/2), core_q -> ddr (2-FF core_ddr_s1/2),
//   run_q (flip-flop ref) -> xoá bất đồng bộ của ống nhả 3 flip-flop ở ddr (rel_pipe) và ở ref (com_pipe), quan sát seen_ddr_rst/seen_stop_low
//   (miền ddr) -> ref (2-FF obs_sync1/2). Tên raw_lock_sync1_ref giống eits_ddr_reset_ctrl nên false-path viết cho vỏ kế thừa vẫn khớp.
//
// ---------------------------------------------------------------- tham số (CHỈ để mô phỏng nhanh; bản build luôn dùng mặc định)
//   Ghi đè bằng defparam trên instance u_reset_ctrl: T_PLLRST_LAST (255), T_LOCK_HIGH_LAST (99999), T_LOCK_TO_LAST (2499999), T_CALIB_TO_LAST (12499999).
//
// ---------------------------------------------------------------- giả định chưa kiểm chứng ([UNKNOWN] cho đến khi chạy trên bo)
//   * lõi DDR3 hiệu chỉnh được với nối kiểu cũ này trên bo này; lõi tự xoá init_calib_complete khi rst_n = 0 (MIN KHÔNG đòi thấy mức thấp trước
//     khi chấp nhận mức cao, khác SHELL; detail[2] ghi lại nếu mức cao đã có sẵn lúc nhả);
//   * ddr_rst và pll_stop có thể đổi mức sau khi nhả/RUN mà không cần MIN phản ứng; cả hai chỉ được ghi lại (detail[1:0]).
//   * thời gian: PLL_INIT ~13-16 ms (ước tính: 13 ms cũ; pll_init.v của repo cho 15,78 ms trong một bench riêng) + lock 2 ms < 50 ms; hiệu chỉnh < 250 ms (cùng giới hạn với eits_ddr_reset_ctrl).
/* verilator lint_off DECLFILENAME */
module eits_ddr_seq_min #(
    parameter [7:0]  T_PLLRST_LAST    = 8'd255,
    parameter [16:0] T_LOCK_HIGH_LAST = 17'd99999,
    parameter [23:0] T_LOCK_TO_LAST   = 24'd2499999,
    parameter [23:0] T_CALIB_TO_LAST  = 24'd12499999
) (
    input  wire       ref_clk_50m,
    input  wire       system_resetn,
    input  wire       ddr_clk,

    input  wire       raw_pll_lock_async,
    input  wire       generated_pll_stop,
    input  wire       generated_ddr_rst,
    input  wire       generated_calib_complete,

    input  wire       diag_w1c_ref,
    input  wire       diag_w1c_ddr,

    output wire       pll_reset,
    output wire       pll_enclk2,
    output wire       generated_core_resetn,

    output wire       ddr_resetn,
    output wire       fresh_calib_valid_ddr,
    output wire       ddr_fabric_epoch_resetn_src,
    output wire       main_pll_epoch_resetn_src,
    output wire       cnn_common_resetn_src,
    output wire       cnn_resetn,
    output wire       shell_ready,
    output wire       qualified_pll_lock,
    output wire       vendor_fault_armed,
    output wire [3:0] shell_state,

    output wire       shell_diag_sticky_ref,
    output wire [3:0] shell_diag_cause_ref,
    output wire [7:0] shell_diag_detail_ref
);
    localparam [3:0] ST_HOLD   = 4'h0;
    localparam [3:0] ST_PLLRST = 4'h1;
    localparam [3:0] ST_LOCK   = 4'h2;
    localparam [3:0] ST_CORE   = 4'h4;
    localparam [3:0] ST_CALIB  = 4'h5;
    localparam [3:0] ST_RUN    = 4'h7;

    localparam [3:0] CAUSE_NONE        = 4'h0;
    localparam [3:0] CAUSE_LOCK_TO     = 4'h2;
    localparam [3:0] CAUSE_PLL_LOSS    = 4'h3;
    localparam [3:0] CAUSE_CALIB_TO    = 4'h5;
    localparam [3:0] CAUSE_CALIB_LOSS  = 4'h7;
    localparam [3:0] CAUSE_ILLEGAL     = 4'hA;

    // ------------------------------------------------------------ đồng bộ hoá lock thô và init_calib_complete vào ref_clk_50m
    // Mọi flip-flop của module còn có giá trị nạp sẵn bằng đúng giá trị reset (declaration initialiser, như eits_cam_rsync): mô phỏng không có X
    // khi system_resetn bắt đầu ở mức thấp mà không có cạnh xuống nào; trên FPGA đây là trạng thái ngay sau khi nạp cấu hình.
    /* verilator lint_off PROCASSINIT */
    (* async_reg = "true", syn_preserve = 1, syn_keep = 1 *) reg raw_lock_sync1_ref = 1'b0;
    (* async_reg = "true", syn_preserve = 1, syn_keep = 1 *) reg raw_lock_sync2_ref = 1'b0;
    (* async_reg = "true", syn_preserve = 1, syn_keep = 1 *) reg calib_sync1_ref    = 1'b0;
    (* async_reg = "true", syn_preserve = 1, syn_keep = 1 *) reg calib_sync2_ref    = 1'b0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge ref_clk_50m or negedge system_resetn) begin
        if (!system_resetn) begin
            raw_lock_sync1_ref <= 1'b0;
            raw_lock_sync2_ref <= 1'b0;
            calib_sync1_ref    <= 1'b0;
            calib_sync2_ref    <= 1'b0;
        end else begin
            raw_lock_sync1_ref <= raw_pll_lock_async;
            raw_lock_sync2_ref <= raw_lock_sync1_ref;
            calib_sync1_ref    <= generated_calib_complete;
            calib_sync2_ref    <= calib_sync1_ref;
        end
    end

    // ------------------------------------------------------------ FSM
    /* verilator lint_off PROCASSINIT */
    reg [3:0]  state       = ST_HOLD;
    reg [23:0] timer       = 24'd0;   // số nhịp đã ở trong trạng thái hiện tại (PLL_RESET, LOCK_WAIT, CALIB_WAIT)
    reg [16:0] lock_cnt    = 17'd0;   // số mẫu lock đồng bộ liên tiếp ở mức cao (chỉ đếm trong LOCK_WAIT)
    reg        pll_reset_q = 1'b1;
    reg        core_q      = 1'b0;
    reg        run_q       = 1'b0;
    /* verilator lint_on PROCASSINIT */

    wire lock_ok   = raw_lock_sync2_ref;
    wire calib_ok  = calib_sync2_ref;
    wire lock_succ = (state == ST_LOCK) && lock_ok && (lock_cnt == T_LOCK_HIGH_LAST);

    // Các biến tổ hợp cũng có giá trị nạp sẵn đúng với trạng thái khởi tạo (HOLD -> PLL_RESET): một khối always @* không chắc đã chạy ở thời điểm
    // 0 của mô phỏng, nên nếu thiếu chúng state_n có thể còn X ở cạnh clock đầu tiên sau khi nhả reset.
    /* verilator lint_off PROCASSINIT */
    reg [3:0] state_n  = ST_PLLRST;
    reg       ev       = 1'b0;     // sự kiện khởi động lại (đi PLL_RESET)
    reg [3:0] ev_cause = CAUSE_NONE;
    /* verilator lint_on PROCASSINIT */
    always @* begin
        state_n  = state;
        ev       = 1'b0;
        ev_cause = CAUSE_NONE;
        case (state)
            ST_HOLD:   state_n = ST_PLLRST;
            ST_PLLRST: if (timer[7:0] == T_PLLRST_LAST) state_n = ST_LOCK;
            ST_LOCK: begin
                if (lock_succ) begin
                    state_n = ST_CORE;
                end else if (timer == T_LOCK_TO_LAST) begin
                    state_n = ST_PLLRST; ev = 1'b1; ev_cause = CAUSE_LOCK_TO;
                end
            end
            ST_CORE: begin
                if (!lock_ok) begin
                    state_n = ST_PLLRST; ev = 1'b1; ev_cause = CAUSE_PLL_LOSS;
                end else begin
                    state_n = ST_CALIB;
                end
            end
            ST_CALIB: begin
                if (!lock_ok) begin
                    state_n = ST_PLLRST; ev = 1'b1; ev_cause = CAUSE_PLL_LOSS;
                end else if (calib_ok) begin
                    state_n = ST_RUN;
                end else if (timer == T_CALIB_TO_LAST) begin
                    state_n = ST_PLLRST; ev = 1'b1; ev_cause = CAUSE_CALIB_TO;
                end
            end
            ST_RUN: begin
                if (!lock_ok) begin
                    state_n = ST_PLLRST; ev = 1'b1; ev_cause = CAUSE_PLL_LOSS;
                end else if (!calib_ok) begin
                    state_n = ST_PLLRST; ev = 1'b1; ev_cause = CAUSE_CALIB_LOSS;
                end
            end
            default: begin
                state_n = ST_PLLRST; ev = 1'b1; ev_cause = CAUSE_ILLEGAL;
            end
        endcase
    end

    wire timed_state = (state == ST_PLLRST) || (state == ST_LOCK) || (state == ST_CALIB);

    always @(posedge ref_clk_50m or negedge system_resetn) begin
        if (!system_resetn) begin
            state       <= ST_HOLD;
            timer       <= 24'd0;
            lock_cnt    <= 17'd0;
            pll_reset_q <= 1'b1;
            core_q      <= 1'b0;
            run_q       <= 1'b0;
        end else begin
            state <= state_n;
            if (state_n != state)  timer <= 24'd0;
            else if (timed_state)  timer <= timer + 24'd1;

            if (state != ST_LOCK)                               lock_cnt <= 17'd0;
            else if (!lock_ok || lock_cnt == T_LOCK_HIGH_LAST)  lock_cnt <= 17'd0;
            else                                                lock_cnt <= lock_cnt + 17'd1;

            // các đầu ra đăng ký theo trạng thái KẾ TIẾP: đổi cùng nhịp với shell_state, không có glitch
            pll_reset_q <= (state_n == ST_HOLD) || (state_n == ST_PLLRST);
            core_q      <= (state_n == ST_CORE) || (state_n == ST_CALIB) || (state_n == ST_RUN);
            run_q       <= (state_n == ST_RUN);
        end
    end

    // ------------------------------------------------------------ ống nhả sau RUN
    // ddr_resetn / fresh_calib_valid_ddr: xoá bất đồng bộ khi run_q = 0, nhả đồng bộ sau 3 cạnh ddr_clk (mẫu reset synchroniser).
    /* verilator lint_off PROCASSINIT */
    reg [2:0] rel_pipe = 3'b000;
    /* verilator lint_on PROCASSINIT */
    always @(posedge ddr_clk or negedge run_q) begin
        if (!run_q) rel_pipe <= 3'b000;
        else        rel_pipe <= {rel_pipe[1:0], 1'b1};
    end
    // Nguồn reset chung của miền ref: cùng mẫu, 3 cạnh ref_clk_50m.
    /* verilator lint_off PROCASSINIT */
    reg [2:0] com_pipe = 3'b000;
    /* verilator lint_on PROCASSINIT */
    always @(posedge ref_clk_50m or negedge run_q) begin
        if (!run_q) com_pipe <= 3'b000;
        else        com_pipe <= {com_pipe[1:0], 1'b1};
    end

    // ------------------------------------------------------------ quan sát ARCH_fast 4.2(d), bắt ở miền ddr_clk (bắt được cả xung 10 ns)
    /* verilator lint_off PROCASSINIT */
    (* async_reg = "true", syn_preserve = 1, syn_keep = 1 *) reg core_ddr_s1 = 1'b0;
    (* async_reg = "true", syn_preserve = 1, syn_keep = 1 *) reg core_ddr_s2 = 1'b0;
    reg seen_ddr_rst  = 1'b0;      // generated_ddr_rst cao sau khi nhả reset lõi
    reg seen_stop_low = 1'b0;      // generated_pll_stop thấp sau khi vào RUN (rel_pipe[2] = 1)
    /* verilator lint_on PROCASSINIT */
    always @(posedge ddr_clk or negedge system_resetn) begin
        if (!system_resetn) begin
            core_ddr_s1   <= 1'b0;
            core_ddr_s2   <= 1'b0;
            seen_ddr_rst  <= 1'b0;
            seen_stop_low <= 1'b0;
        end else begin
            core_ddr_s1 <= core_q;
            core_ddr_s2 <= core_ddr_s1;
            if (diag_w1c_ddr) begin
                seen_ddr_rst  <= 1'b0;
                seen_stop_low <= 1'b0;
            end else begin
                if (core_ddr_s2 && generated_ddr_rst) seen_ddr_rst  <= 1'b1;
                if (rel_pipe[2] && !generated_pll_stop) seen_stop_low <= 1'b1;
            end
        end
    end
    /* verilator lint_off PROCASSINIT */
    (* async_reg = "true", syn_preserve = 1, syn_keep = 1 *) reg [1:0] obs_sync1_ref = 2'b00;
    (* async_reg = "true", syn_preserve = 1, syn_keep = 1 *) reg [1:0] obs_sync2_ref = 2'b00;
    /* verilator lint_on PROCASSINIT */
    always @(posedge ref_clk_50m or negedge system_resetn) begin
        if (!system_resetn) begin
            obs_sync1_ref <= 2'b00;
            obs_sync2_ref <= 2'b00;
        end else begin
            obs_sync1_ref <= {seen_stop_low, seen_ddr_rst};
            obs_sync2_ref <= obs_sync1_ref;
        end
    end

    // ------------------------------------------------------------ chẩn đoán: nguyên nhân đầu tiên (dính), chi tiết
    /* verilator lint_off PROCASSINIT */
    reg [3:0] cause_q = CAUSE_NONE;
    reg [3:0] evst_q  = 4'h0;
    reg       multi_q = 1'b0;
    reg       stale_q = 1'b0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge ref_clk_50m or negedge system_resetn) begin
        if (!system_resetn) begin
            cause_q <= CAUSE_NONE;
            evst_q  <= 4'h0;
            multi_q <= 1'b0;
            stale_q <= 1'b0;
        end else begin
            if (ev && (cause_q == CAUSE_NONE || diag_w1c_ref)) begin
                cause_q <= ev_cause;
                evst_q  <= state;
                multi_q <= 1'b0;
            end else if (ev) begin
                multi_q <= 1'b1;
            end else if (diag_w1c_ref) begin
                cause_q <= CAUSE_NONE;
                evst_q  <= 4'h0;
                multi_q <= 1'b0;
            end

            if (diag_w1c_ref)                       stale_q <= 1'b0;
            else if (state == ST_CORE && calib_ok)  stale_q <= 1'b1;
        end
    end

    // ------------------------------------------------------------ đầu ra
    assign pll_reset                    = pll_reset_q;
    assign pll_enclk2                   = generated_pll_stop;
    assign generated_core_resetn        = core_q;
    assign ddr_resetn                   = rel_pipe[2];
    assign fresh_calib_valid_ddr        = rel_pipe[2];
    assign ddr_fabric_epoch_resetn_src  = com_pipe[2];
    assign cnn_common_resetn_src        = com_pipe[2];
    assign main_pll_epoch_resetn_src    = core_q;
    assign cnn_resetn                   = rel_pipe[2];
    assign shell_ready                  = run_q;
    assign qualified_pll_lock           = core_q;
    assign vendor_fault_armed           = rel_pipe[2];
    assign shell_state                  = state;
    assign shell_diag_sticky_ref        = (cause_q != CAUSE_NONE);
    assign shell_diag_cause_ref         = cause_q;
    assign shell_diag_detail_ref        = {evst_q, multi_q, stale_q, obs_sync2_ref[1], obs_sync2_ref[0]};
endmodule
/* verilator lint_on DECLFILENAME */


module eits_ddr3_exact_shell (
    input  wire         ref_clk_50m,
    input  wire         system_resetn,

    input  wire         restart_req_valid_ref,
    output wire         restart_req_ready_ref,
    input  wire         diag_w1c_ref,
    input  wire         diag_w1c_ddr,

    input  wire         adapter_fault,
    input  wire [7:0]   adapter_fault_code,
    input  wire         fabric_watchdog_fault,
    input  wire [7:0]   fabric_watchdog_code,

    output wire         camera_clk_24m,
    output wire         snn_clk_40m,
    output wire         memory_clk,
    output wire         ddr_clk,

    output wire         pll_reset,
    output wire         pll_enclk2,
    output wire         generated_core_resetn,

    output wire         ddr_resetn,
    output wire         fresh_calib_valid_ddr,
    output wire         ddr_fabric_epoch_resetn_src,
    output wire         main_pll_epoch_resetn_src,
    output wire         cnn_common_resetn_src,
    output wire         cnn_resetn,
    output wire         shell_ready,
    output wire [3:0]   shell_state,

    output wire         raw_pll_lock,
    output wire         qualified_pll_lock,
    output wire         generated_pll_stop,
    output wire         generated_ddr_rst,
    output wire         generated_calib_complete,
    output wire         vendor_fault_armed,

    output wire         adapter_diag_sticky_ddr,
    output wire [7:0]   adapter_diag_code_ddr,
    output wire         shell_diag_sticky_ref,
    output wire [3:0]   shell_diag_cause_ref,
    output wire [7:0]   shell_diag_detail_ref,

    output wire         mi_cmd_ready,
    input  wire [2:0]   mi_cmd,
    input  wire         mi_cmd_en,
    input  wire [28:0]  mi_addr,

    output wire         mi_wr_data_rdy,
    input  wire [255:0] mi_wr_data,
    input  wire         mi_wr_data_en,
    input  wire         mi_wr_data_end,
    input  wire [31:0]  mi_wr_data_mask,

    output wire [255:0] mi_rd_data,
    output wire         mi_rd_data_valid,
    output wire         mi_rd_data_end,

    input  wire         mi_burst,
    input  wire         mi_sr_req,
    output wire         mi_sr_ack,
    input  wire         mi_ref_req,
    output wire         mi_ref_ack,

    output wire [15:0]  ddr_addr,
    output wire [2:0]   ddr_ba,
    output wire         ddr_cs_n,
    output wire         ddr_ras_n,
    output wire         ddr_cas_n,
    output wire         ddr_we_n,
    output wire         ddr_ck_p,
    output wire         ddr_ck_n,
    output wire         ddr_cke,
    output wire         ddr_odt,
    output wire         ddr_reset_n,
    output wire [3:0]   ddr_dm,
    inout  wire [31:0]  ddr_dq,
    inout  wire [3:0]   ddr_dqs_p,
    inout  wire [3:0]   ddr_dqs_n
);
    // Cổng vào được giữ chỉ để tương thích chân với vỏ kế thừa (xem tiêu đề): MIN không dùng chúng.
    /* verilator lint_off UNUSEDSIGNAL */
    wire unused_ports = restart_req_valid_ref | adapter_fault | (|adapter_fault_code) |
                        fabric_watchdog_fault | (|fabric_watchdog_code);
    /* verilator lint_on UNUSEDSIGNAL */

    // Lõi chỉ lái A[14:0]; chân A15 (M6) của bo do dự án nối 0.
    assign ddr_addr[15] = 1'b0;

    // Ranh giới PLL mức cao: enclk2 là đầu ra pll_stop KHÔNG đảo của lõi DDR3 (GW5AST-138K); enclk0/1 = 1.
    Gowin_PLL u_main_pll (
        .clkin   (ref_clk_50m),
        .init_clk(ref_clk_50m),
        .enclk0  (1'b1),
        .enclk1  (1'b1),
        .enclk2  (pll_enclk2),
        .clkout0 (camera_clk_24m),
        .clkout1 (snn_clk_40m),
        .clkout2 (memory_clk),
        .lock    (raw_pll_lock),
        .reset   (pll_reset)
    );

    // Bộ tuần tự tối thiểu (thay eits_ddr_reset_ctrl của vỏ kế thừa).
    eits_ddr_seq_min u_reset_ctrl (
        .ref_clk_50m                 (ref_clk_50m),
        .system_resetn               (system_resetn),
        .ddr_clk                     (ddr_clk),
        .raw_pll_lock_async          (raw_pll_lock),
        .generated_pll_stop          (generated_pll_stop),
        .generated_ddr_rst           (generated_ddr_rst),
        .generated_calib_complete    (generated_calib_complete),
        .diag_w1c_ref                (diag_w1c_ref),
        .diag_w1c_ddr                (diag_w1c_ddr),
        .pll_reset                   (pll_reset),
        .pll_enclk2                  (pll_enclk2),
        .generated_core_resetn       (generated_core_resetn),
        .ddr_resetn                  (ddr_resetn),
        .fresh_calib_valid_ddr       (fresh_calib_valid_ddr),
        .ddr_fabric_epoch_resetn_src (ddr_fabric_epoch_resetn_src),
        .main_pll_epoch_resetn_src   (main_pll_epoch_resetn_src),
        .cnn_common_resetn_src       (cnn_common_resetn_src),
        .cnn_resetn                  (cnn_resetn),
        .shell_ready                 (shell_ready),
        .qualified_pll_lock          (qualified_pll_lock),
        .vendor_fault_armed          (vendor_fault_armed),
        .shell_state                 (shell_state),
        .shell_diag_sticky_ref       (shell_diag_sticky_ref),
        .shell_diag_cause_ref        (shell_diag_cause_ref),
        .shell_diag_detail_ref       (shell_diag_detail_ref)
    );

    // Không có yêu cầu khởi động lại thủ công và không có adapter trong MIN.
    assign restart_req_ready_ref   = 1'b0;
    assign adapter_diag_sticky_ddr = 1'b0;
    assign adapter_diag_code_ddr   = 8'h00;

    // Ranh giới DDR3 chính xác: lệnh, dữ liệu, mask, làm tươi và phản hồi native là nối nguyên văn.
    EITS_DDR3_HYNIX_400M u_ddr3_exact (
        .clk                   (ref_clk_50m),
        .pll_stop              (generated_pll_stop),
        .memory_clk            (memory_clk),
        .pll_lock              (raw_pll_lock),
        .rst_n                 (generated_core_resetn),
        .clk_out               (ddr_clk),
        .ddr_rst               (generated_ddr_rst),
        .init_calib_complete   (generated_calib_complete),
        .cmd_ready             (mi_cmd_ready),
        .cmd                   (mi_cmd),
        .cmd_en                (mi_cmd_en),
        .addr                  (mi_addr),
        .wr_data_rdy           (mi_wr_data_rdy),
        .wr_data               (mi_wr_data),
        .wr_data_en            (mi_wr_data_en),
        .wr_data_end           (mi_wr_data_end),
        .wr_data_mask          (mi_wr_data_mask),
        .rd_data               (mi_rd_data),
        .rd_data_valid         (mi_rd_data_valid),
        .rd_data_end           (mi_rd_data_end),
        .sr_req                (mi_sr_req),
        .ref_req               (mi_ref_req),
        .sr_ack                (mi_sr_ack),
        .ref_ack               (mi_ref_ack),
        .burst                 (mi_burst),
        .O_ddr_addr            (ddr_addr[14:0]),
        .O_ddr_ba              (ddr_ba),
        .O_ddr_cs_n            (ddr_cs_n),
        .O_ddr_ras_n           (ddr_ras_n),
        .O_ddr_cas_n           (ddr_cas_n),
        .O_ddr_we_n            (ddr_we_n),
        .O_ddr_clk             (ddr_ck_p),
        .O_ddr_clk_n           (ddr_ck_n),
        .O_ddr_cke             (ddr_cke),
        .O_ddr_odt             (ddr_odt),
        .O_ddr_reset_n         (ddr_reset_n),
        .O_ddr_dqm             (ddr_dm),
        .IO_ddr_dq             (ddr_dq),
        .IO_ddr_dqs            (ddr_dqs_p),
        .IO_ddr_dqs_n          (ddr_dqs_n)
    );
endmodule
