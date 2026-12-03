# Đánh giá kỹ thuật và tiến độ EyeInTheSky ngày 27/11/2026

## Tóm tắt điều hành

- **P10 chưa đủ điều kiện nghiệm thu.** Ba kế hoạch ghi đóng **309/327 việc (94,5%)** tại mốc 23/11. Đến 27/11, **0/6 cổng sản phẩm** đủ điều kiện nghiệm thu. Thước đo quản trị ở mục 4.2 ghi nhận **11/24 mốc bằng chứng (khoảng 46%)**. [Kế hoạch][plans] · [Tiêu chí G1–Q1][gates] · [Kiểm đếm K20][log]
- **FPGA đã định tuyến được một bản P10.** EXP-3 sinh bitstream, nhưng engine đạt **36,934/50 MHz**, DDR UI **64,172/100 MHz**. Ngày 27/11, EXP-5 và EXP-6 còn **324** và **1.194** kết nối chưa định tuyến, còn EXP-7 syn3 mới có kết quả tổng hợp. [STA EXP-3][sta] · [K19][log]
- **Đóng timing 50 MHz vẫn chưa đủ cho 30 fps.** Riêng bộ tiền xử lý coarse tuần tự cần tối thiểu **34,4064 ms/khung** ở 50 MHz. Phép replay DDR 31,97 ms đo một phần khác của hệ thống. [FSM tiền xử lý][prefsm] · [Phạm vi replay][replay]
- **Firmware bỏ qua vi phạm ở đường chạy chính.** Track tạm có cờ hoạt động bằng 0 nên hàm luật trả về trước khi xét bốn vi phạm. Ca đối chứng nhận diện được trường hợp thiếu mũ khi gọi hàm luật trực tiếp, còn ứng dụng chỉ phát trạng thái. [Nơi tạo track][app] · [Điều kiện loại track][rules] · [Phép thử K15][log]
- **Nền kiểm chứng có giá trị, nhưng đã lệch phiên bản.** Kiểm lại được ICD 204/204 và trace firmware 1.319 check. Chỉ 26/55 tệp P10 khớp SHA đã chốt, hai ca formal không khởi tạo được, một runner báo thành công dù TB ghi 7 lỗi. [K04–K11, K18][log]
- **AI và ASIC có kết quả riêng.** AP50 xe INT8 khoảng 0,082, chuỗi plate+OCR đạt 76,8% trên tập công khai. Chưa có tập nghiệm thu độc lập cho bốn vi phạm. ASIC có GDS cho CSR và dot16, engine toàn phần mới tổng hợp với bộ nhớ giản lược. [AI][aitarget] · [ASIC][gds] · [Bộ nhớ ASIC][asicmem]
- **Ưu tiên đề nghị.** Chốt một phiên bản có thể tái lập, sửa runner và đường sự kiện trước. Song song, lập ngân sách từ camera tới kết quả, thử phương án tăng thông lượng PRE, và chuẩn bị tập đánh giá độc lập. Chỉ đưa ứng viên sang bàn đo khi đáp ứng các điều kiện ở mục 6. [Giới hạn vận hành][hard] · [Lộ trình](#hanh-dong)

## Mục lục

1. [Khảo sát, phạm vi và lịch sử](#khao-sat)
2. [Kiến trúc và các thành phần](#kien-truc)
3. [Đánh giá kỹ thuật](#danh-gia)
4. [Tiến độ, việc còn mở và cổng nghiệm thu](#tien-do)
5. [Điểm nghẽn và lựa chọn giải pháp](#diem-nghen)
6. [Kế hoạch hành động và tiêu chí bàn giao](#hanh-dong)
7. [Bằng chứng và cách đọc số liệu](#bang-chung)

<a id="khao-sat"></a>

## 1. Khảo sát, phạm vi và lịch sử

Đối tượng đánh giá là gói `SoC_Camera_AI` tại ngày 27/11/2026, gồm đặc tả v2.4, ba kế hoạch, kho AI, RTL và dự án Gowin, firmware, DV, nhánh OpenROAD, cấu hình harness, nhật ký và tài liệu trình bày. Đã kiểm kê cây tệp, đọc các đường xử lý và kiểm thử liên quan đến nghiệm thu, đối chiếu log gốc, thực hiện các phép kiểm phần mềm, mô phỏng và formal trong thư mục tạm. Số P&R, điện năng và coverage là kết quả lưu ở từng bản chạy. Không có phép đo board mới trong lần đánh giá này. Media, file nhị phân và mã IP hãng được xem theo vai trò, cấu hình hoặc manifest. [Mục lục hồ sơ][plans] · [Cấu hình harness][harness] · [Quy tắc dự án][hard] · [Nhật ký kiểm tra][log]

| Mốc | Bằng chứng và ý nghĩa |
|---|---|
| 17/10–08/11 | Kho tiền thân được chỉ rõ trong hồ sơ bàn giao và còn đọc được trên máy. Có **94 commit** đến HEAD `3aafb019`. Ví dụ, `9844da76` bổ sung hai ảnh V2 camera–DDR3–HDMI, `15acb038` bổ sung gói bàn giao phần mềm cho RTL và golden, `3aafb019` bổ sung demo INT8 trên host. [Provenance, dòng 1–4][prov] · [Git K01–K02][log] |
| 10–11/11 | Khi trích gói DV ngày 10/11, kho nguồn ghi 27 mục sửa và 22 mục chưa được Git theo dõi. Ngày 11/11 chốt đặc tả v2.4, quyết định D1–D5 và lưu báo cáo tiến độ. Gói hiện hành không có `.git`, kho tiền thân không khai báo remote. Không gán các thay đổi P10 sau mốc này cho commit của kho tiền thân. [Provenance][prov] · [Quyết định thiết kế][d1] · [Báo cáo 11/11][nov11] · [K01–K02][log] |
| 17–24/11 | Nhật ký ghi ngày 17/11 đã so bit-exact 9 job với 215 kết quả node. Ba kế hoạch chốt số việc ngày 23/11. Đến bộ W4G 24/11, dấu vân tay P10 đã giảm từ 55/55 xuống 33/55, golden bên ngoài không có tại đường dẫn cấu hình. [Nhật ký DV dòng 285][oldgold] · [Pin mốc 23][oldpins] · [Pin W4G][w4pins] · [Golden W4G][w4gold] |
| 25–27/11 | EXP-3 ngày 25/11 định tuyến hoàn tất nhưng vi phạm setup. Worklog RTL kết thúc ở EXP-4 còn 169 net. Log Gowin ngày 27/11 chứa EXP-5, EXP-6 và ba lượt tổng hợp EXP-7. Đánh giá timing dùng file STA sau định tuyến của từng lượt. [Worklog dòng 1560, 1592][rtlwork] · [EXP-4][exp4] · [K19][log] |

**Issue/TODO.** Sổ việc của kho nguồn ghi người phụ trách theo vai trò, các vấn đề quyền dữ liệu, tập độc lập, nhãn người và board. Với P10 hiện hành, nguồn theo dõi cụ thể nhất là mã việc trong ba kế hoạch, sổ yêu cầu thay đổi (CR) và worklog. Chưa xác định được tracker trực tuyến của bản giao, lịch cam kết, ngân sách, số người thực có hay lịch sử phê duyệt theo commit sau 08/11. Các vai trò và ước lượng ở mục 5–6 là đề xuất phân công. [Sổ việc kho tiền thân, dòng 7–17][issues] · [Sổ CR][cr] · [Các mục mở ở mục 4](#tien-do)

<a id="kien-truc"></a>

## 2. Kiến trúc và các thành phần

EyeInTheSky nhằm xử lý giao thông từ camera cố định. Sản phẩm đích nhận biết vượt đèn đỏ, ngược chiều, quá tốc độ và không đội mũ, liên kết xe–sự kiện–biển số, đếm xe theo làn và trình diễn đèn hai pha. Thiết bị đích là Tang Mega 138K Pro, FPGA Gowin GW5AST-138, CPU RISC-V AE350, DDR3 1 GiB và camera OV5640. Theo quyết định D4, kênh sự kiện là UART. SD, Ethernet và chân đèn vật lý đã được loại khỏi phạm vi demo. [Mục tiêu và board][product] · [Yêu cầu chất lượng][accept] · [D3–D5][d4]

| Thành phần | Đường chạy và ranh giới cần giữ |
|---|---|
| Thu hình và hiển thị | DVP 1280×720 RGB565 vào khối capture. Một nhánh qua video frame buffer và DDR3 tới DVI/HDMI 720p60. Nhánh AI ghi camera ring, rồi PRE đọc ảnh gốc qua DDR để đổi màu, resize và cắt ROI. 60 Hz hiển thị và 30 fps suy luận là hai đại lượng riêng. [Spec, dòng 520–523][board] · [Phân chia xử lý][split] |
| Engine FPGA | P10c nối đảo engine, khối tiền xử lý, cầu qua miền clock và bộ phân xử DDR. Engine 12 PE × SIMD16 thực hiện tối đa 192 MAC/chu kỳ. Chương trình điều khiển 84 node gồm coarse 47, helmet 13, plate 12, OCR 12. Đầu vào S8, head S32, nhánh LIF giữ trạng thái theo khung. D1 dùng neural 50 MHz, DDR UI 100 MHz, có FIFO giữa hai miền. [Top và cấu hình P10a/b/c][top] · [Đồ thị và tải tính][graphs] · [Engine RTL][engine] · [D1][d1] |
| Firmware và host | AE350 nhận bundle chương trình/record qua UART, kiểm tra, đưa engine lên, chạy PRE và job, đọc head, decode/NMS, tracker, luật và spool sự kiện. Host dùng để train, lượng tử hóa, xuất trọng số và làm oracle. Kịch bản test trace hiện có phát giao dịch từ chương trình chạy host sang RTL với CPU stub. [Boot target][main] · [FSM ứng dụng][frame] · [Runner trace][tracecode] |
| AI và dữ liệu | `AI/code` chứa train/eval và trình xuất handoff. `AI/configs` quy định metric và tiền xử lý. `weights`, `eval`, `logs`, `datasets` lưu trọng số, báo cáo, metadata và tham chiếu tới các gói dữ liệu ngoài cây. Bản thi đấu/demo và số liệu đánh giá nằm ở các nguồn khác nhau. [Danh mục AI][aiindex] · [Ngưỡng đánh giá][accept] · [Tình trạng dữ liệu][data] |
| DV và các ảnh FPGA | Thư viện RTL canonical, biến thể P10, test ở cấp module/engine/SoC, đối chiếu ICD ba phía, formal và coverage có các lối chạy riêng. File dự án Gowin dùng `src/build_src` cho V2B. P10 dùng `run_build_p10.sh`, closure nguồn và Tcl riêng. V2B chỉ có lát engine V0.9. [File dự án][gprj] · [V2B dòng 5–8][v2b] · [Runner P10][builder] · [Pin RTL][pincheck] |
| ASIC, công cụ và tài liệu | OpenROAD/ORFS, ASAP7, cấu hình riêng cho 5 tier. GDS gốc được lưu bên ngoài gói, kèm hash và ảnh xem trước trong gói. Hai thư mục harness quy định cách chạy, đặc tả và bảng truy vết nối yêu cầu tới RTL. Thư mục `quick/` chỉ có hiện vật biên dịch cục bộ, không cung cấp số nghiệm thu sản phẩm. [Cấu hình ASIC][asiccfg] · [GDS và vị trí lưu][gds] · [Bảng truy vết][traceability] |

<a id="danh-gia"></a>

## 3. Đánh giá kỹ thuật

| Khía cạnh | Điểm mạnh đã kiểm | Điểm yếu và hệ quả |
|---|---|---|
| Thiết kế và chất lượng mã RTL | Tách rõ SoC, engine, PRE, cầu clock và đường video. Canonical khớp 40/40 tệp và 8/8 pin số học. Bộ kiểm hợp đồng giao diện (ICD) đối chiếu đặc tả–RTL–firmware khớp 204/204. [Top][top] · [K04, K05][log] | 29/55 tệp được ghim của P10 đã đổi. Checker chỉ duyệt danh sách biến thể đã ghi. SHA của EXP-7 syn3 bao phủ report, log và danh sách đường dẫn, riêng nó chưa định danh nội dung mọi đầu vào. Khó nối một kết quả cũ tới đúng nguồn hiện tại. [Checker dòng 21–32][pincheck] · [SHA EXP-7][synsha] |
| Mã firmware và chức năng | Có FSM theo frame, driver riêng, tracker, parser và các kiểm ABI. Hai phép hiện hành ghi 93/93 ABI và 1.319 check replay trace, gồm 2 head record, 128 byte và CRC đúng. [K06, K18][log] · [Trace gốc][trace] | `app_rules` dựng track bằng 0 rồi gán lại ID và hộp, bỏ cờ active và thông tin liên kết. `eits_rules_eval` loại ngay track đó. ROI được giải mã nhưng hàm luật không lấy kết quả theo track. Test mock chỉ đòi có gói trạng thái, detection và job. [Ứng dụng dòng 349–385][app] · [Luật dòng 113–146][rules] · [Test dòng 545–547][apptest] · [Đối chứng K15][log] |
| Giao thức và bảo mật thiết bị | Boot kiểm kích thước, CRC và SHA-256. Dấu băm được so lại trên dữ liệu nhận, có phân biệt lỗi. [Boot dòng 198–213][bootsha] · [Xử lý START][bootstart] | Đường xuất sự kiện gọi callback với packet trực tiếp, callback target ghi từng byte ra console. Đường gọi này chưa triển khai lớp COBS(packet + CRC32), delimiter và ACK mà D4 yêu cầu. Boot lấy digest từ chính gói START. Chưa có bằng chứng về danh tính bên gửi trên đường này. Rủi ro về xác thực phụ thuộc vào quyền tiếp cận UART tại nơi dùng. [Đường gửi][app] · [Callback target][tx] · [Hợp đồng sự kiện][wire] · [START dòng 319–320][bootstart] |
| Kiểm chứng chức năng | Top P10 với mô hình IP chạy được 53 check, đủ 8 IRQ. Trace firmware qua RTL kiểm CRC. Có bằng chứng 720p riêng với 57.600 beat/khung, và W4G chạy hết 84 node. Lượt golden lịch sử đã đối chiếu dữ liệu theo node. [K17–K18][log] · [720p][cam720] · [FULL84][full84] · [Golden 17/11][oldgold] | Top 53 check dùng ảnh 64×16. FULL84 ở W4G chỉ ghi nhận hoàn tất. So golden trên bản hiện tại bị chặn. Hai ca formal DDR dừng ở bước tạo mô hình do harness dùng cổng `pop`, DUT hiện dùng `pop_q`. TB mean6 thiếu module P10. Runner traffic nhận mã 0 dù nội dung ghi 7 lỗi. Chưa thể quy các lỗi harness này cho logic DUT. [K07, K09–K11][log] · [Model top][toptb] · [Runner dòng 27–46][dvrun] · [Cổng formal][fml] · [Cổng DUT][fmlrtl] |
| Độ phủ test | W4G 24/11 ghi line **90,73%**, branch **89,07%**, toggle tín hiệu điều khiển **81,80%**, 51/51 user bin. Trên cây hiện tại, bảng module phân loại 92 mục, gồm 64 có coverage và 28 có miễn trừ. [Coverage W4G][cov] · [K08][log] | Báo cáo W4G có 1.801 mục miễn trừ toggle. Riêng camera capture chỉ 27/68 nhánh và 95/162 toggle. Script tính verdict cuối chỉ buộc ngưỡng line và toggle. User bin được in riêng. Chưa có coverage tương ứng cho toàn bộ thay đổi 27/11. [Chi tiết theo module][covcam] · [Mã chấm coverage][covpy] · [K04][log] |
| Hiệu năng và tài nguyên | EXP-3 route đủ và hold sạch, với 294/340 BSRAM, CLS 87%. Gowin ước tính 1,238 W cho lượt này. Replay DDR có mô hình tranh chấp video, camera, CPU và thống kê stall theo node. [EXP-3, dòng 1560][rtlwork] · [Báo cáo replay][replay] | Setup âm ở cả engine và UI. Công suất là ước tính công cụ. PRE tuần tự vượt ngân sách G2 ngay tại 50 MHz. Mô hình đọc head FW với cache nhưng còn ghi CHW ước tính S3 83,69 ms và G3 100,3 ms ở L=16. S4 33,33 ms/49,9 ms giả thiết streaming. Cấu hình target tắt streaming và sink hiện chỉ đếm/tìm cực đại. [STA][sta] · [PRE][prefsm] · [K12][log] · [Cấu hình target][streamoff] · [Sink][sink] |
| Chất lượng AI, dữ liệu và quyền sử dụng | Có báo cáo INT8 theo task, tách public test khỏi internal dev, có ledger nguồn và checksum. Bundle đánh dấu rõ `production_export=false` và `CANDIDATE_UNQUALIFIED`. [Báo cáo AI][aitarget] · [Manifest][bundle] · [Ledger][ledger] | AP50 xe **0,08245** so với mục tiêu nội bộ 0,30. Helmet macro-F1 **0,682** so với 0,80, chỉ 25 mẫu no-helmet trong tập test. OCR một dòng **91,8%**, plate+OCR **76,8%** trên tập công khai. Bộ tiêu chí vẫn thiếu người đánh giá độc lập, hiệu chuẩn mét và lịch sử tín hiệu. SHA hai checkpoint OCR/plate cục bộ khác hai SHA dùng để xuất/đánh giá, chưa kết luận trọng số cho dự đoán khác nhau. [AP50 gốc][ap] · [Helmet/OCR][aitarget] · [Tiêu chí, dòng 23–26][accept] · [Pin OCR và plate][qhash] · [K13][log] |
| Tài liệu, môi trường và nợ kỹ thuật | Đặc tả có số phiên bản và quyết định phạm vi. Mỗi việc trong kế hoạch có mã để truy vết. Cả 8 PDF đặc tả và kế hoạch trong manifest đều khớp SHA. Có log gốc, sổ quyết định, hồ sơ phần cứng và mã nguồn checker. [K03][log] · [Quyết định][d1] · [Danh mục][plans] | README 23/11, worklog 25/11 và build 27/11 phản ánh ba thời điểm. Nightly đã chạy 14/15 ở mốc cũ. Kế hoạch vẫn để mở lịch CI. Script build xét mã thoát và sự hiện diện của bitstream, kết thúc 0 cả khi thiếu ảnh. Script chưa buộc STA đạt ngưỡng trước khi báo hoàn tất. Dùng lại stamp có thể ghi đè bộ hồ sơ. Script eval AI phụ thuộc đường dẫn tuyệt đối và không gom mã lỗi từng job nền. [K19][log] · [VR-02][dvopen] · [Build, dòng 104–134][buildend] · [Eval, dòng 4–23][evalsh] |

**Cách xác định nguyên nhân G2.** Với một PRE duy nhất trên `neural_clk`, vòng ứng dụng cần chạy PRE coarse trước khi đưa job coarse vào engine. Mỗi pixel của tensor 640×384 qua 2 nhịp trích mẫu, 4 nhịp tích lũy và ít nhất 1 nhịp kết quả. Pixel đệm cũng đi vào trạng thái trích mẫu. Với FSM và cấu hình D1 đang đọc, chỉ ba phần này đã cần **640 × 384 × 7 = 1.720.320 chu kỳ**, tức **34,4064 ms ở 50 MHz**. Chưa tính thiết lập, đọc nguồn, chờ hay ghi DDR. Worklog từng ghi **3.655.587 chu kỳ** cho ca coarse của PRE. Phép tính này cho thấy cần thay đổi thông lượng ngay cả khi timing đạt D1. [Kích thước TB][pretb] · [Đường pixel đệm][prepad] · [FSM dòng 1341–1420][prefsm] · [Miền clock][preclock] · [Thứ tự công việc][frame] · [Số chu kỳ lịch sử][precycles]

**Phạm vi của phép đo 31,97 ms.** Replay của bốn mô hình dùng engine giả lập thời gian tính bằng khoảng cách giữa các yêu cầu, với clock giả định neural 50 MHz, UI 100 MHz, độ trễ đọc L=16 và tải video danh nghĩa. Chính báo cáo chưa gồm thời gian AE350 đọc head, decode/NMS/tracker. Một phép so golden riêng ghi 3.389.231 chu kỳ mô phỏng ở job coarse cold. Khác đầu đo và tải, nên không cộng, trừ hoặc dùng hai số này thay cho thời gian EOF tới sự kiện theo frame. [Mô hình testbench][openloop] · [Báo cáo, dòng 11–20 và 44–46][replay] · [Job golden][oldgold]

<a id="tien-do"></a>

## 4. Tiến độ, việc còn mở và cổng nghiệm thu

### 4.1 Bảng tóm tắt theo hạng mục

| Hạng mục | Đã hoàn thành hoặc đã có hiện vật | Đang làm, chưa làm hoặc ngoài phạm vi | Tỷ lệ có thể kiểm đếm |
|---|---|---|---:|
| Đặc tả và kế hoạch | Một đặc tả v2.4 và ba kế hoạch hiện hành, có bản đối chiếu PDF | Chưa đồng bộ trạng thái tháng 11 sau EXP-4 tới EXP-7 | **4/4 bộ văn bản có bản hiện hành, 100%** [Danh mục][plans] · [K03, K19][log] |
| RTL FPGA | Thư viện canonical, engine/top P10, tích hợp capture/DDR/IRQ và báo cáo các lượt P&R | Đang tối ưu diện tích/timing. Mở P8-10b, P12-10, P11-09, P11-10. P11-11 chờ board. P6-06b chỉ cần nếu dùng cụm mean96. P13-10 ngoài D4 | **114/121 = 94,2%** theo checklist 23/11 [Kết luận RTL, dòng 2290][rtlplan] |
| Kiểm chứng | Unit, oracle, trace, mô hình IP, coverage, hạ tầng formal đã có | Mở VM-09, VR-02/03/04/05, VD-04, VL-05, VC-06b. Cần mở lại bằng chứng cho formal DDR, pin và golden trên ứng viên mới | **148/156 = 94,9%** theo checklist. 28/92 mục module có miễn trừ [Kế hoạch DV][dvplan] · [K04, K07–K11][log] |
| Firmware | Có ảnh AE350 P10, runtime, ABI và test host/trace | F5-04 bring-up, F5-05 soak chưa làm. F2-07b ngoài D4. Lỗi luật và đường UART là việc cần đưa thêm vào backlog | **47/50 = 94,0%** theo checklist [Kế hoạch FW, dòng 181][fwplan] · [K06, K15, K18][log] |
| AI | Đủ bốn graph và trọng số ứng viên cho thực nghiệm | Đang ở mức phát triển. Còn đánh giá độc lập, cải thiện coarse, lớp không mũ, OCR biển Việt Nam và liên kết sự kiện | **4/4 = 100%** có model ứng viên. **0/4 = 0%** được xác nhận cho sản phẩm trong hồ sơ [Đồ thị][graphs] · [Manifest][bundle] · [Việc còn thiếu][aiopen] |
| FPGA vật lý và board | V2B có ảnh và hồ sơ timing. P10 EXP-3 có log sinh bitstream | P10 chưa đạt D1/G1. Chưa thấy biên bản nghiệm thu G5 bằng ứng viên P10 | **0/2 mốc D1 và G1**. **0/1** lượt soak P10 đủ điều kiện được nghiệm thu [Build V2B][v2b] · [K19][log] · [Kế hoạch FW][fwplan] |
| ASIC nghiên cứu | Hai tier CSR/dot16 có GDS được kiểm lại SHA | Numeric dừng route vì thiếu `5_1_grt.sdc`. Source dừng ở floorplan. Engine dừng ở synth. Chưa có signoff SoC ASIC | **2/5 = 40%** số tier có GDS. Đóng các tier có độ khó rất khác nhau [GDS, dòng 10–23 và 46–54][gds] · [K14][log] |
| **Tổng ba kế hoạch** | **309 dòng ghi xong** | **18 dòng để mở** ở mốc chốt. Giữ nguyên mẫu số lịch sử gồm mục tùy chọn và mục ngoài D4, không thêm lỗi mới vào tử số | **309/327 = 94,5%** [Đếm từ từng dòng nguồn LaTeX, K20][log] |

### 4.2 Mức hoàn thành của sản phẩm

**Ước tính quản trị cho toàn sản phẩm EITS là khoảng 46% theo mức trưởng thành bằng chứng.** Mỗi cổng có bốn mốc bằng điểm nhau. Mốc 1 yêu cầu tiêu chí định lượng. Mốc 2 cần một thử nghiệm chuyên biệt trên ít nhất một thành phần liên quan. Mốc 3 cần kết quả đo đủ phạm vi của cổng trên đúng ứng viên, cấu hình và tải đích. Mốc 4 cần bộ kết quả đạt ngưỡng và được nghiệm thu. Có 11/24 mốc có bằng chứng. Trọng số này là giả định quản trị vì thiếu dự toán công sức được phê duyệt. Tỷ lệ cổng đã có bằng chứng nghiệm thu là **0/6 = 0%**. ASIC là nhánh khả thi riêng, được tính ở bảng 4.1 vì đặc tả G1–G5/Q1 chốt sản phẩm FPGA. [Tiêu chí gốc][gates] · [D1–D5][d1] · [Các tier ASIC][gds]

| Cổng | Điều kiện nghiệm thu | Đến 27/11 | Mức trưởng thành |
|---|---|---|---:|
| G1 | Route toàn chip, đạt setup/hold 100 MHz. Mốc trung gian D1 yêu cầu engine 50 MHz, DDR UI 100 MHz và các clock khác đạt ràng buộc | EXP-3 có route/STA cho D1, còn 9.254 endpoint setup vi phạm ở neural và 1.473 ở UI. EXP-7 syn3 chưa có kết quả route trong gói. [STA, dòng 109–151][sta] · [K19][log] | 2/4 · **50%**, đang làm |
| G2 | Xử lý **mọi** khung camera 30 fps | Có test capture và replay DDR. PRE hiện hành đã vượt ngân sách 33,33 ms khi xét riêng ở 50 MHz. Thiếu chuỗi frame vào/ra liên tục có số đếm drop và deadline ở điều kiện đích. [PRE][prefsm] · [Replay][replay] · [720p][cam720] | 2/4 · **50%**, đang làm |
| G3 | Từ EOF tới kết quả xe **cùng frame** ≤100 ms | Có mô hình head và trace giao dịch. Chưa có phép đo EOF→kết quả ghép frame ở P10 đầy đủ. Mô hình S3 và S4 cho hai kết luận khác nhau quanh ngưỡng. [K12, K18][log] · [Cấu hình giao][streamoff] | 2/4 · **50%**, chưa đo toàn tuyến |
| G4 | F1 độc lập ≥0,75 cho **từng** vi phạm và chuỗi xe–sự kiện–biển | Có metric model và đối chứng hàm luật. Còn lỗi đường phát vi phạm và thiếu người đánh giá/tập độc lập. [K15][log] · [Tiêu chí AI][accept] | 2/4 · **50%**, đang làm |
| G5 | Soak hỗn hợp trên board ≥3.600 giây | Có tiêu chí. Chưa có lượt soak P10 hợp lệ trong hồ sơ. Cần ứng viên đạt điều kiện thử, bàn đo và chỉ thị board. [Đặc tả dòng 927–930][boardauth] · [F5-04/05][fwplan] | 1/4 · **25%**, bị chặn |
| Q1 | Plate exact ≥90%, đếm WAPE ≤5%, tốc độ MAE ≤3 và P95 ≤5 km/h. Đèn hai pha đúng thời lượng, fairness ≤40 s, 0 xung đột/vi phạm clearance | Có số đo OCR/thành phần và TB đèn. Thiếu biên bản đủ các metric trên tập mục tiêu. TB traffic hiện ghi 7 lỗi cần phân loại. [Tiêu chí Q1][gates] · [AI][aitarget] · [K09][log] | 2/4 · **50%**, đang làm |

Như vậy phần **đã xong** tập trung ở hợp đồng, code và phép thử ở cấp thành phần. Phần **đang làm** nằm ở tích hợp, sửa sai lệch và cải thiện chỉ số. Phần **chưa làm hoặc chưa chứng minh** gồm kiểm lại golden trên cây hiện tại, benchmark toàn tuyến, bộ đo G4/Q1 độc lập, board/soak và signoff ASIC. Quyết định điều độ nên dùng danh sách phụ thuộc dưới đây. Không thể suy số tuần còn lại từ 18 dòng checklist mở. [K04–K19][log] · [Mục mở RTL][rtlplan] · [Mục mở DV][dvopen] · [Hồ sơ ASIC][gds]

<a id="diem-nghen"></a>

## 5. Điểm nghẽn và lựa chọn giải pháp

Các con số dưới đây là **ước lượng để chọn cách làm**, tính bằng ngày công (NC) của kỹ sư hoặc người gán nhãn. Chi phí nêu theo công, thiết bị, lưu trữ hoặc giờ máy phải dùng. Chưa có đơn giá, số nhân sự, lịch cấp board, quyền tải dữ liệu và báo giá EDA để quy thành tiền hay ngày bàn giao. Những việc dùng chung phép đo hoặc dữ liệu có thể trùng công. Không cộng trực tiếp các khoảng ước lượng trong bảng.

| Mã, ảnh hưởng và hạng mục bị chặn | Nguyên nhân có bằng chứng | Phương án và khuyến nghị |
|---|---|---|
| **B1 · Cao** — định danh phiên bản, release, truy vết lỗi | Gói P10 không có lịch sử Git riêng tại gốc, pin 26/55, danh sách build băm đường dẫn, tài liệu và hiện vật chốt khác ngày. Runner cho phép dùng lại stamp. Makefile ASIC dùng thư mục log cố định. [K01, K04, K19][log] · [SHA EXP-7][synsha] · [Build][buildend] · [Đích log ASIC][asiclogs] | **A, chọn (2–4 NC)** — lập baseline riêng cho bản đang giao, duyệt 29 chênh lệch, lưu SHA nội dung RTL/IP/SDC/CST/FW/model và bản công cụ, tạo thư mục run duy nhất. Tốn duyệt ban đầu, đổi lại truy được từng kết quả. **B (1–2 NC)** — quay lại bản chốt cũ trong checkout riêng để đối chiếu nhanh, vẫn phải tích hợp lại tối ưu mới. Chọn A để giữ được cả tiến triển lẫn mốc đối chứng. |
| **B2 · Cao** — phán quyết DV, coverage, ký release | Runner traffic bỏ qua verdict trong stdout. Mean6 thiếu đúng module. Formal còn hợp đồng cũ. User bin chưa là điều kiện mã thoát. Nightly chưa có lịch ghi trong plan. [K09–K11][log] · [Runner][dvrun] · [Coverage][covpy] · [VR-02][dvopen] | **A, chọn (2–5 NC, dùng runner hiện có)** — lỗi khi thiếu verdict hoặc TB ghi lỗi. Sửa filelist và harness theo giao diện đã duyệt, phân loại 7 lỗi đèn, thêm ca cố ý làm hỏng để thử chính runner, đưa gate bắt buộc vào CI. Bổ sung bin/nhánh trọng yếu của camera. **B (5–10 NC)** — thay toàn bộ bộ điều phối bằng một runner dùng chung. Bảo trì về lâu dài dễ hơn nhưng phải kiểm tương đương các lane cũ. Chọn A vì sửa được điểm trả kết quả sai trước lần thử kế tiếp. |
| **B3 · Cao** — golden, tái xuất model và hồi quy số học | D2 yêu cầu bộ 403 tệp ngoài gói. Thư mục cấu hình thiếu, có manifest và bản lưu kết quả cũ. Hai checkpoint OCR/plate khác SHA kỳ vọng. Script eval tham chiếu môi trường và dataset đã di chuyển. [K07, K13][log] · [D2][d1] · [Pin checkpoint][qhash] · [Eval][evalsh] | **A, chọn (2–4 NC nếu có bản lưu)** — tìm snapshot đúng theo SHA, phục hồi chỉ đọc, kiểm đủ 403 tệp, pin môi trường/CLI và đối chiếu node, tensor, head. Phục hồi checkpoint hoặc ghi thành phiên bản riêng. Cần quyền truy cập kho dữ liệu. **B (5–12 NC)** — tái sinh từ pipeline khóa phiên bản rồi đối chiếu độc lập với manifest. Tốn compute và có rủi ro lấy cùng lỗi phần mềm làm chuẩn. Chọn A trước. Nếu không khớp, B chỉ mở lại D2 sau khi chuẩn tham chiếu được duyệt. |
| **B4 · Cao** — D1/G1, P11-09, VM-09 và board | EXP-3 chậm ở hai miền. Hai đường điển hình có khoảng 79,9% và 82,8% độ trễ do dây. CLS và BSRAM đều khoảng 87%. Sửa cục bộ EXP-4/5/6 lại không route đủ. [STA DDR][delayddr] · [STA neural][delayneural] · [Worklog][rtlwork] · [K19][log] | **A, chọn (5–10 NC cho một vòng có giới hạn)** — bắt đầu từ EXP-3, tách từng thay đổi fanout/placement quanh guard→RAM và VFB→monitor, chạy A/B cùng constraint, kiểm DV và STA mọi miền. Giữ chức năng, cần giờ máy và có thể vẫn thiếu slack. **B (2–4 NC + nhiều giờ máy)** — thử floorplan/seed hoặc phiên bản công cụ với cùng netlist, ít đổi RTL nhưng khó dự báo với hàng nghìn endpoint. **C (10–25 NC + board/IP nếu cần)** — đổi phân vùng hoặc FPGA lớn hơn, thêm dư địa nhưng đổi nền triển khai. Chọn A để biết thay đổi nào cải thiện hậu định tuyến trước khi quyết định B/C. |
| **B5 · Cao** — thông lượng camera→kết quả, G2/G3 | PRE nối tiếp theo pixel, firmware đợi PRE rồi mới chạy engine. CPU đọc/ghi head lớn. Bật streaming hiện chỉ kích hoạt sink thống kê. Replay dùng khoảng compute mô hình hóa. [PRE][prefsm] · [Thứ tự chạy][frame] · [K12][log] · [Sink][sink] · [Replay open-loop][openloop] | **A, chọn (2–4 NC đo + 8–20 NC thử cải tiến)** — gắn mốc EOF/PRE/job/head/decode, pipeline PRE giữ toán học bit-exact. Thử decode streaming thật và kiểm ROI/backpressure. Đo/so từng bước, đánh đổi thêm thanh ghi và DV. **B (6–15 NC)** — nhân bản PRE/đệm nhiều khung, có thể tăng throughput nhưng thêm BSRAM, logic và tranh chấp DDR. **C (2–5 NC đặc tả lại)** — giảm fps hoặc suy luận giãn khung cho demo, dễ trình diễn, cần chủ dự án đổi mục tiêu G2. Chọn A vì có cận dưới cụ thể và vẫn giữ tiêu chí mọi khung. |
| **B6 · Cao** — G4, Q1 và đường UART demo | Lớp tích hợp bỏ track thật, hiệu chuẩn tốc độ bằng 0, thiếu trạng thái đèn/hướng và liên kết theo đối tượng. ROI lấy detection đầu danh sách. Packet sự kiện đi thẳng ra console. Hợp đồng còn yêu cầu firmware cấp nhu cầu đèn và đọc trạng thái. [Luật][rules] · [Ứng dụng][app] · [Chọn ROI][roi] · [TX][tx] · [Giao diện đèn][trafficfw] | **A, chọn (5–10 NC)** — nối track đang hoạt động với ROI mũ/biển, hình học và lịch sử tín hiệu. Đưa sự kiện qua codec UART/ACK, kiểm luồng nhiều xe, bốn sự kiện dương và bộ âm, lặp ACK, ID và biển ghép sai. Dùng lại lõi tracker/luật, đòi phối hợp FW–AI. **B (1–2 NC)** — thu hẹp demo còn status hoặc phát sự kiện từ host. Trình diễn sớm nhưng không đạt G4 trên AE350. Chọn A vì sửa đúng đường target mà phép thử đối chứng đã xác định. |
| **B7 · Cao** — dữ liệu nghiệm thu, G4/Q1 | Thiếu người đánh giá độc lập, lịch sử đèn có thẩm quyền và hiệu chuẩn tốc độ. Chưa có bằng chứng tập nghiệm thu đã được tách theo địa điểm/phiên. Cần nhãn người theo sự kiện. Dữ liệu demo có thể trùng dữ liệu nội bộ. [Ngưỡng và khoảng trống][accept] · [Sổ việc nguồn][issues] · [Giới hạn tập dev][aitarget] | **A, chọn (10–25 NC, cần đơn vị dữ liệu và hai người kiểm nhãn)** — khóa protocol, lấy clip Việt Nam khác site/time, ghi đèn và chuẩn tốc độ, niêm phong test, adjudicate bất đồng. Tốn nhãn/quyền thu nhưng đủ kiểm bốn vi phạm và liên kết. **B (2–5 NC)** — dùng public holdout, gắn nhãn bổ sung một tập nhỏ để sàng lọc sớm. Rẻ và có thể thiếu speed/light/biển đúng miền. Chọn A cho nghiệm thu, dùng B cho phát triển trước khi mở tập niêm phong. |
| **B8 · Cao** — độ chính xác của ứng viên AI | Coarse dưới mục tiêu. Nhãn rider/head một phần suy diễn, lớp không mũ thưa, tập helmet không có mẫu unverifiable, OCR một dòng gặp biển hai dòng. Chưa đủ dữ liệu để quy mọi sai số cho một nguyên nhân. [Kết quả và giới hạn AI][aitarget] · [AP50][ap] | **A, chọn (8–15 NC + huấn luyện)** — bổ sung mẫu lỗi khó và nhãn thật, tách dòng biển, tinh chỉnh/lượng tử hóa trong ngân sách hiện có. So FP32/INT8, tái xuất và chạy D2. Phụ thuộc dữ liệu, tiết kiệm chi phí đổi RTL. **B (2–4 NC)** — chỉnh ngưỡng/NMS/tracker với split dev. Rẻ nhưng khó lấy lại detection bị bỏ lỡ. **C (20–40 NC + compute/DV/PPA)** — đổi backbone hoặc tăng dung lượng, có thể cải thiện recall nhưng phải ước tính lại bộ nhớ và timing. Chọn A trước khi mở thay đổi kiến trúc, nếu đổi bộ SHA đã chốt thì phải phê duyệt thay đổi D5 và đo lại các cổng bị ảnh hưởng. |
| **B9 · Cao** — bring-up, phép đo board, G5 | Chưa có nghiệm thu trên board. Cần đúng revision, pin/UART/PMOD, xác nhận timing DVP. SDC dùng tCO tạm. Có sơ đồ, chưa có đo tải thực, nhiệt/nguồn, calibration DDR và soak. D4 loại chân đèn thật. [Ghi chú board][schem] · [SDC dòng 68–75][sdc] · [Chỉ thị board][boardauth] | **A, chọn (2–4 NC chuẩn bị + 1–3 NC ca lab khi được phép)** — đặt board/nhân sự, xác minh pin và cấu hình, chuẩn bị log/bộ đếm. Sau D1 và phê duyệt, boot→DDR→camera/HDMI→inference→soak. Được số thực, phụ thuộc thiết bị và ứng viên. **B (3–6 NC)** — mở rộng mô hình IP và test lỗi calibration/reset trong lúc chờ, giảm rủi ro tại lab nhưng không đóng G5. Chọn A cho nghiệm thu, B làm song song nếu phải chờ thiết bị. |
| **B10 · Trung bình cho demo có kiểm soát, cao nếu phát hành dữ liệu/thiết bị** — bảo mật và khả năng phục hồi | UART boot kiểm hash do START cung cấp. Ledger mới ghi quyền do nhà xuất bản khai báo. Manifest có cả video đường phố gốc. Script dọn cục bộ đối chiếu tên và kích thước trên Drive trước khi xóa khi có cờ xác nhận. Chưa có bằng chứng rò rỉ. Quyền truy cập thực, thời hạn lưu và chữ ký nhà phát hành chưa được xác minh. [Boot][bootstart] · [Ledger][ledger] · [Danh mục video][rawvid] · [Kiểm tra trước dọn][cleanup] | **A, chọn cho demo (2–5 NC + lưu hai bản)** — giới hạn người/cổng nạp, pin digest ứng viên từ nguồn độc lập, lập hồ sơ quyền và người truy cập, ẩn danh bản chia sẻ, thử khôi phục và so SHA trước khi dọn. Vừa phạm vi lab nhưng cần kỷ luật vận hành. **B (5–12 NC + quản lý khóa/kho)** — manifest ký số, quy trình xoay khóa, kho riêng có version/retention và nhật ký truy cập. Vững hơn nếu đưa ra hiện trường, tăng công vận hành. Chọn A cho mốc demo. Chuyển B thành điều kiện phát hành nếu phạm vi truy cập mở rộng. |
| **B11 · Cao cho ASIC toàn phần, thấp đối với demo FPGA** — khả năng chế tạo | Ba tier chưa có GDS, có phụ thuộc SDC cũ. Corner BC/FF 0,77 V, 25 °C. KLayout hiện có không chạy được deck XML theo báo cáo. Tier engine thu nhỏ RAM, tắt LEC/equivalence. Thiếu macro SRAM và bộ bằng chứng physical signoff đầy đủ. [Tier][gds] · [Cấu hình RAM/LEC][asicmem] · [Giới hạn DRC, corner][asicsign] | **A, chọn cho mốc hiện tại (1–3 NC)** — khóa bằng chứng khả thi cho hai block và tách ngân sách ASIC khỏi đường găng FPGA. Ít công, chưa chuyển sang chế tạo. **B (5–15 NC cho numeric/tooling)** — dựng lại numeric trong thư mục sạch, dùng runner/deck DRC phù hợp, kiểm LVS và nhiều corner trên block. Phát hiện lỗi vật lý, vẫn thiếu SRAM engine. **C** mở chương trình ASIC đầy đủ với macro, PDK mục tiêu, LEC/DFT, MCMM và kiểm tra ký duyệt. Cần dự toán riêng sau khi có PDK, thư viện và người phụ trách. Chọn A đến khi có mục tiêu tape-out được phê duyệt. Lúc đó B là bước đầu của C. |

<a id="hanh-dong"></a>

## 6. Kế hoạch hành động và tiêu chí bàn giao

**Đường găng đề xuất** đi từ phiên bản có thể tái lập, qua kiểm đúng chức năng và ngân sách thời gian, đến một ứng viên có STA hợp lệ, rồi mới đo trên board. Nhánh chất lượng AI và nhãn độc lập có thể bắt đầu ngay. Kết quả của nhánh này phải nhập lại vào cùng phiên bản RTL–FW–model trước nghiệm thu. Các bước dưới đây là kế hoạch cho đội dự án. Báo cáo này chỉ thay đổi tài liệu đánh giá và bằng chứng kiểm tra mới. [D1, D2][d1] · [D4, D5][d4] · [Quy tắc thao tác][hard]

| Ưu tiên và thứ tự | Chủ trì đề xuất, phụ thuộc | Công việc cụ thể | Điều kiện bàn giao để đi tiếp |
|---|---|---|---|
| **P0 · 1. Chốt bản đối chiếu** | Quản lý dự án + người phụ trách phát hành. Bắt đầu ngay | Thực hiện B1, ghi phiên bản cho cả EXP-3 và nguồn hiện tại. Mở các issue riêng cho output sai, test hỏng, timing, golden, G4/Q1 và G5. Ghi người nhận, lệnh tái hiện, file đầu vào, điều kiện đóng. | Có thể chỉ ra source/constraint/FW/model của mỗi kết quả. Các hiện vật chưa truy được nguồn được đánh dấu. Lưu SHA trước/sau ở hai vị trí riêng. |
| **P0 · 2. Khôi phục giá trị kiểm thử** | DV + người giữ golden. Sau bước 1, triển khai hai nhánh B2 và B3 song song | Sửa verdict và filelist. Kiểm ca traffic với clock/timebase của test trước khi phân loại lỗi RTL. Sửa harness formal `pop_q`, siết user bin yêu cầu và cập nhật miễn trừ. Khôi phục golden rồi chạy lại đối chiếu thật với ứng viên. | Ca TB chủ ý báo lỗi phải làm job thất bại. Các ca hiện hành có verdict hợp lệ. Đủ 403 SHA. Node/head chính xác trên job thực. Formal DDR chạy được. Nightly ghi cùng revision cho mọi lane và báo thiếu dependency bằng trạng thái riêng. |
| **P0 · 3. Khôi phục đầu ra nghiệp vụ** | Firmware + AI + DV. Có thể bắt đầu sau bước 1 | Thực hiện B6. Dùng chính đường `eits_p10_app_step`, đưa detections/chuyển động/đèn/biển có nhãn vào nhiều frame. Kiểm nội dung sự kiện ở đầu nhận UART, phân biệt sự kiện và gói status. | Có ca dương và ca âm cho từng vi phạm. Giữ ID khi thứ tự detection đổi, đúng biển theo xe. Gói được host giải mã, xác nhận và xử lý lại sau gián đoạn. Kiểm demand/readback đèn theo D4. |
| **P0 · 4. Đóng băng thiết kế phép đo AI và board** | Chủ dữ liệu + người đánh giá độc lập + phụ trách lab. Chạy song song bước 1–3 | Thực hiện B7 và B10. Kiểm quyền dùng dữ liệu, quy tắc split, hiệu chuẩn, nhãn, denominator, lịch sử đèn. Xác nhận board revision, camera, UART, nguồn và lịch lab cho B9. | Có người chịu trách nhiệm và quyền đọc rõ ràng, split niêm phong, test khôi phục dữ liệu. Có danh sách thiết bị thực và điều kiện bắt đầu ca board. |
| **P1 · 5. Đo và tăng thông lượng P10** | RTL PRE + firmware hiệu năng + DV. Cần baseline bước 1 và phép kiểm số học bước 2 cho các thay đổi | Theo B5, đo một timeline theo frame ID với PRE, engine, DDR, head, decode và hàng đợi. Xác định tỷ lệ khung trễ/drop theo tải VFB/CPU và số ROI. Ưu tiên PRE. Chọn decode streaming sau khi chứng minh bảo toàn detection. | Số chu kỳ theo tầng cộng/đè lấp được trên cùng timeline. Candidate mô phỏng xử lý liên tục 30 fps, không rơi frame, có kết quả cùng frame ≤100 ms, giữ bit-exact. Ghi giả định độ trễ DDR để đối chiếu trên board. |
| **P1 · 6. Đóng timing và chạy thử model ứng viên** | FPGA/P&R thực hiện B4. ML thực hiện B8 với split bước 4. DV chạy kiểm bước 2–3 | Nhóm FPGA chuẩn bị A/B trên hai đường tới hạn. Tích hợp thay đổi PRE của bước 5 trước lượt xác nhận cuối. Nhóm ML đo delta theo lớp, false positive/negative và biển một/hai dòng. Nếu đổi model, phê duyệt thay đổi D5, chạy lại golden/PPA và đo lại G2/G3 cho bộ SHA mới. | D1 chỉ đóng khi không còn net chưa định tuyến, mọi clock đạt setup/hold, đã kiểm độ rộng xung, CDC và giả định DVP. Báo riêng khoảng cách hoặc kết quả tại mục tiêu G1 100 MHz. Lưu file .tr, input SHA và test của chính ứng viên. |
| **P1 · 7. Đo trên board và quyết định nghiệm thu** | Phụ trách board + FW + DV + người nghiệm thu. Cần kết quả bước 2–6 và chỉ thị board | Thực hiện B9 theo từng chặng. Ghi UART boot, DDR calibration, frame ID, nút nghẽn, max latency, số frame vào/ra, drop, IRQ/reset, và nguồn/nhiệt nếu có thiết bị. Chạy soak ≥3.600 s. Song song chấm G4/Q1 trên dữ liệu niêm phong và đối chiếu cùng SHA. | Có biên bản cho từng G1–G5/Q1, đủ điều kiện ngưỡng và bằng chứng gốc. Nếu chỉ được phép thử tại mốc D1, giữ G1 mở tới khi nghiệm thu ở 100 MHz. Nếu có cổng thiếu dữ liệu, ghi chủ sở hữu và đúng điều kiện thử lại. |
| **P2 · 8. Chốt phạm vi ASIC** | Phụ trách ASIC + PM. Độc lập với demo FPGA | Thực hiện phương án A ở B11. Nếu mục tiêu mới là chip khả chế tạo, lập dự án riêng cho PDK/SRAM, DRC/LVS, DFT, đa corner, tài nguyên máy và lịch ký duyệt. | Hồ sơ phân biệt rõ tier có GDS, corner và loại DRC đã dùng. Có quyết định đầu tư riêng trước khi cam kết lịch ASIC toàn phần. |

**Điều phối nguồn lực.** Hai lượt P&R ngày 27/11 mất lần lượt 9.803,93 s và 6.256,84 s dù chưa route đủ. Vì vậy chỉ giao lượt máy sau khi xác định được giả thuyết và tiêu chí dừng. Kế hoạch RTL cũ có ước tính người-tuần từ ngày 11/11. Không dùng số đó làm dự báo còn lại ngày 27/11. Chưa đủ dữ liệu để chốt ngày giao. PM có thể lập lịch theo người và thiết bị ngay sau khi có đầu mối dữ liệu, người giữ golden, kỹ sư RTL/DV/FW và lịch lab ở bước 1–4. [Thời gian EXP-5][time5] · [Thời gian EXP-6][time6] · [Ước lượng lịch sử][oldest]

<a id="bang-chung"></a>

## 7. Bằng chứng và cách đọc số liệu

**Nhật ký tái kiểm.** Mỗi mục K bên dưới có lệnh thực tế, đầu ra liên quan và mã thoát trong cùng một tệp. Các runner dùng thư mục tạm mới. Phép thử firmware có mã C đi kèm và lệnh biên dịch ở K15. Số 0 ở cột mã thoát chỉ nói công cụ đã kết thúc theo quy ước của nó. Trường hợp K09 cho thấy cần đọc cả verdict của TB. [Nhật ký 27/11][log] · [Mã ca đối chứng firmware][probe]

| Nguồn | Có thể xác nhận | Giới hạn khi diễn giải |
|---|---|---|
| K01–K04, K13–K14, K19–K20 | Lịch sử kho nguồn. SHA PDF, RTL, checkpoint, GDS. Số liệu từ log triển khai. Phép đếm việc | Hash lệch xác nhận khác nội dung. Muốn biết thay đổi đúng hay sai phải kiểm chức năng. Đếm DV bao gồm cả 50 dòng module đánh số. |
| K05–K11 | So khớp ICD/ABI và bản đồ module. Mã thoát giả của traffic. Mean6 thiếu module. Formal 7 hoàn tất, 2 dừng ở bước dựng. Golden trả mã 3 | 204 phép ICD không bao phủ ngữ nghĩa của vòng ứng dụng. Cổng golden thiếu dữ liệu không cho phép kết luận đúng/sai số học của bản giao. |
| K12, K15, K17–K18 | Ngân sách CPU theo giả định. Phân biệt track thật với track tạm. Top SoC có 8 IRQ. Trace kiểm head | K15 đi vào trạng thái RULES của API thật với dữ liệu tổng hợp. Top/trace dùng mô hình IP. Mọi khẳng định về tốc độ, công suất và độ bền board cần số đo riêng. |
| K16 và hồ sơ ASIC | Có Icarus, Verilator, Yosys/SMTBMC, OpenROAD, KLayout trong môi trường và executable Gowin ở đường dẫn app | Sự hiện diện của executable chưa xác định quyền license cho lượt mới. **BLOCKED** với phép DRC XML theo flow được lưu do bản KLayout wrapper. Cần đúng runner và deck nếu muốn nâng mức signoff. [Hồ sơ DRC][asicsign] |

Bộ 11 testbench P10 độc lập cũng đã được khảo sát theo lệnh K21. Tám TB có verdict thành công, mean6 dừng ở bước biên dịch, traffic ghi 7 lỗi. Lượt DDR Icarus đã dừng trước verdict sau khoảng 7 phút 50 giây. Chưa có kết luận cho ca DDR này. Các phép top và FW trace hoàn tất riêng ở K17–K18. [Kết quả theo TB][k21]

**Các vị trí nên mở khi đối chiếu**

- `EITS_Specification_20261111.tex:385–390, 898–924` quy định các cổng sản phẩm và quyết định D1–D5. Ba kế hoạch có tổng hợp ở phần trạng thái/phiên bản. [Đặc tả][gates] · [RTL][rtlplan] · [DV][dvplan] · [Firmware][fwplan]
- `eits_soc_top_p10.tr:109–151` là ràng buộc và Fmax sau đặt và định tuyến EXP-3. `gw_sh.log:25` là lỗi định tuyến EXP-5/6. `gw_sh.log:854–856` là điểm kết thúc EXP-7 syn3. [STA của EXP-3][sta] · [EXP-5][exp5] · [EXP-6][exp6] · [EXP-7][exp7]
- `eits_p10_preprocess.v:1287–1299, 1341–1420`, `eits_p10_app.c:349–385, 505–519` và `eits_rules.c:113–146` là ba đoạn quyết định các kết luận về thông lượng và lỗi phát sự kiện. [PRE][prefsm] · [Ứng dụng][app] · [Luật][rules]
- `run_p10_tb.sh:21–46`, `formal_ddr_ctx_wstage.sv:24`, `eits_p10_ddr_wstage.v:23` và `coverage_closure_report.md:4–17` cho phép phân biệt lỗi runner, lỗi dựng mô hình và khoảng trống độ phủ. [TB][dvrun] · [Formal][fml] · [DUT][fmlrtl] · [Coverage][covexact]
- `AI/configs/candidate_acceptance.json:7–26`, `AI/weights/int8_bundle_b11_v2/manifest.json:260,316,327`, `GDS_PREVIEWS.md:10–23,46–54`, `tier4_engine/config.mk:24–36` ghi tiêu chí ứng viên, provenance và ranh giới của các kết quả ASIC. [Chất lượng][accept] · [Manifest INT8][qhash] · [Các tier][gds] · [Giả định SRAM][asicmem]

[plans]: <../../README.md#L9>
[gates]: <../../Specification/EITS_Specification_20261111.tex#L385>
[log]: <evidence_20261127_audit/kiem_tra.txt#L1>
[sta]: <../../../SoC_Camera_AI_FPGA/impl_p10/20261125_ppa_w4e_exp3/eits_soc_top_p10.tr#L115>
[prefsm]: <../../../SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_preprocess.v#L1341>
[replay]: <../../../SoC_Camera_AI_FPGA/Verification/results/run_20261122_p9_05_latency/latency_report.md#L44>
[app]: <../../../SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/src/eits_p10_app.c#L349>
[rules]: <../../../SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/src/eits_rules.c#L113>
[aitarget]: <../../../AI/README.md#L89>
[gds]: <../../../SoC_Camera_AI_ASIC/Report-OpenROAD/GDS_PREVIEWS.md#L10>
[asicmem]: <../../../SoC_Camera_AI_ASIC/designs/tier4_engine/config.mk#L24>
[hard]: <../../../HARD_RULES.md#L6>
[harness]: <../../../.opencode/opencode.json#L3>
[prov]: <../../../SoC_Camera_AI_FPGA/Verification/PROVENANCE.txt#L1>
[d1]: <../../Specification/EITS_Specification_20261111.tex#L898>
[nov11]: <EITS_Progress_Report_20261111.md#L1>
[oldgold]: <../../../SoC_Camera_AI_FPGA/worklogs/DV_STATUS.md#L285>
[oldpins]: <../../../SoC_Camera_AI_FPGA/Verification/results/run_20261122_final/pins_check.log#L3>
[w4pins]: <../../../SoC_Camera_AI_FPGA/Verification/results/run_20261124_ppa_w4g/pins_check.log#L3>
[w4gold]: <../../../SoC_Camera_AI_FPGA/Verification/results/run_20261124_ppa_w4g/golden_chk.log#L1>
[rtlwork]: <../../../SoC_Camera_AI_FPGA/worklogs/RTL_STATUS.md#L1560>
[exp4]: <../../../SoC_Camera_AI_FPGA/impl_p10/20261125_ppa_exp4/gw_sh.log#L25>
[issues]: </Users/m1/Documents/EyeInTheSky_Next/reports/TASKS.md#L7>
[cr]: <../../Specification/EITS_Specification_20261111.tex#L878>
[product]: <../../Specification/EITS_Specification_20261111.tex#L352>
[accept]: <../../../AI/configs/candidate_acceptance.json#L23>
[d4]: <../../Specification/EITS_Specification_20261111.tex#L914>
[board]: <../../Specification/EITS_Specification_20261111.tex#L520>
[split]: <../../Specification/EITS_Specification_20261111.tex#L625>
[top]: <../../../SoC_Camera_AI_FPGA/src/rtl_soc/eits_soc_top_p10.v#L25>
[graphs]: <../../Specification/EITS_Specification_20261111.tex#L649>
[engine]: <../../../SoC_Camera_AI_FPGA/src/rtl_p10/eits_engine_top_full.v#L3>
[main]: <../../../SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/src/main_p10.c#L90>
[frame]: <../../../SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/src/eits_p10_app.c#L505>
[tracecode]: <../../../SoC_Camera_AI_FPGA/Verification/soc_sim/run_p10_fw_trace.sh#L21>
[aiindex]: <../../../AI/README.md#L174>
[data]: <../../../AI/README.md#L108>
[gprj]: <../../../SoC_Camera_AI_FPGA/SoC_Camera_AI_FPGA.gprj#L7>
[v2b]: <../../../SoC_Camera_AI_FPGA/BUILD_REPORT.md#L5>
[builder]: <../../../SoC_Camera_AI_FPGA/run_build_p10.sh#L4>
[pincheck]: <../../../SoC_Camera_AI_FPGA/Verification/analysis/check_pins.py#L21>
[asiccfg]: <../../../SoC_Camera_AI_ASIC/Makefile#L4>
[traceability]: <../../../SoC_Camera_AI_FPGA/docs/SPEC_TO_RTL_TRACEABILITY.md#L3>
[synsha]: <../../../SoC_Camera_AI_FPGA/impl_p10/20261127_ppa_exp7_syn3/SHA256SUMS.txt#L1>
[trace]: <../../../SoC_Camera_AI_FPGA/Verification/results/run_20261122_final/fw_trace.log#L3>
[apptest]: <../../../SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/tests/host_fw4_app.c#L545>
[bootsha]: <../../../SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/src/eits_p10_boot.c#L198>
[bootstart]: <../../../SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/src/eits_p10_boot.c#L319>
[tx]: <../../../SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/src/main_p10.c#L65>
[wire]: <../../Specification/EITS_Specification_20261111.tex#L2474>
[cam720]: <../../../SoC_Camera_AI_FPGA/Verification/results/run_20261122_final/cam720p_top.log#L6>
[full84]: <../../../SoC_Camera_AI_FPGA/Verification/results/run_20261124_ppa_w4g/FULL84.log#L7>
[toptb]: <../../../SoC_Camera_AI_FPGA/Verification/soc_sim/tb_p10_soc_top.v#L41>
[dvrun]: <../../../SoC_Camera_AI_FPGA/Verification/p10/run_p10_tb.sh#L27>
[fml]: <../../../SoC_Camera_AI_FPGA/Verification/formal/formal_ddr_ctx_wstage.sv#L24>
[fmlrtl]: <../../../SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_ddr_wstage.v#L23>
[cov]: <../../../SoC_Camera_AI_FPGA/Verification/results/run_20261124_ppa_w4g/coverage/coverage_closure_report.md#L4>
[covcam]: <../../../SoC_Camera_AI_FPGA/Verification/results/run_20261124_ppa_w4g/coverage/coverage_closure_report.md#L17>
[covpy]: <../../../SoC_Camera_AI_FPGA/Verification/analysis/coverage_report.py#L243>
[streamoff]: <../../../SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/src/main_p10.c#L124>
[sink]: <../../../SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/src/eits_p10_app.c#L51>
[bundle]: <../../../AI/weights/int8_bundle_b11_v2/manifest.json#L32>
[ledger]: <../../../AI/datasets/LEDGER.json#L4>
[ap]: <../../../AI/eval/public_test/coarse_int8_ptq_public_test.json#L958>
[qhash]: <../../../AI/weights/int8_bundle_b11_v2/manifest.json#L260>
[dvopen]: <../../Plan/Verification/EITS_Verification_Plan_20261111.tex#L764>
[buildend]: <../../../SoC_Camera_AI_FPGA/run_build_p10.sh#L104>
[evalsh]: <../../../AI/code/eval_tools/eval_final.sh#L4>
[pretb]: <../../../SoC_Camera_AI_FPGA/src/rtl_p10/tb/tb_eits_p10_preprocess.v#L375>
[prepad]: <../../../SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_preprocess.v#L1292>
[preclock]: <../../../SoC_Camera_AI_FPGA/src/rtl_soc/eits_p10_engine_island.v#L107>
[precycles]: <../../../SoC_Camera_AI_FPGA/worklogs/RTL_STATUS.md#L1536>
[openloop]: <../../../SoC_Camera_AI_FPGA/Verification/p10/tb_p10_ddr_replay.v#L14>
[rtlplan]: <../../Plan/RTL/EITS_RTL_Plan_20261111.tex#L2290>
[dvplan]: <../../Plan/Verification/EITS_Verification_Plan_20261111.tex#L186>
[fwplan]: <../../Plan/Firmware/EITS_Firmware_Plan_20261111.tex#L181>
[aiopen]: <../../../AI/README.md#L195>
[boardauth]: <../../Specification/EITS_Specification_20261111.tex#L927>
[asiclogs]: <../../../SoC_Camera_AI_ASIC/Makefile#L81>
[delayddr]: <../../../SoC_Camera_AI_FPGA/impl_p10/20261125_ppa_w4e_exp3/eits_soc_top_p10.tr#L1735>
[delayneural]: <../../../SoC_Camera_AI_FPGA/impl_p10/20261125_ppa_w4e_exp3/eits_soc_top_p10.tr#L5882>
[roi]: <../../../SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/src/eits_p10_app.c#L255>
[trafficfw]: <../../../SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/src/eits_traffic.h#L4>
[schem]: <../../Schematic_board/README.md#L8>
[sdc]: <../../../SoC_Camera_AI_FPGA/src/constraints/eits_soc_p10.sdc#L68>
[rawvid]: <../../../AI/datasets/UPLOAD_MANIFEST.json#L133>
[cleanup]: <../../../AI/datasets/clean_local_after_upload.sh#L53>
[asicsign]: <../../../SoC_Camera_AI_ASIC/Report-OpenROAD/tier1_csr/ASIC_SUMMARY_REPORT.md#L182>
[time5]: <../../../SoC_Camera_AI_FPGA/impl_p10/20261127_ppa_exp5/run_meta.txt#L3>
[time6]: <../../../SoC_Camera_AI_FPGA/impl_p10/20261127_ppa_exp6/run_meta.txt#L3>
[oldest]: <../../Plan/RTL/EITS_RTL_Plan_20261111.tex#L2198>
[probe]: <evidence_20261127_audit/probe_rules.c#L13>
[exp5]: <../../../SoC_Camera_AI_FPGA/impl_p10/20261127_ppa_exp5/gw_sh.log#L25>
[exp6]: <../../../SoC_Camera_AI_FPGA/impl_p10/20261127_ppa_exp6/gw_sh.log#L25>
[exp7]: <../../../SoC_Camera_AI_FPGA/impl_p10/20261127_ppa_exp7_syn3/gw_sh.log#L854>
[covexact]: <../../../SoC_Camera_AI_FPGA/Verification/results/run_20261124_ppa_w4g/coverage/coverage_closure_report.md#L4>
[k21]: <evidence_20261127_audit/kiem_tra.txt#L168>
