`timescale 1ns/1ps
// ddr3_native_model - mô hình hành vi của GIAO DIỆN NATIVE UI của lõi Gowin DDR3 (EITS_DDR3_HYNIX_400M, 1:4, DQ32, 256 bit), dùng bên trong
// ddr3_ip_stub.v. Mô phỏng RTL của IP thật không có (mã hoá), nên ngữ nghĩa lấy từ báo cáo A1 §2.3 (suy ra từ hợp đồng native adapter của tiền nhiệm,
// KHÔNG phải từ sổ tay IPUG281): đây là [INF], không phải hành vi đã đo.
//
//   cmd        : chỉ 3'b000 = ghi, 3'b001 = đọc; addr = địa chỉ theo từ DQ 4 byte, một beat 256 bit tăng addr thêm 8 (addr[2:0] = 0)
//   ghi        : lệnh và dữ liệu là hai bắt tay riêng (cmd_en & cmd_ready, wr_data_en & wr_data_rdy); dữ liệu có thể TRƯỚC lệnh một nhịp, CÙNG nhịp
//                hoặc SAU lệnh; mask 1 = byte bị che (VFB luôn lái 0); không có phản hồi ghi
//   đọc        : không có back-pressure; mỗi lệnh đọc được nhận trả về đúng MỘT nhịp rd_data_valid = rd_data_end = 1 mang 256 bit, theo thứ tự lệnh,
//                độ trễ ngẫu nhiên LAT_MIN..LAT_MAX (đếm theo nhịp clk: từ cạnh nhận lệnh đến cạnh lấy mẫu thấy rd_data_valid = 1; đúng định nghĩa L của
//                eits_vid_ddr_mon)
//   ready      : cmd_ready / wr_data_rdy là flip-flop (đổi cùng cạnh clk) và có khoảng ngừng NGẪU NHIÊN, cộng chu kỳ làm tươi (REF_PERIOD nhịp một lần,
//                ngừng REF_LEN nhịp), cộng móc stall_all; chế độ `mode` quyết định quan hệ giữa hai ready:
//                  0 RANDOM  hai ready độc lập, mỗi nhịp bằng 1 với xác suất p_cmd/256 và p_data/256 (độ lệch ghi trải mọi lớp)
//                  1..4      "phản ứng": khi thấy một lệnh ghi và dữ liệu của nó đang được trình (giữ nguyên tới khi được nhận), mô hình lập lịch đúng một
//                            xung ready cho lệnh và một xung ready cho dữ liệu cách nhau định trước, nên MỌI cặp ghi có cùng độ lệch (không phụ thuộc pha trình ra):
//                  1 COINC   cả hai ready cùng nhịp (nhịp +1)                         -> độ lệch 0
//                  2 LEAD    dữ liệu ở +1, lệnh ở +2 (dữ liệu được nhận TRƯỚC lệnh 1 nhịp) -> độ lệch -1
//                  3 LAG     lệnh ở +1, dữ liệu ở +2                                  -> độ lệch +1
//                  4 OTHER   lệnh ở +1, dữ liệu ở +4                                  -> độ lệch +3 (lớp "khác")
//                            lệnh đọc (không có dữ liệu): một xung ready ở +1. Không có cặp mới được lập lịch trước khi cặp trước được nhận xong (quá 64 nhịp: bỏ).
//                Các chế độ 1..4 dùng để kiểm bộ đếm skew của eits_vid_ddr_mon với lưu lượng thật của VFB.
//   bộ nhớ     : MEM_BEATS beat 256 bit (mặc định 196 608 = 6 MiB, cửa sổ của VFB), khởi động bằng 0; địa chỉ >= 0x180000 hoặc addr[2:0] != 0 được đếm
//                (n_oob, n_misal) và bị bỏ qua (không ghi, đọc trả 0)
//   rst_n      : mức thấp = chưa hiệu chỉnh / đang reset: không ready, hàng đợi bị xoá, nội dung bộ nhớ GIỮ NGUYÊN
// Móc kiểm thử (reg/integer, testbench ghi qua tên phân cấp): mode, p_cmd, p_data, lat_min, lat_max, ref_on, stall_all, drop_reads, inj_rd
// Bộ đếm (testbench đọc): n_wr_cmd, n_wr_dat, n_wr_commit, n_rd_cmd, n_rd_ret, n_bad_cmd, n_oob, n_misal, n_mask_nz, n_end_bad, n_wc_over, n_wd_over
// Tác vụ: flip_mem(beat, bit) đảo một bit của beat đã lưu (hỏng bộ nhớ tĩnh)
module ddr3_native_model #(
    parameter [31:0]  SEED       = 32'h1BAD_B002,
    parameter integer P_CMD      = 200,
    parameter integer P_DATA     = 200,
    parameter integer LAT_MIN    = 9,
    parameter integer LAT_MAX    = 21,
    parameter integer REF_PERIOD = 780,
    parameter integer REF_LEN    = 26,
    parameter integer MEM_BEATS  = 196608
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire [2:0]   cmd,
    input  wire         cmd_en,
    input  wire [28:0]  addr,
    output wire         cmd_ready,
    output wire         wr_data_rdy,
    input  wire [255:0] wr_data,
    input  wire         wr_data_en,
    input  wire         wr_data_end,
    input  wire [31:0]  wr_data_mask,
    output wire [255:0] rd_data,
    output wire         rd_data_valid,
    output wire         rd_data_end
);
    // ------------------------------------------------------------------ móc và bộ đếm
    integer mode       = 0;
    integer p_cmd      = P_CMD;
    integer p_data     = P_DATA;
    integer lat_min    = LAT_MIN;
    integer lat_max    = LAT_MAX;
    reg     ref_on     = (REF_PERIOD != 0);
    reg     stall_all  = 1'b0;
    reg     drop_reads = 1'b0;
    reg     inj_rd     = 1'b0;                 // móc một lần: trả MỘT nhịp rd_data_valid = end không có lệnh đọc nào (thử obs[1] của bộ giám sát)

    integer n_wr_cmd = 0, n_wr_dat = 0, n_wr_commit = 0, n_rd_cmd = 0, n_rd_ret = 0;
    integer n_bad_cmd = 0, n_oob = 0, n_misal = 0, n_mask_nz = 0, n_end_bad = 0, n_wc_over = 0, n_wd_over = 0;

    // ------------------------------------------------------------------ bộ nhớ
    reg [255:0] mem [0:MEM_BEATS-1];
    integer mi;
    initial for (mi = 0; mi < MEM_BEATS; mi = mi + 1) mem[mi] = 256'd0;
    task flip_mem(input integer beat, input integer bitpos);
        begin mem[beat][bitpos] = ~mem[beat][bitpos]; end
    endtask

    // ------------------------------------------------------------------ hàng đợi ghi (địa chỉ, dữ liệu) và hàng đợi đọc
    localparam integer WQ = 16;
    localparam integer RQ = 64;
    reg [28:0]  wc_addr [0:WQ-1];
    reg [255:0] wd_data [0:WQ-1];
    reg [31:0]  wd_mask [0:WQ-1];
    integer wc_wp = 0, wc_rp = 0, wd_wp = 0, wd_rp = 0;

    reg [255:0] rq_data [0:RQ-1];
    integer     rq_due  [0:RQ-1];
    integer rq_wp = 0, rq_rp = 0;
    integer last_due = 0;

    reg [31:0] rnd = SEED;
    integer    cyc = 0;
    integer    plan_c = 0, plan_d = 0, pend_age = 0;
    reg        pend_c = 1'b0, pend_d = 1'b0;
    integer    ref_cnt = 0;
    integer    ref_left = 0;

    reg        cmd_rdy_q = 1'b0;
    reg        dat_rdy_q = 1'b0;
    reg        rv_q      = 1'b0;
    reg [255:0] rd_q     = 256'd0;
    assign cmd_ready     = cmd_rdy_q;
    assign wr_data_rdy   = dat_rdy_q;
    assign rd_data_valid = rv_q;
    assign rd_data_end   = rv_q;
    assign rd_data       = rd_q;

    integer bi, b, lat, off_c, off_d;
    reg       acc_cmd, acc_dat, c_ok, d_ok, stall_next;
    reg [31:0] t;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cmd_rdy_q <= 1'b0;
            dat_rdy_q <= 1'b0;
            rv_q      <= 1'b0;
            wc_wp = 0; wc_rp = 0; wd_wp = 0; wd_rp = 0;
            rq_wp = 0; rq_rp = 0; last_due = 0;
            plan_c = 0; plan_d = 0; pend_c = 1'b0; pend_d = 1'b0; pend_age = 0; ref_cnt = 0; ref_left = 0;
        end else begin
            cyc = cyc + 1;
            // xorshift32
            t = rnd ^ (rnd << 13); t = t ^ (t >> 17); t = t ^ (t << 5); rnd = t;

            // -------- nhận lệnh / dữ liệu (giá trị ready đang hiện ra TRƯỚC cạnh này, đầu vào lấy ở cạnh này)
            acc_cmd = cmd_en && cmd_rdy_q;
            acc_dat = wr_data_en && dat_rdy_q;
            if (wr_data_en && (wr_data_end !== 1'b1)) n_end_bad = n_end_bad + 1;
            if (acc_cmd) begin
                bi = addr[28:3];
                if (cmd == 3'b000) begin
                    n_wr_cmd = n_wr_cmd + 1;
                    if (wc_wp - wc_rp >= WQ) n_wc_over = n_wc_over + 1;
                    else begin wc_addr[wc_wp % WQ] = addr; wc_wp = wc_wp + 1; end
                end else if (cmd == 3'b001) begin
                    n_rd_cmd = n_rd_cmd + 1;
                    if (addr[2:0] != 3'b000) n_misal = n_misal + 1;
                    lat = lat_min + ((lat_max > lat_min) ? (rnd[23:8] % (lat_max - lat_min + 1)) : 0);
                    if (lat < 1) lat = 1;
                    if (rq_wp - rq_rp >= RQ) begin
                        n_bad_cmd = n_bad_cmd + 1;
                    end else begin
                        rq_data[rq_wp % RQ] = (addr >= 29'h0180000 || addr[2:0] != 3'b000 || bi >= MEM_BEATS) ? 256'd0 : mem[bi];
                        if (addr >= 29'h0180000 || bi >= MEM_BEATS) n_oob = n_oob + 1;
                        rq_due[rq_wp % RQ] = (cyc + lat - 1 > last_due) ? (cyc + lat - 1) : (last_due + 1);
                        last_due = rq_due[rq_wp % RQ];
                        rq_wp = rq_wp + 1;
                    end
                end else begin
                    n_bad_cmd = n_bad_cmd + 1;
                end
            end
            if (acc_dat) begin
                n_wr_dat = n_wr_dat + 1;
                if (wr_data_mask != 32'd0) n_mask_nz = n_mask_nz + 1;
                if (wd_wp - wd_rp >= WQ) n_wd_over = n_wd_over + 1;
                else begin wd_data[wd_wp % WQ] = wr_data; wd_mask[wd_wp % WQ] = wr_data_mask; wd_wp = wd_wp + 1; end
            end
            // -------- cặp lệnh ghi + dữ liệu -> bộ nhớ
            while (wc_wp != wc_rp && wd_wp != wd_rp) begin
                if (wc_addr[wc_rp % WQ] >= 29'h0180000 || wc_addr[wc_rp % WQ][2:0] != 3'b000 || wc_addr[wc_rp % WQ][28:3] >= MEM_BEATS) begin
                    n_oob = n_oob + 1;
                    if (wc_addr[wc_rp % WQ][2:0] != 3'b000) n_misal = n_misal + 1;
                end else begin
                    bi = wc_addr[wc_rp % WQ][28:3];
                    for (b = 0; b < 32; b = b + 1)
                        if (!wd_mask[wd_rp % WQ][b]) mem[bi][8*b +: 8] = wd_data[wd_rp % WQ][8*b +: 8];
                end
                n_wr_commit = n_wr_commit + 1;
                wc_rp = wc_rp + 1; wd_rp = wd_rp + 1;
            end
            // -------- trả dữ liệu đọc
            if (rq_wp != rq_rp && rq_due[rq_rp % RQ] <= cyc) begin
                if (!drop_reads) begin rv_q <= 1'b1; rd_q <= rq_data[rq_rp % RQ]; n_rd_ret = n_rd_ret + 1; end
                else rv_q <= 1'b0;
                rq_rp = rq_rp + 1;
            end else if (inj_rd) begin
                rv_q <= 1'b1; rd_q <= {8{32'hC0DE_0001}}; inj_rd = 1'b0;
            end else begin
                rv_q <= 1'b0;
            end
            // -------- ready của nhịp kế tiếp
            if (ref_left > 0) ref_left = ref_left - 1;
            else if (ref_on && REF_PERIOD != 0) begin
                ref_cnt = ref_cnt + 1;
                if (ref_cnt >= REF_PERIOD) begin ref_cnt = 0; ref_left = REF_LEN; end
            end
            stall_next = stall_all || (ref_left > 0);       // làm tươi hoặc stall_all: không lập kế hoạch mới (và ở chế độ RANDOM: không ready)
            c_ok = 1'b0; d_ok = 1'b0;
            if (mode == 0) begin
                c_ok = (rnd[7:0] < p_cmd); d_ok = (rnd[31:24] < p_data);
            end else begin
                // chế độ phản ứng: huỷ kế hoạch quá hạn, ghi nhận lệnh/dữ liệu đã được nhận, lập lịch cặp mới, phát các xung ready đã hẹn.
                // Làm tươi chỉ chặn việc lập kế hoạch mới; một cặp đã lập kế hoạch được hoàn tất nguyên vẹn (độ lệch của cặp không bị chia cắt bởi làm tươi);
                // stall_all (móc kiểm thử) đóng băng cả kế hoạch.
                if (acc_cmd) begin pend_c = 1'b0; end
                if (acc_dat) begin pend_d = 1'b0; end
                if (pend_c || pend_d) begin
                    pend_age = pend_age + 1;
                    if (pend_age > 64 && !stall_all) begin pend_c = 1'b0; pend_d = 1'b0; plan_c = 0; plan_d = 0; end
                end else pend_age = 0;
                if (!pend_c && !pend_d && !stall_next) begin
                    if ((cmd_en && !acc_cmd) && cmd == 3'b000 && (wr_data_en && !acc_dat)) begin
                        case (mode)
                            1: begin off_c = 1; off_d = 1; end
                            2: begin off_c = 2; off_d = 1; end
                            3: begin off_c = 1; off_d = 2; end
                            default: begin off_c = 1; off_d = 4; end
                        endcase
                        plan_c = off_c; plan_d = off_d; pend_c = 1'b1; pend_d = 1'b1; pend_age = 0;
                    end else if ((cmd_en && !acc_cmd) && cmd != 3'b000) begin
                        plan_c = 1; plan_d = 0; pend_c = 1'b1; pend_age = 0;
                    end
                end
                if (!stall_all) begin
                    if (plan_c > 0) begin plan_c = plan_c - 1; if (plan_c == 0) c_ok = 1'b1; end
                    if (plan_d > 0) begin plan_d = plan_d - 1; if (plan_d == 0) d_ok = 1'b1; end
                end
            end
            cmd_rdy_q <= c_ok && ((mode == 0) ? !stall_next : !stall_all) && (wc_wp - wc_rp < WQ - 4) && (rq_wp - rq_rp < RQ - 4);
            dat_rdy_q <= d_ok && ((mode == 0) ? !stall_next : !stall_all) && (wd_wp - wd_rp < WQ - 4);
        end
    end
endmodule
