// eits_vid_ddr_mon - bộ giám sát THỤ ĐỘNG giao diện native UI giữa Gowin VFB và Gowin DDR3 IP (ARCH_fast 4.2).
// Chỉ đọc các tín hiệu điều khiển của liên kết 1:1 VFB <-> DDR3; KHÔNG lái ngược lại bất cứ thứ gì, không chặn, không trễ đường dữ liệu
// (mỗi tín hiệu vào chỉ là tải của một LUT/flip-flop, không có dữ liệu 256 bit). Thay thế phần kiểm tra mà frontend của bản kế thừa
// từng làm, và đo ba thứ mà bản kế thừa chưa bao giờ đo được trên silicon: độ lệch giữa lệnh ghi và dữ liệu ghi, độ trễ đọc L, hiệu suất lệnh.
//
// Miền clock : dma_clk (clk_out của DDR3 IP, 100 MHz); toàn bộ logic và mọi đầu ra nằm trong miền này. Đầu ra là flip-flop thường;
//              top đưa chúng sang miền AHB bằng eits_vid_snap (một bản cho mỗi giá trị nhiều bit) hoặc eits_vid_sync1 (cờ một bit).
// Reset      : không có cổng reset. Mọi thanh ghi có giá trị nạp sẵn khi cấu hình (như eits_cam_sync2); clr xoá thống kê. dma_clk có thể
//              dừng (DDR3 chưa chạy): module đứng yên và tiếp tục khi clock quay lại.
//
// Cổng vào (tất cả đồng bộ với clk; nối thẳng vào cùng dây với DDR3 IP, ARCH_fast 4.1)
//   clk                dma_clk
//   en                 mức (đã qua 2-FF vào dma_clk): bật GHI NHẬN. 0 = không đặt cờ, không tăng bộ đếm, không lấy mẫu độ trễ, cửa sổ đứng yên.
//                      Việc theo dõi nội bộ (ghép cặp lệnh/dữ liệu, đếm lệnh đọc đang chờ) vẫn chạy khi en = 0. eits_vid_dctl nối
//                      en = CTRL.MON_EN (đã đồng bộ) AND (16 nhịp dma_clk kể từ khi reset của VFB nhả), vì trạng thái reset của các đầu ra VFB của hãng
//                      là [UNKNOWN] (ví dụ wr_data_end có thể khác wr_data_en lúc reset) và đầu ra đã đăng ký của VFB còn giữ nó vài nhịp SAU khi reset
//                      nhả: en chỉ chặn tầng 1 nên chỉ gating bằng mức reset là chưa đủ (REV-CDC #2); không được làm bật cờ giả.
//                      en và clr tác động ở tầng 1, một nhịp sau khi các sự kiện của cùng nhịp vào được giải mã: một sự kiện cùng nhịp với clr vẫn
//                      được tính SAU clr (tb_vid_ddr_mon d_en_clr).
//   clr                xung một nhịp dma_clk (CTRL.CLR sau khi qua miền clock): xoá cờ, obs và mọi thống kê. KHÔNG xoá trạng thái theo dõi
//                      (cặp lệnh/dữ liệu đang treo, lệnh đọc đang chờ) nên xoá giữa chừng không làm lệch việc ghép cặp. Ưu tiên hơn ghi nhận.
//   cmd[2:0]           VFB O_cmd        (0 ghi, 1 đọc)
//   cmd_en             VFB O_cmd_en
//   addr[28:0]         VFB O_addr       (địa chỉ từ DQ 32 bit; một beat 256 bit = 8 từ)
//   cmd_ready          DDR3 cmd_ready
//   wr_data_en         VFB O_wr_data_en
//   wr_data_rdy        DDR3 wr_data_rdy
//   wr_data_end        VFB O_wr_data_end
//   wr_data_mask[31:0] VFB O_wr_data_mask
//   rd_data_valid      DDR3 rd_data_valid
//   rd_data_end        DDR3 rd_data_end
//   (wr_data[255:0] và rd_data[255:0] KHÔNG được giám sát: không cần và sẽ tốn tải trên 512 dây.)
// Tham số
//   WIN_LOG2  26   cửa sổ hiệu suất = 2^WIN_LOG2 chu kỳ dma_clk ghi nhận (mặc định 2^26 = 67.108.864 chu kỳ = 0,671 s ở 100 MHz; bản
//                  ARCH_fast 4.2(c) ghi "1,34 s" tương ứng 2^27; yêu cầu giao cho khối này ghi 2^26 nên mặc định là 2^26). Phạm vi 2 đến 30. Chỉ để mô phỏng nhanh.
//
// Giới hạn đã biết: hàng đợi chờ ghép cặp (dq cho dữ liệu đến trước lệnh, cq cho lệnh đến trước dữ liệu) bão hoà ở 7 phần tử. Nếu từ 8 beat dữ liệu trở lên được chấp nhận
// trước lệnh tương ứng (hoặc ngược lại) thì các phần tử từ thứ 8 bị bỏ im lặng, các cặp sau ghép sai bạn và skew_* phân loại sai cho tới lần đồng bộ lại sau 16 nhịp rảnh.
// Với VFB độ lệch nằm trong ±1 nên không xảy ra, nhưng một độ lệch dài thật sẽ bị che (không có cờ obs cho việc này; tb_vid_ddr_mon d_sat đặc trưng hoá hành vi).
//
// Tiền xử lý: mọi tín hiệu vào được giải mã và ghi vào flip-flop một lần (tầng 0, độ trễ 1 nhịp, giống nhau cho mọi tín hiệu nên không
// làm lệch quan hệ thời gian giữa lệnh/dữ liệu/đọc). Mọi phép đo bên dưới dùng các sự kiện đã đăng ký.
//   "lệnh được chấp nhận"   = cmd_en & cmd_ready;  ghi: cmd = 0; đọc: cmd = 1
//   "dữ liệu được chấp nhận" = wr_data_en & wr_data_rdy
//
// Cờ dính (flags[5:0], đặt khi en = 1, xoá bằng clr; "lỗi giao thức" của VID CSR STICKY[7] = OR của sáu bit này)
//   [0] cmd không thuộc {0,1}            : cmd_en = 1 và cmd[2:1] != 0 (kiểm khi lệnh được đưa ra, kể cả chưa được chấp nhận)
//   [1] addr[2:0] != 0                   : cmd_en = 1 và địa chỉ không chia hết cho 8 từ (một beat = 8 từ DQ)
//   [2] addr >= 0x180000                 : cmd_en = 1 và địa chỉ (từ DQ) nằm ngoài 6 MiB của VFB (0x180000 từ x 4 byte)
//   [3] mask != 0                        : wr_data_en = 1 và wr_data_mask khác 0 (VFB luôn lái mask = 0)
//   [4] wr_data_end != wr_data_en        : ở bất kỳ nhịp nào (VFB luôn lái wr_data_end = wr_data_en)
//   [5] lệnh đọc khi dữ liệu ghi đang treo: một lệnh đọc được chấp nhận trong khi đã có ít nhất một beat dữ liệu ghi được chấp nhận mà
//                                          lệnh ghi tương ứng chưa được chấp nhận (dữ liệu "dẫn trước" lệnh ghi và lệnh đọc chen vào).
//                                          Không đặt khi đọc đi liền sau lệnh ghi mà dữ liệu còn đến sau (dữ liệu "chậm hơn", hợp lệ).
//                                          Cách hiểu "treo" này là CHỌN LỌC của người viết module, 07/11/2026 (ARCH_fast chỉ ghi "read command while write data pending").
//   Quan sát (obs[2:0], không phải lỗi giao thức, top không nên OR vào cờ lỗi; kiểm các giả định của phép đo)
//   [0] rd_data_valid != rd_data_end ở một nhịp nào đó (giả định "một lệnh đọc trả đúng một nhịp valid = end" sai)
//   [1] rd_data_valid khi không có lệnh đọc nào đang chờ (dữ liệu đọc không có lệnh, hoặc lệnh đã bị bỏ do quá thời gian theo dõi)
//   [2] thống kê độ trễ đã bão hoà (lat_cnt hoặc lat_sum sắp tràn): ngừng lấy mẫu mới, trung bình lat_sum/lat_cnt vẫn đúng
//
// Độ lệch ghi (skew_*, bộ đếm 32 bit bão hoà ở 0xFFFFFFFF, mỗi lần một cặp lệnh ghi/dữ liệu được ghép xong). Ghép theo thứ tự:
//   lệnh ghi thứ k với beat dữ liệu thứ k; độ lệch = (nhịp dữ liệu được chấp nhận) - (nhịp lệnh được chấp nhận), tính theo nhịp CHẤP NHẬN:
//   skew_lead  = -1 (dữ liệu được chấp nhận đúng một nhịp TRƯỚC lệnh)     skew_coinc = 0 (cùng nhịp)
//   skew_lag   = +1 (dữ liệu được chấp nhận đúng một nhịp SAU lệnh)       skew_other = mọi độ lệch khác (|độ lệch| >= 2, kể cả do bên kia chưa ready)
//   Một cặp chỉ được đếm khi phần tử đến SAU của cặp xuất hiện. Nếu luồng ghi dừng (không có cmd_en ghi và không có wr_data_en được đưa ra)
//   16 nhịp liên tiếp thì các phần tử đang treo bị bỏ (đồng bộ lại, để một lần mất cặp khi reset/khởi động lại không làm lệch vĩnh viễn):
//   phần tử đến sau muộn hơn phần tử trước tối đa 16 nhịp vẫn được ghép (vào skew_other), muộn 17 nhịp trở lên thì không (đã kiểm biên).
//
// Độ trễ đọc L (lat_*): L = số nhịp từ lúc một lệnh ĐỌC được chấp nhận đến nhịp rd_data_valid đầu tiên, chỉ đo cho lệnh đọc được chấp nhận
//   khi không còn lệnh đọc nào đang chờ ("first read", tính cả trường hợp dữ liệu của lệnh trước trả về đúng nhịp lệnh mới được chấp nhận).
//   lat_min (khởi tạo 0xFFFF = chưa có mẫu), lat_max, lat_sum (tổng L, 32 bit), lat_cnt (số mẫu, 32 bit); L bão hoà ở 0xFFFF.
//   Số lệnh đọc đang chờ = lệnh đọc được chấp nhận - số nhịp rd_data_valid; nếu 1023 nhịp liên tiếp không có lệnh đọc và không có
//   rd_data_valid thì bộ đếm đang chờ và phép đo đang dở bị bỏ (đồng bộ lại). Biên đã kiểm: một rd_data_valid đến muộn hơn lệnh tối đa
//   1023 nhịp (L = 1023) vẫn được ghép; muộn 1024 nhịp thì bị coi là dữ liệu không có lệnh (obs[1]) và không lấy mẫu. Một lệnh đọc mà dữ liệu
//   không bao giờ về (mất) làm dữ liệu của lệnh đọc kế tiếp bị gán nhầm cho nó (L lớn bất thường trong lat_max) cho đến khi đồng bộ lại.
//
// Hiệu suất lệnh (win_*): số lệnh đọc và lệnh ghi được chấp nhận trong CỬA SỔ ĐÃ HOÀN THÀNH gần nhất (2^WIN_LOG2 chu kỳ ghi nhận), được
//   chốt ở cuối cửa sổ; win_cnt = số cửa sổ đã hoàn thành. Hiệu suất = (win_rd + win_wr) / 2^WIN_LOG2 (tối đa một lệnh mỗi nhịp).
//   Lệnh ở nhịp cuối của cửa sổ được tính vào cửa sổ đó. Cửa sổ đầu tiên bắt đầu ở cạnh clock đầu tiên sau clr (hoặc sau khi nạp cấu hình);
//   bộ đếm chu kỳ chỉ chạy khi en = 1, nên mỗi cửa sổ đúng 2^WIN_LOG2 chu kỳ ghi nhận (en = 0 làm cửa sổ đang chạy đứng yên).
//   Đã kiểm với WIN_LOG2 = 26 mặc định bằng một mô phỏng đủ 67.108.864 chu kỳ (lệnh theo chu kỳ đều: đúng 2^25 lệnh đọc, 2^24 lệnh ghi).
//
// Độ trễ quan sát: mọi đầu ra chậm hơn tín hiệu vào 2 nhịp dma_clk (một tầng giải mã + một tầng thống kê).
//
// Cổng ra (flip-flop thường, miền dma_clk; giá trị khởi tạo/sau clr nêu trong ngoặc)
//   flags[5:0] (0)   obs[2:0] (0)   skew_lead/skew_coinc/skew_lag/skew_other[31:0] (0)   lat_min[15:0] (FFFF)   lat_max[15:0] (0)
//   lat_sum[31:0] (0)   lat_cnt[31:0] (0)   win_rd[31:0] (0)   win_wr[31:0] (0)   win_cnt[15:0] (0, quay vòng tự nhiên)
module eits_vid_ddr_mon #(
    parameter integer WIN_LOG2 = 26
) (
    input  wire        clk,
    input  wire        en,
    input  wire        clr,

    input  wire [2:0]  cmd,
    input  wire        cmd_en,
    input  wire [28:0] addr,
    input  wire        cmd_ready,
    input  wire        wr_data_en,
    input  wire        wr_data_rdy,
    input  wire        wr_data_end,
    input  wire [31:0] wr_data_mask,
    input  wire        rd_data_valid,
    input  wire        rd_data_end,

    output wire [5:0]  flags,
    output wire [2:0]  obs,
    output wire [31:0] skew_lead,
    output wire [31:0] skew_coinc,
    output wire [31:0] skew_lag,
    output wire [31:0] skew_other,
    output wire [15:0] lat_min,
    output wire [15:0] lat_max,
    output wire [31:0] lat_sum,
    output wire [31:0] lat_cnt,
    output wire [31:0] win_rd,
    output wire [31:0] win_wr,
    output wire [15:0] win_cnt
);
    eits_vid_ddr_mon_core #(.WIN_LOG2(WIN_LOG2)) u_core (
        .clk(clk), .en(en), .clr_stat(clr), .clr_win(clr),
        .cmd(cmd), .cmd_en(cmd_en), .addr(addr), .cmd_ready(cmd_ready),
        .wr_data_en(wr_data_en), .wr_data_rdy(wr_data_rdy), .wr_data_end(wr_data_end), .wr_data_mask(wr_data_mask),
        .rd_data_valid(rd_data_valid), .rd_data_end(rd_data_end),
        .flags(flags), .obs(obs),
        .skew_lead(skew_lead), .skew_coinc(skew_coinc), .skew_lag(skew_lag), .skew_other(skew_other),
        .lat_min(lat_min), .lat_max(lat_max), .lat_sum(lat_sum), .lat_cnt(lat_cnt),
        .win_rd(win_rd), .win_wr(win_wr), .win_cnt(win_cnt)
    );
endmodule

/* verilator lint_off DECLFILENAME */
module eits_vid_ddr_mon_core #(
    parameter integer WIN_LOG2 = 26
) (
    input  wire        clk,
    input  wire        en,
    input  wire        clr_stat,
    input  wire        clr_win,

    input  wire [2:0]  cmd,
    input  wire        cmd_en,
    input  wire [28:0] addr,
    input  wire        cmd_ready,
    input  wire        wr_data_en,
    input  wire        wr_data_rdy,
    input  wire        wr_data_end,
    input  wire [31:0] wr_data_mask,
    input  wire        rd_data_valid,
    input  wire        rd_data_end,

    output wire [5:0]  flags,
    output wire [2:0]  obs,
    output wire [31:0] skew_lead,
    output wire [31:0] skew_coinc,
    output wire [31:0] skew_lag,
    output wire [31:0] skew_other,
    output wire [15:0] lat_min,
    output wire [15:0] lat_max,
    output wire [31:0] lat_sum,
    output wire [31:0] lat_cnt,
    output wire [31:0] win_rd,
    output wire [31:0] win_wr,
    output wire [15:0] win_cnt
);
    // ------------------------------------------------------------------ tầng 0: giải mã và đăng ký một lần
    /* verilator lint_off PROCASSINIT */
    reg s_wcmd   = 1'b0;   // lệnh ghi được chấp nhận
    reg s_rcmd   = 1'b0;   // lệnh đọc được chấp nhận
    reg s_wdat   = 1'b0;   // beat dữ liệu ghi được chấp nhận
    reg s_rv     = 1'b0;   // rd_data_valid
    reg s_wpres  = 1'b0;   // có hoạt động ghi được đưa ra (lệnh ghi hoặc dữ liệu), dù đã được chấp nhận hay chưa
    reg s_e_cmd  = 1'b0;
    reg s_e_al   = 1'b0;
    reg s_e_rng  = 1'b0;
    reg s_e_mask = 1'b0;
    reg s_e_wend = 1'b0;
    reg s_e_rend = 1'b0;
    /* verilator lint_on PROCASSINIT */

    always @(posedge clk) begin
        s_wcmd   <= cmd_en & cmd_ready & (cmd == 3'b000);
        s_rcmd   <= cmd_en & cmd_ready & (cmd == 3'b001);
        s_wdat   <= wr_data_en & wr_data_rdy;
        s_rv     <= rd_data_valid;
        s_wpres  <= (cmd_en & (cmd == 3'b000)) | wr_data_en;
        s_e_cmd  <= cmd_en & (cmd[2:1] != 2'b00);
        s_e_al   <= cmd_en & (addr[2:0] != 3'b000);
        s_e_rng  <= cmd_en & (addr >= 29'h0180000);
        s_e_mask <= wr_data_en & (wr_data_mask != 32'd0);
        s_e_wend <= wr_data_end ^ wr_data_en;
        s_e_rend <= rd_data_valid ^ rd_data_end;
    end

    // ------------------------------------------------------------------ ghép cặp lệnh ghi / dữ liệu ghi (theo dõi, luôn chạy)
    // dq = số beat dữ liệu đã được chấp nhận mà lệnh chưa đến ("dữ liệu dẫn trước"); cq = số lệnh ghi đã được chấp nhận mà dữ liệu chưa đến.
    // Một trong hai luôn bằng 0. age = tuổi (nhịp, bão hoà ở 3) của phần tử treo cũ nhất = độ lệch nếu nó được ghép ở nhịp này.
    /* verilator lint_off PROCASSINIT */
    reg [2:0] dq    = 3'd0;
    reg [2:0] cq    = 3'd0;
    reg [1:0] age   = 2'd0;
    reg [4:0] widle = 5'd0;
    /* verilator lint_on PROCASSINIT */

    wire       dq_nz    = (dq != 3'd0);
    wire       cq_nz    = (cq != 3'd0);
    wire       pop      = (dq_nz & s_wcmd) | (cq_nz & s_wdat);
    wire       m_coinc  = s_wcmd & s_wdat & ~dq_nz & ~cq_nz;
    wire       m_lead   = s_wcmd & dq_nz;
    wire       m_lag    = s_wdat & cq_nz;
    wire       age1     = (age == 2'd1);
    wire [3:0] dq_sum   = {1'b0, dq} + {3'b000, s_wdat} - {3'b000, s_wcmd};
    wire [3:0] cq_sum   = {1'b0, cq} + {3'b000, s_wcmd} - {3'b000, s_wdat};
    wire       widle_hit = (widle == 5'd15) & ~s_wpres;      // nhịp rảnh thứ 16 liên tiếp

    // Giá trị nạp sẵn cho các biến tổ hợp (một khối always @* không chắc đã chạy ở thời điểm 0 của mô phỏng): đúng với trạng thái rảnh.
    /* verilator lint_off PROCASSINIT */
    reg [2:0] dq_n  = 3'd0;
    reg [2:0] cq_n  = 3'd0;
    reg [1:0] age_n = 2'd0;
    /* verilator lint_on PROCASSINIT */
    always @* begin
        dq_n = dq;
        cq_n = cq;
        if (dq_nz)      dq_n = (dq_sum > 4'd7) ? 3'd7 : dq_sum[2:0];
        else if (cq_nz) cq_n = (cq_sum > 4'd7) ? 3'd7 : cq_sum[2:0];
        else if (s_wcmd & ~s_wdat) cq_n = 3'd1;
        else if (s_wdat & ~s_wcmd) dq_n = 3'd1;

        if (!dq_nz && !cq_nz)  age_n = (s_wcmd ^ s_wdat) ? 2'd1 : 2'd0;     // một phần tử mới: nhịp sau nó đã một nhịp tuổi
        else if (pop)          age_n = ((dq_nz && dq == 3'd1) || (cq_nz && cq == 3'd1)) ? 2'd1 : 2'd2;
        else                   age_n = (age == 2'd3) ? 2'd3 : age + 2'd1;
    end

    always @(posedge clk) begin
        if (s_wpres)                   widle <= 5'd0;
        else if (widle != 5'd16)       widle <= widle + 5'd1;
        if (widle_hit) begin
            dq  <= 3'd0;
            cq  <= 3'd0;
            age <= 2'd0;
        end else begin
            dq  <= dq_n;
            cq  <= cq_n;
            age <= age_n;
        end
    end

    // ------------------------------------------------------------------ lệnh đọc đang chờ và phép đo độ trễ đọc (theo dõi, luôn chạy)
    /* verilator lint_off PROCASSINIT */
    reg [7:0]  rd_out  = 8'd0;
    reg        lat_act = 1'b0;
    reg [15:0] lat_t   = 16'd0;
    reg [9:0]  ridle   = 10'd0;
    /* verilator lint_on PROCASSINIT */

    // Số lệnh đang chờ sau khi trừ dữ liệu trả về của nhịp này = rd_out - (s_rv & rd_out != 0). Viết theo dạng song song (rd_zero chỉ là
    // bộ chọn cuối, không nằm nối tiếp sau bộ cộng) để vòng phản hồi rd_out ngắn: dữ liệu trả về khi không có lệnh nào đang chờ bị bỏ qua.
    wire       rd_zero    = (rd_out == 8'd0);
    wire       eff_zero   = rd_zero | ((rd_out == 8'd1) & s_rv);  // không còn lệnh đọc nào đang chờ sau nhịp này
    wire       lat_done   = lat_act & s_rv;
    wire       lat_start  = s_rcmd & eff_zero & (~lat_act | s_rv);
    wire [8:0] rd_sum     = {1'b0, rd_out} + {8'd0, s_rcmd} - {8'd0, s_rv};     // chỉ dùng khi rd_out != 0 (kết quả không âm)
    wire       ridle_hit  = (ridle == 10'd1022) & ~s_rcmd & ~s_rv;

    always @(posedge clk) begin
        if (s_rcmd | s_rv)            ridle <= 10'd0;
        else if (ridle != 10'd1023)   ridle <= ridle + 10'd1;
        if (ridle_hit) begin
            rd_out  <= 8'd0;
            lat_act <= 1'b0;
        end else begin
            rd_out <= rd_zero ? {7'd0, s_rcmd} : (rd_sum[8] ? 8'hFF : rd_sum[7:0]);
            if (lat_start) begin
                lat_act <= 1'b1;
                lat_t   <= 16'd1;
            end else if (lat_act) begin
                if (s_rv)                  lat_act <= 1'b0;
                else if (lat_t != 16'hFFFF) lat_t  <= lat_t + 16'd1;
            end
        end
    end

    // ------------------------------------------------------------------ cờ, bộ đếm, thống kê (ghi nhận khi en = 1)
    /* verilator lint_off PROCASSINIT */
    reg [5:0]  flags_r   = 6'd0;
    reg [2:0]  obs_r     = 3'd0;
    reg [31:0] sk_lead   = 32'd0;
    reg [31:0] sk_coinc  = 32'd0;
    reg [31:0] sk_lag    = 32'd0;
    reg [31:0] sk_other  = 32'd0;
    reg [15:0] lmin_r    = 16'hFFFF;
    reg [15:0] lmax_r    = 16'd0;
    reg [31:0] lsum_r    = 32'd0;
    reg [31:0] lcnt_r    = 32'd0;
    /* verilator lint_on PROCASSINIT */

    function [31:0] sinc(input [31:0] v);
        sinc = (v == 32'hFFFF_FFFF) ? v : v + 32'd1;
    endfunction

    wire [32:0] lsum_n   = {1'b0, lsum_r} + {17'd0, lat_t};
    wire        lat_full = (lcnt_r == 32'hFFFF_FFFF) | lsum_n[32];
    wire [5:0]  f_ev     = {s_rcmd & dq_nz, s_e_wend, s_e_mask, s_e_rng, s_e_al, s_e_cmd};

    always @(posedge clk) begin
        if (clr_stat) begin
            flags_r  <= 6'd0;
            obs_r    <= 3'd0;
            sk_lead  <= 32'd0;
            sk_coinc <= 32'd0;
            sk_lag   <= 32'd0;
            sk_other <= 32'd0;
            lmin_r   <= 16'hFFFF;
            lmax_r   <= 16'd0;
            lsum_r   <= 32'd0;
            lcnt_r   <= 32'd0;
        end else if (en) begin
            flags_r <= flags_r | f_ev;
            if (s_e_rend)                  obs_r[0] <= 1'b1;
            if (s_rv & rd_zero)            obs_r[1] <= 1'b1;
            if (m_coinc)                   sk_coinc <= sinc(sk_coinc);
            if (m_lead & age1)             sk_lead  <= sinc(sk_lead);
            if (m_lag & age1)              sk_lag   <= sinc(sk_lag);
            if ((m_lead | m_lag) & ~age1)  sk_other <= sinc(sk_other);
            if (lat_done) begin
                if (lat_full) begin
                    obs_r[2] <= 1'b1;
                end else begin
                    lcnt_r <= lcnt_r + 32'd1;
                    lsum_r <= lsum_n[31:0];
                    if (lat_t < lmin_r) lmin_r <= lat_t;
                    if (lat_t > lmax_r) lmax_r <= lat_t;
                end
            end
        end
    end

    // ------------------------------------------------------------------ cửa sổ lệnh (2^WIN_LOG2 chu kỳ ghi nhận)
    /* verilator lint_off PROCASSINIT */
    reg [WIN_LOG2-1:0] win_t    = {WIN_LOG2{1'b0}};
    reg [WIN_LOG2:0]   rd_run   = {(WIN_LOG2+1){1'b0}};
    reg [WIN_LOG2:0]   wr_run   = {(WIN_LOG2+1){1'b0}};
    reg [31:0]         win_rd_r = 32'd0;
    reg [31:0]         win_wr_r = 32'd0;
    reg [15:0]         win_cnt_r = 16'd0;
    /* verilator lint_on PROCASSINIT */

    generate
        if (0 && WIN_LOG2 >= 25 && WIN_LOG2 <= 30) begin : g_seg_cnt
            localparam integer WT_HI_W = WIN_LOG2 - 16;
            localparam integer RD_HI_W = WIN_LOG2 - 15;
            /* verilator lint_off PROCASSINIT */
            reg wt_end_q = 1'b0;
            reg wt_c16_q = 1'b0;
            reg rd_c16_q = 1'b0;
            reg wr_c16_q = 1'b0;
            /* verilator lint_on PROCASSINIT */

            wire [15:0] rd_lo = rd_run[15:0] + {15'd0, s_rcmd};
            wire [RD_HI_W-1:0] rd_hi = rd_run[WIN_LOG2:16] + {{(RD_HI_W-1){1'b0}}, rd_c16_q & s_rcmd};
            wire [WIN_LOG2:0] rd_tot = {rd_hi, rd_lo};

            wire [15:0] wr_lo = wr_run[15:0] + {15'd0, s_wcmd};
            wire [RD_HI_W-1:0] wr_hi = wr_run[WIN_LOG2:16] + {{(RD_HI_W-1){1'b0}}, wr_c16_q & s_wcmd};
            wire [WIN_LOG2:0] wr_tot = {wr_hi, wr_lo};

            wire [15:0] wt_lo = win_t[15:0] + 16'd1;
            wire [WT_HI_W-1:0] wt_hi = win_t[WIN_LOG2-1:16] + {{(WT_HI_W-1){1'b0}}, wt_c16_q};
            wire [WIN_LOG2-1:0] wt_nx = {wt_hi, wt_lo};

            always @(posedge clk) begin
                if (clr_win) begin
                    win_t     <= {WIN_LOG2{1'b0}};
                    wt_end_q  <= 1'b0;
                    wt_c16_q  <= 1'b0;
                    rd_run    <= {(WIN_LOG2+1){1'b0}};
                    wr_run    <= {(WIN_LOG2+1){1'b0}};
                    rd_c16_q  <= 1'b0;
                    wr_c16_q  <= 1'b0;
                    win_rd_r  <= 32'd0;
                    win_wr_r  <= 32'd0;
                    win_cnt_r <= 16'd0;
                end else if (en) begin
                    if (wt_end_q) begin
                        win_rd_r  <= {{(31-WIN_LOG2){1'b0}}, rd_tot};
                        win_wr_r  <= {{(31-WIN_LOG2){1'b0}}, wr_tot};
                        win_cnt_r <= win_cnt_r + 16'd1;
                        rd_run    <= {(WIN_LOG2+1){1'b0}};
                        wr_run    <= {(WIN_LOG2+1){1'b0}};
                        rd_c16_q  <= 1'b0;
                        wr_c16_q  <= 1'b0;
                        win_t     <= {WIN_LOG2{1'b0}};
                        wt_end_q  <= 1'b0;
                        wt_c16_q  <= 1'b0;
                    end else begin
                        rd_run    <= rd_tot;
                        wr_run    <= wr_tot;
                        rd_c16_q  <= (&rd_lo);
                        wr_c16_q  <= (&wr_lo);
                        win_t     <= wt_nx;
                        wt_c16_q  <= (&wt_lo);
                        wt_end_q  <= (&wt_lo) & (&wt_hi);
                    end
                end
            end
        end else begin : g_plain_cnt
            wire [WIN_LOG2:0] rd_tot = rd_run + {{WIN_LOG2{1'b0}}, s_rcmd};
            wire [WIN_LOG2:0] wr_tot = wr_run + {{WIN_LOG2{1'b0}}, s_wcmd};

            always @(posedge clk) begin
                if (clr_win) begin
                    win_t     <= {WIN_LOG2{1'b0}};
                    rd_run    <= {(WIN_LOG2+1){1'b0}};
                    wr_run    <= {(WIN_LOG2+1){1'b0}};
                    win_rd_r  <= 32'd0;
                    win_wr_r  <= 32'd0;
                    win_cnt_r <= 16'd0;
                end else if (en) begin
                    if (&win_t) begin
                        win_rd_r  <= {{(31-WIN_LOG2){1'b0}}, rd_tot};
                        win_wr_r  <= {{(31-WIN_LOG2){1'b0}}, wr_tot};
                        win_cnt_r <= win_cnt_r + 16'd1;
                        rd_run    <= {(WIN_LOG2+1){1'b0}};
                        wr_run    <= {(WIN_LOG2+1){1'b0}};
                        win_t     <= {WIN_LOG2{1'b0}};
                    end else begin
                        rd_run <= rd_tot;
                        wr_run <= wr_tot;
                        win_t  <= win_t + {{(WIN_LOG2-1){1'b0}}, 1'b1};
                    end
                end
            end
        end
    endgenerate

    assign flags      = flags_r;
    assign obs        = obs_r;
    assign skew_lead  = sk_lead;
    assign skew_coinc = sk_coinc;
    assign skew_lag   = sk_lag;
    assign skew_other = sk_other;
    assign lat_min    = lmin_r;
    assign lat_max    = lmax_r;
    assign lat_sum    = lsum_r;
    assign lat_cnt    = lcnt_r;
    assign win_rd     = win_rd_r;
    assign win_wr     = win_wr_r;
    assign win_cnt    = win_cnt_r;
endmodule
/* verilator lint_on DECLFILENAME */
