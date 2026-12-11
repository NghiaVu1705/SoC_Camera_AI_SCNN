`timescale 1ns/1ps
// tb_vid_cam_tap - testbench tự kiểm của eits_vid_cam_tap (bộ lấy pixel PCLK cho cầu camera -> VFB, ARCH_fast 6).
//
// Mô hình tham chiếu trong testbench, viết ở mức hành vi (không dùng snn_reset_sync, cmos_8_16bit hay thanh ghi dịch của RTL), dựa trên đặc tả ở
// header RTL:
//   * reset: arst_n xuống => MỌI đầu ra về 0 NGAY (không cần PCLK); nhả: rstn lên sau cạnh PCLK thứ 3 kể từ khi arst_n cao, các flip-flop bắt đầu
//     theo chân ở cạnh thứ 4. Mô hình đếm số cạnh PCLK kể từ khi arst_n cao (rel_cnt), reset về 0 mỗi lần arst_n xuống.
//   * cam_frame_start = VSYNC được lấy mẫu cao ở cạnh này VÀ thấp ở cạnh trước (thấy một PCLK sau cạnh lấy mẫu): vs_cur & ~vs_prev.
//   * cam_href = HREF lấy mẫu ở cạnh gần nhất (trễ 1).
//   * ghép từ: trong một dãy HREF cao liên tiếp, byte thứ 1 và thứ 2 của mỗi cặp (byte đầu = byte cao) tạo từ {byte đầu, byte sau},
//     cam_pixel_valid = 1 đúng một PCLK ngay sau cạnh lấy mẫu byte thứ 2, cam_rgb565 giữ giá trị giữa các từ và về 0 khi reset;
//     byte lẻ cuối dòng bị bỏ, HREF thấp (kể cả chỉ một nhịp) bắt đầu lại việc ghép cặp.
// So MỌI đầu ra (cam_frame_start, cam_href, cam_pixel_valid, cam_rgb565) 1 ns sau mỗi cạnh PCLK, 1 ns sau mỗi lần arst_n đổi, và giữa chu kỳ.
// Kiểm thêm (bất biến): cam_pixel_valid kéo theo cam_href ở cùng chu kỳ; không X ở bất kỳ đầu ra nào.
// Kích thích: khung camera có cấu trúc (VSYNC rộng 1..6 PCLK, back porch, dòng HREF dài chẵn và LẺ, dòng chỉ 1 byte, khe 1..4 PCLK), khung hẹp, nhiễu ngẫu nhiên
// (HREF/VSYNC/dữ liệu từng chu kỳ), arst_n xuống/lên ở các thời điểm bất kỳ giữa dòng và giữa xung VSYNC, PCLK bị dừng khi reset (assert bất đồng bộ
// khi không có clock, nhả khi chưa có clock).
// Chạy: sim/run_vid_unit.sh OUT vid_cam_tap      In "TB_VID_CAM_TAP: PASS checks=N errors=0" hoặc FAIL.
module tb_vid_cam_tap;
    reg pclk = 1'b0;
    reg pclk_en = 1'b1;
    always begin #5.95; if (pclk_en) pclk = ~pclk; end         // 84,03 MHz: cạnh lên ở 5,95 ns, 17,85 ns ... (cạnh xuống ở 11,9 ns, 23,8 ns)

    reg        arst_n = 1'b1;                 // cao lúc cấp nguồn rồi xuống ở 2 ns: snn_reset_sync / cmos_8_16bit của bản kế thừa không có giá trị nạp sẵn nên chỉ định nghĩa được sau một sự kiện reset
    reg  [7:0] db = 8'd0;
    reg        href = 1'b0, vsync = 1'b0;
    wire       fs, ch, pv;
    wire [15:0] rgb;
    eits_vid_cam_tap dut (.cmos_pclk(pclk), .arst_n(arst_n), .cmos_db(db), .cmos_href(href), .cmos_vsync(vsync),
                          .cam_frame_start(fs), .cam_href(ch), .cam_pixel_valid(pv), .cam_rgb565(rgb));

    // ------------------------------------------------------------------ mô hình
    integer    checks = 0, errors = 0;
    integer    cov_fs = 0, cov_pv = 0, cov_odd = 0, cov_rel_mid = 0, cov_rst = 0;
    integer    rel_cnt = 0;
    reg        m_rstn  = 1'b0;
    reg        m_vs_cur = 1'b0, m_vs_prev = 1'b0;
    reg        m_href_q = 1'b0;
    reg        m_phase  = 1'b0;        // 1: đã nhận byte đầu của một cặp
    reg        m_hprev  = 1'b0;
    reg [7:0]  m_first  = 8'd0;
    reg        m_valid  = 1'b0;
    reg [15:0] m_rgb    = 16'd0;
    integer    m_run    = 0;           // độ dài dãy HREF cao hiện tại (byte)
    reg        e_fs;

    task model_clear;
        begin
            m_vs_cur = 1'b0; m_vs_prev = 1'b0; m_href_q = 1'b0; m_phase = 1'b0; m_hprev = 1'b0; m_valid = 1'b0; m_rgb = 16'd0; m_run = 0;
        end
    endtask

    always @(negedge arst_n) begin
        cov_rst = cov_rst + 1;
        rel_cnt = 0; m_rstn = 1'b0; model_clear;
    end

    always @(posedge pclk) begin
        if (m_rstn) begin
            m_vs_prev = m_vs_cur;
            m_vs_cur  = vsync;
            m_href_q  = href;
            m_valid   = 1'b0;
            if (!href) begin
                if (m_run % 2 == 1) cov_odd = cov_odd + 1;
                m_run = 0;
                m_phase = 1'b0;
            end else begin
                m_run = m_run + 1;
                if (!m_hprev) begin m_phase = 1'b1; m_first = db; end
                else if (m_phase) begin m_rgb = {m_first, db}; m_valid = 1'b1; m_phase = 1'b0; cov_pv = cov_pv + 1; end
                else begin m_phase = 1'b1; m_first = db; end
            end
            m_hprev = href;
            if (m_vs_cur && !m_vs_prev) cov_fs = cov_fs + 1;
        end
        // phát hành: số cạnh kể từ khi arst_n cao
        if (arst_n) begin
            if (rel_cnt < 3) rel_cnt = rel_cnt + 1;
            if (rel_cnt >= 3 && !m_rstn) begin
                m_rstn = 1'b1;
                if (href || vsync) cov_rel_mid = cov_rel_mid + 1;
            end
        end else begin
            rel_cnt = 0;
        end
        #1;
        chk(1);
    end

    task chk1(input [255:0] name, input [31:0] got, input [31:0] exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                if (errors < 20) $display("MISMATCH tap %0s got=%h exp=%h t=%0t", name, got, exp, $time);
            end
        end
    endtask
    task chk(input integer tag);
        begin
            e_fs = m_vs_cur & ~m_vs_prev;
            if (!m_rstn) e_fs = 1'b0;
            chk1("cam_frame_start",  fs,  e_fs);
            chk1("cam_href",         ch,  m_href_q);
            chk1("cam_pixel_valid",  pv,  m_valid);
            chk1("cam_rgb565",       rgb, m_rgb);
            // bất biến
            checks = checks + 1;
            if (pv === 1'b1 && ch !== 1'b1) begin errors = errors + 1; $display("MISMATCH tap: pixel_valid without cam_href t=%0t", $time); end
        end
    endtask
    always @(negedge pclk) begin #1; chk(2); end
    always @(arst_n) begin #1; chk(3); end

    // ------------------------------------------------------------------ PRNG
    reg [31:0] rs = 32'hCA3D00F1;
    function [31:0] urand(input integer dummy);
        begin
            rs = rs ^ (rs << 13); rs = rs ^ (rs >> 17); rs = rs ^ (rs << 5);
            urand = rs;
        end
    endfunction

    // ------------------------------------------------------------------ kích thích (đổi ở cạnh xuống của PCLK)
    task cyc(input a, input v, input h, input [7:0] d);
        begin
            @(negedge pclk);
            arst_n = a; vsync = v; href = h; db = d;
        end
    endtask

    reg [31:0] r;
    integer i, j, k, nb, g;

    // một dòng HREF: nb byte (dữ liệu ngẫu nhiên) rồi khe g chu kỳ
    task hline(input integer nbytes, input integer gap, input v);
        integer q;
        begin
            for (q = 0; q < nbytes; q = q + 1) begin
                r = urand(0);
                cyc(1'b1, v, 1'b1, r[7:0]);
            end
            for (q = 0; q < gap; q = q + 1) begin
                r = urand(0);
                cyc(1'b1, v, 1'b0, r[7:0]);
            end
        end
    endtask
    // một khung: VSYNC cao vsw, back porch vbp, nl dòng (độ dài ngẫu nhiên <= maxb byte, có cả lẻ), front porch
    task cam_frame(input integer vsw, input integer vbp, input integer nl, input integer maxb, input integer maxgap);
        integer q;
        begin
            for (q = 0; q < vsw; q = q + 1) begin r = urand(0); cyc(1'b1, 1'b1, 1'b0, r[7:0]); end
            for (q = 0; q < vbp; q = q + 1) begin r = urand(0); cyc(1'b1, 1'b0, 1'b0, r[7:0]); end
            for (q = 0; q < nl; q = q + 1) begin
                r = urand(0);
                hline(1 + (r[15:8] % maxb), 1 + (r[19:16] % maxgap), 1'b0);
            end
            for (q = 0; q < 3; q = q + 1) begin r = urand(0); cyc(1'b1, 1'b0, 1'b0, r[7:0]); end
        end
    endtask

    integer vbad;
    initial begin
        // giá trị lúc cấp nguồn: hai thanh ghi của chính module (vs_q, href_q) có giá trị nạp sẵn 0 => cam_frame_start = 0, cam_href = 0 ngay lúc đầu.
        // cam_pixel_valid / cam_rgb565 đến từ cmos_8_16bit (verbatim, không có giá trị nạp sẵn) nên là X cho đến khi có sự kiện reset đầu tiên
        // (chỉ ảnh hưởng mô phỏng; trên FPGA mọi flip-flop cấp nguồn bằng 0).
        #1;
        chk1("powerup_fs", fs, 0);
        chk1("powerup_href", ch, 0);
        #1;
        arst_n = 1'b0;                                       // sự kiện reset đầu tiên (cạnh xuống), PCLK chưa chạy: đầu ra phải về 0 không cần clock
        #1;
        chk(0);
        repeat (3) cyc(1'b0, 1'b0, 1'b0, 8'd0);

        // ---- 1: nhả reset (ba cạnh) khi chân đang ở trạng thái "đang chạy"
        // nhả với HREF và VSYNC đang cao: dòng bắt đầu giữa chừng, xung VSYNC giữa chừng cho một cam_frame_start sớm
        for (i = 0; i < 12; i = i + 1) begin
            cyc(1'b0, 1'b1, 1'b1, 8'hA0 + i);
            cyc(1'b0, 1'b1, 1'b1, 8'hB0 + i);
            for (j = 0; j < 12; j = j + 1) begin
                r = urand(0);
                cyc(1'b1, (i % 3 == 0) ? 1'b1 : (j < 6), 1'b1, r[7:0]);
            end
            for (j = 0; j < 4; j = j + 1) begin r = urand(0); cyc(1'b1, 1'b0, 1'b0, r[7:0]); end
            cyc(1'b0, 1'b0, 1'b0, 8'd0);                                  // reset lại (không có cạnh clock thứ 3 nào được bỏ lỡ)
        end

        // ---- 2: khung có cấu trúc
        repeat (3) begin
            cam_frame(1, 2, 6, 24, 3);
            cam_frame(2, 0, 4, 9, 4);
            cam_frame(6, 3, 5, 40, 2);
        end
        for (k = 0; k < 120; k = k + 1) begin
            r = urand(0);
            cam_frame(1 + (r[2:0] % 6), r[5:3] % 5, 1 + (r[9:6] % 8), 1 + (r[14:10] % 40), 1 + (r[17:15] % 4));
        end
        // dòng chỉ 1 byte, 2 byte, 3 byte, 5 byte, gap 1; hai dòng sát nhau
        for (k = 1; k < 10; k = k + 1) begin
            hline(k, 1, 1'b0);
            hline(k, 2, 1'b0);
        end
        for (k = 0; k < 30; k = k + 1) hline(1, 1, 1'b0);

        // ---- 3: reset trong khi chạy: giữa dòng, giữa xung VSYNC, giữa cặp byte (assert đồng bộ với clock, asynchronous so với logic)
        for (k = 0; k < 80; k = k + 1) begin
            r = urand(0);
            cyc(1'b1, 1'b1, 1'b0, r[7:0]);                       // vsync cao
            for (j = 0; j < 3 + (k % 7); j = j + 1) begin r = urand(0); cyc(1'b1, (j < 2), 1'b1, r[7:0]); end
            r = urand(0);
            cyc(1'b0, r[0], r[1], r[15:8]);                      // arst_n xuống (một chu kỳ)
            if (k % 3 == 0) begin r = urand(0); cyc(1'b0, r[0], r[1], r[15:8]); end
            for (j = 0; j < 12; j = j + 1) begin r = urand(0); cyc(1'b1, 1'b1, 1'b1, r[7:0]); end
            cyc(1'b1, 1'b0, 1'b0, 8'd0);
        end

        // ---- 4: PCLK dừng: assert bất đồng bộ khi không có clock, nhả khi không có clock
        for (k = 0; k < 20; k = k + 1) begin
            // chạy một lúc với dữ liệu để có trạng thái khác 0
            for (j = 0; j < 12; j = j + 1) begin r = urand(0); cyc(1'b1, (j == 3), (j > 1), r[7:0]); end
            @(negedge pclk);
            vsync = 1'b1; href = 1'b1; db = 8'h5A;
            pclk_en = 1'b0;                                       // dừng clock (đang ở mức thấp)
            #7;
            arst_n = 1'b0;                                        // assert khi không có clock: đầu ra phải về 0 sau 1 ns
            #20;
            arst_n = 1'b1;                                        // nhả khi không có clock: vẫn phải ở reset
            #30;
            db = 8'hC3 + k;
            pclk_en = 1'b1;                                       // clock quay lại: rstn lên sau cạnh thứ 3, theo chân từ cạnh thứ 4
            for (j = 0; j < 10; j = j + 1) begin r = urand(0); cyc(1'b1, (k % 2 == 0) ? 1'b1 : (j > 4), 1'b1, r[7:0]); end
            cyc(1'b1, 1'b0, 1'b0, 8'd0);
        end
        // clock dừng giữa chừng KHÔNG có reset: các giá trị phải giữ nguyên
        for (k = 0; k < 6; k = k + 1) begin
            for (j = 0; j < 6; j = j + 1) begin r = urand(0); cyc(1'b1, (j == 2), 1'b1, r[7:0]); end
            @(negedge pclk);
            pclk_en = 1'b0;
            #50;
            pclk_en = 1'b1;
            cyc(1'b1, 1'b0, 1'b0, 8'd0);
        end

        // ---- 5: nhiễu ngẫu nhiên hoàn toàn (HREF/VSYNC/dữ liệu từng chu kỳ, reset thỉnh thoảng)
        for (k = 0; k < 40; k = k + 1) begin
            for (j = 0; j < 4000; j = j + 1) begin
                r = urand(0);
                case (k % 5)
                    0: cyc(r[31:27] != 5'd0 || (k % 2 == 1), r[0], r[1], r[15:8]);
                    1: cyc(1'b1, (r[3:0] == 4'd0) ? ~vsync : vsync, (r[6:4] != 3'd0), r[15:8]);       // HREF hầu như luôn cao, thỉnh thoảng thấp
                    2: cyc(1'b1, (r[5:0] == 6'd0) ? ~vsync : vsync, (r[7:6] == 2'd0), r[15:8]);       // HREF hầu như luôn thấp
                    3: cyc(r[31:26] != 6'd0, (r[2:0] == 3'd0) ? ~vsync : vsync, (r[9:3] != 7'd0) ? href : ~href, r[15:8]);
                    default: cyc(1'b1, r[9], (r[4:2] != 3'd0) ? href : ~href, r[15:8]);
                endcase
            end
        end
        cyc(1'b1, 1'b0, 1'b0, 8'd0);
        repeat (8) cyc(1'b1, 1'b0, 1'b0, 8'd0);

        // ---- kết quả
        vbad = 0;
        if (cov_fs < 200 || cov_pv < 5000 || cov_odd < 50 || cov_rel_mid < 10 || cov_rst < 100) begin
            vbad = 1;
            $display("coverage too low: frame_start=%0d words=%0d odd_lines=%0d release_mid=%0d resets=%0d", cov_fs, cov_pv, cov_odd, cov_rel_mid, cov_rst);
        end
        if (errors == 0 && vbad == 0) $display("TB_VID_CAM_TAP: PASS checks=%0d errors=0 (frame_starts=%0d words=%0d odd_lines=%0d resets=%0d)", checks, cov_fs, cov_pv, cov_odd, cov_rst);
        else                          $display("TB_VID_CAM_TAP: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end

    initial begin
        #(32'd10_000_000);                  // 10 ms mô phỏng (bài chạy xong ở khoảng 2 ms)
        $display("TB_VID_CAM_TAP: FAIL watchdog");
        $finish;
    end
endmodule
