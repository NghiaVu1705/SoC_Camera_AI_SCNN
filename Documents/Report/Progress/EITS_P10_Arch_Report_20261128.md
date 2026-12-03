# EyeInTheSky P10c — kết quả kiến trúc ngày 28/11/2026

**GW5AST-LV138FPG676AC1/I0 rev B đã route đủ ở 250/340 BSRAM với chuyển đổi SDP bật. D1 còn trượt setup.** Trên hai ảnh giao thông 720p30, các bản mới đều trả đúng 5 rồi 2 xe. Cả cadence lẫn độ trễ còn cách mục tiêu sản phẩm. Thư mục bàn giao dùng SHA-256 của đầu vào để định danh thiết kế vì workspace không có Git. [Bằng chứng phiên](./evidence_20261128_p10c_arch/)

**Cây làm việc hiện chọn bản 12 lane** (`product_cut`), có SLOTS4/ADD12, CRC 4 byte, raw head CHW đầy đủ và hai input slot. Manifest FPGA của lượt đo là `b5a8e6b67fde54f4eb9c2061bd83775b0eac82059e12e4ce0f23685476eb98af`. Manifest của runner hiện hành là `ac7dc80b0c9adb49df4fe32131db7ea6a5588fe3de8e8fbd578ee48df018ff3f`. Cả 123 file RTL/IP/CST/SDC của hai manifest khớp byte. Project P10c đã mở bằng Gowin, V2B lưu riêng. [Kiểm lại trực tiếp trên cây làm việc](./evidence_20261128_p10c_arch/pnr/project_sync/fast_selected/LIVE.md) Bản 4 lane dùng ít hơn 2.981 logic nhưng chậm thêm 6,007 ms giữa hai kết quả và còn 135 net chưa route. [Project P10c](../../../SoC_Camera_AI_FPGA/SoC_Camera_AI_FPGA.gprj) · [Mở project live và đối chiếu](./evidence_20261128_p10c_arch/pnr/project_sync/fast_selected/native_live/parsed.log) · [Bản sao trước khi tích hợp](./evidence_20261128_p10c_arch/audit/promotion_fast/)

| Cổng | Tiêu chí | Phán quyết |
|---|---|---|
| D1 | Neural 50 MHz, UI 100 MHz, route đủ, STA mọi clock đạt, ảnh an toàn cho rev B | **Chưa đạt.** Bản đang mở còn 4.272 net chưa route, bản 4 lane còn 135. Lượt trước đó route đủ có 10.702 endpoint setup và 0 endpoint hold vi phạm. |
| G1 | Toàn chip đạt timing với neural 100 MHz | **Chưa đạt.** Chưa mở các bước 66⅔, 80 và 100 MHz. |
| G2 | Xử lý từng frame 720p30 | **Chưa đạt.** Cây live có khoảng cách 104,449 ms giữa hai kết quả. Tốt nhất trong các ứng viên là 102,539 ms. Ngân sách là 33,333 ms. |
| G3 | EOF đến kết quả xe đúng frame ≤100 ms | **Chưa đạt trong mô phỏng tích hợp.** Cây live cho A11/A12 lần lượt 124,079 và 195,195 ms. Lượt tốt nhất cho A11 là 121,954 ms. |
| D2 | Replay heap với golden độc lập | **BLOCKED.** Chưa có EITS_GOLDEN. [Log kiểm dữ liệu](./evidence_20261128_p10c_arch/rtl_dv/shared_regression/fw.log) |
| G4 | F1 ≥0,75 cho bốn vi phạm và chuỗi xe–sự kiện–biển | **BLOCKED.** Thiếu tập nhãn nghiệm thu độc lập. [Mốc dữ liệu đã bàn giao](./EITS_P10_Ban_giao_20261127.md) |
| Q1 | Biển ≥90%, WAPE ≤5%, tốc độ MAE ≤3 và P95 ≤5 km/h, pha đèn 10–30/3/1 s, fairness ≤40 s và 0 xung đột | **BLOCKED.** Thiếu dữ liệu site, timestamp chuẩn và hiệu chuẩn đang sử dụng. |
| G5 | Soak ≥3.600 s | **BLOCKED.** Chờ D1 và lệnh riêng cho board. |

## Silicon, tài nguyên và timing

**Giữ `-convert_sdp32_36_to_sdp16_18 1`.** Gowin Design Advisory 202409001 nêu đích danh GW5AST-138 B. Hãng tách SDP rộng để tăng khả năng chịu nhiễu nguồn. Ngoại lệ khi gặp PA2017 yêu cầu bảo đảm VCC **luôn ≥0,9 V**. Sơ đồ board cho giá trị danh định 0,9 V. Đối chứng 310/340 BSRAM ngày 27/11 gặp PR0004 do unrouted. Điều kiện để chạy wide SDP + route_option 2 như một cấu hình an toàn chưa thỏa. Kiểm toán bao phủ 150 PDF của bộ cài, cơ sở dữ liệu trợ giúp, cấu hình device và mặc định xuất bằng Tcl. [Nguồn Gowin và SHA](./evidence_20261128_p10c_arch/audit/gowin_202409001_source.log) · [Kiểm toán rev B](./evidence_20261128_p10c_arch/audit/SDP_REV_B.md)

| Cấu hình | Logic / FF sau synthesis | BSRAM synthesis | CLS / BSRAM sau packing | Neural / UI sau route |
|---|---:|---:|---:|---:|
| PRE2x cũ, SDP rộng | 73.389 / 57.285 | 224 | 59.469 / 224 | 33,172 / 59,874 MHz |
| Bỏ reset payload | 73.439 / 57.283 | 224 | — | — |
| Thêm tầng owner, rồi cắt enable ghi VFB | 72.830 / 57.293 | 224 | — | — |
| RAM đủ băng thông, neural/EXTS chung | 74.443 / 60.122 | 208 | 60.387 / 250 | 35,175 / 76,136 MHz |
| Sửa guard/R0, rồi SLOTS4 + ADD8 | 76.969 / 61.741 | 208 | — | — |
| Thêm CRC 4 byte và ADD12 | 77.937 / 62.326 | 208 | — | — |
| Thêm ghép ghi, ping-pong và reset CDC bốn pha | 78.506 / 63.385 | 208 | — | — |
| Cắt tiếp ba đường theo STA, **12 lane, cây hiện hành** | 78.484 / 63.555 | 208 | 61.668 / 250 | PR0004, 4.272 net chưa route |
| Cùng các đường cắt, 4 lane requant | 75.503 / 63.387 | 208 | 60.788 / 250 | PR0004, 135 net chưa route |

Ở các hàng chỉ có synthesis, bộ công cụ chưa đo CLS và STA sau route. [Ước tính Fmax synthesis theo chân clock](./evidence_20261128_p10c_arch/pnr/synthesis_clocks.tsv) Lượt 4 lane dùng 136,5 DSP và 7/8 PRIMARY, kết thúc với mã 1. Không có STA, SDF hoặc ảnh .fs. Sau lượt này, nhánh legacy 12 lane trong cùng tệp đã được sửa một nguồn metadata. Miter xác nhận 3.707 điểm tương đương ở cấu hình 4 lane đã chọn. Các kết quả của hai SHA được giữ riêng. [Lệnh và kết quả P&R](./evidence_20261128_p10c_arch/pnr/fold_final_route2/commands.log) · [Bảng từng bước, LUT4, ALU, DFFRE, control-set và SHA](./evidence_20261128_p10c_arch/pnr/stage_table.tsv) · [STA mọi clock đã route](./evidence_20261128_p10c_arch/pnr/clock_delta_shared.tsv)

**Lượt cuối trên đúng thiết kế live.** Lệnh `gw_sh run.tcl` dùng place 4, route 2 và conversion 1. Cả Gowin lẫn `check_p10_route.py` trả mã 1. Packing dùng **89,22% CLS**, 152,5 DSP và 8/8 PRIMARY. Tệp .vo cho phép đối chiếu đủ 360 cặp FF của bundle CPU–DDR, nhưng 4.272 net chưa route khiến công cụ không xuất .tr, .sdf hoặc .fs. Do đó Fmax, WNS/TNS cuối và margin vật lý của bundle đều **chưa đo được**. Danh sách pin chính thức, RTL_STATUS và ba kế hoạch giữ mốc cũ. Chưa đóng gói ảnh board. [Lệnh build và log](./evidence_20261128_p10c_arch/pnr/product_cut_route2/commands.log) · [Phán quyết D1](./evidence_20261128_p10c_arch/pnr/product_cut_route2/route_sta.txt) · [Kiểm bundle vật lý](./evidence_20261128_p10c_arch/audit/bundle_timing/product_cut_final/route_status.json)

- **Reset.** Trong u_nd, 6.013/6.655 FF truy vết được đã có LSR bất hoạt. Tám replica reset có 16, 5, 11, 9, 95, 39, 12, 50 tải trực tiếp. Đã bỏ reset trên payload đọc sau valid hoặc sau TILE_CLAIM, giữ reset điều khiển và các phép xóa có tác dụng toán học. Control-set quan sát được là 2.587 ở baseline, 2.588 sau sửa reset và 2.589 ở bản 4 lane cuối. Phần IP mã hóa nằm ngoài phép đếm này. [Phân bố theo khối](./evidence_20261128_p10c_arch/audit/baseline_netlist.log) · [Kiểm X bốn trạng thái](./evidence_20261128_p10c_arch/rtl_dv/shared_regression/reset4/final.log)
- **RAM và clock.** R0 dùng một beat có kiểm LAST, output store dùng SP32 có byte-enable, FIFO camera dùng hai lát 144 bit native, FIFO phản hồi có SP tràn. Thử nghiệm chia bốn lượt ở FIFO ghi chỉ đạt 0,25 beat/nclk nên giữ đường ghi đủ tốc độ. Bản clock chung nối neural/EXTS vào AE PLL CLKOUT2, DDR_H giữ CLKOUT0. PRIMARY vẫn 8/8 do placer đưa clk_d lên kênh vừa nhả. SPI XIP thiếu đường STA I/O để chứng minh một ràng buộc local mới. [RAM và stress camera](./evidence_20261128_p10c_arch/rtl_dv/memory/memory_changes.md) · [Kiểm clock vật lý](./evidence_20261128_p10c_arch/audit/primary_clocks/decision.md)
- **STA với chuyển đổi bật.** Ở PRE2x, FF lane 0 ở R5C94 và nhánh cuối đến DM1/H9 (IOL107[A], bank 6) mất 15,555 ns. Mẫu đường STA thấy fabric PHY trải từ R5 đến R35 và C2 đến C123. Lượt đầu dùng 87,37% CLS, cao hơn mục tiêu <75%. Neural WNS −8,429 ns/TNS −24.179,799 ns trên 9.940 endpoint, DDR UI −3,134/−646,956 ns trên 731 endpoint, camera −0,388/−10,333 ns trên 31 endpoint. Ba đường đứng đầu lần lượt đi qua LIF→địa chỉ DMA, arbiter→command FIFO, và FIFO_FULL→camera writer. Đã thêm thanh ghi chọn request, kiểm hazard có pipeline và FULL dự đoán. Mẫu STA mới không còn đường TX xa tới H9 trong nhóm giới hạn để áp vùng PHY. [Lệnh và STA](./evidence_20261128_p10c_arch/pnr/shared_d1_route2/commands.log) · [Vị trí PHY, shell và hub](./evidence_20261128_p10c_arch/audit/phy_sites.log) · [Ba điểm cắt và kiểm thứ tự](./evidence_20261128_p10c_arch/rtl_dv/timing_cut/TIMING_CUT.md)
- **Owner.** Ở PRE2x, exec_sel_r1_q có 130 tải và đến CE của input_pixel_q qua 12 tầng, gồm một đoạn dây 10,818 ns. Bản mới chốt giao dịch và trả ACK về đúng nguồn. Guard trước commit bắt đổi/rút RELEASE, kể cả job bit X ở Icarus. Khi clock đối tác dừng qua reset, cầu CPU cũ có thể đổi bundle trước lúc nhận hoặc phát lại một native write. Reset handshake bốn pha đã qua đối chứng cũ/mới, formal và test mất clock. [Guard owner](./evidence_20261128_p10c_arch/rtl_dv/owner/guard/GUARD.md) · [Cầu CPU](./evidence_20261128_p10c_arch/fw/head/cdc/CDC.md)

## Thông lượng và độ trễ thực đo trong mô phỏng

Trên DDR BFM cô lập, coarse lạnh chuyển từ 3.507.961 chu kỳ ở PRE2x sang 3.035.425 với kiến trúc RAM mới + SLOTS4/ADD8, rồi 3.000.541 với CRC 4 byte và **2.873.821** với ADD12. Coarse nóng tương ứng ở bản cuối là 2.883.378. D5 khớp oracle trọng số hợp đồng ở 131 lượt thực thi, 84 node phân biệt, bốn model. So sánh 129 file gồm đủ 46 tensor/head dump của coarse lạnh. Ở profile SLOTS4/ADD8 lịch sử, DENSE dùng 1.068.088 chu kỳ, ADD 813.688, STEM 398.840, DW 376.784. Riêng ADD có 169.152 chu kỳ chờ beat đọc có thể trùng với tính toán. [47 node và các bộ đếm](./evidence_20261128_p10c_arch/rtl_dv/throughput/nodes.tsv) · [Kiểm bốn model](./evidence_20261128_p10c_arch/rtl_dv/add12/contract_oracle.log) · [Chứng minh CRC](./evidence_20261128_p10c_arch/rtl_dv/crc4/linear.log)

| Tần số neural giả định | 50 MHz | 66⅔ MHz | 80 MHz | 100 MHz |
|---|---:|---:|---:|---:|
| Coarse lạnh 2.873.821 chu kỳ, ms | 57,476 | 43,107 | 35,923 | 28,738 |
| Coarse nóng 2.883.378 chu kỳ, ms | 57,668 | 43,251 | 36,042 | 28,834 |
| Coarse lạnh bản live 2.919.366 chu kỳ, ms | 58,387 | 43,790 | 36,492 | 29,194 |
| Coarse nóng bản live 2.929.626 chu kỳ, ms | 58,593 | 43,944 | 36,620 | 29,296 |

Đây là quy đổi của riêng engine. STA và phép đo tích hợp quyết định việc sử dụng từng mức xung.

Mỗi hàng dưới đây dùng **một timeline** từ EOF cảm biến đến danh sách xe của decoder C. DVP phát 720p30, HDMI/VFB và các client cùng tranh DDR. Thời gian mô hình gồm wait-state AHB/DDR. Tính toán cục bộ của CPU chạy trên host. A11 trả đúng 5 xe, A12 trả đúng 2 xe, đủ 460.800 từ CHW của hai frame khớp oracle, kể cả LIF nóng. Phép đo hai frame kết thúc tại danh sách xe và chưa bao gồm toàn bộ xử lý ROI hay soak. [Timestamp và SHA](./evidence_20261128_p10c_arch/rtl_dv/combined_final_vehicle/measurement.md) · [So sánh ứng viên timing](./evidence_20261128_p10c_arch/rtl_dv/timing_cut/vehicle_timing.tsv)

| Cấu hình 50/100 MHz mô phỏng | EOF A11 → xe | EOF A12 → xe | Khoảng cách hai kết quả |
|---|---:|---:|---:|
| mem_fast, đường head cũ | 166,490 ms | — | — |
| SLOTS4/ADD12/CRC4 + ghép ghi, tuần tự | 121,954 ms | 210,896 ms | 122,276 ms |
| Cùng cấu hình, ping-pong | 122,096 ms | 191,301 ms | 102,539 ms |
| Thêm ba điểm cắt timing, 12 lane | 124,079 ms | 195,195 ms | 104,449 ms |
| Thêm ba điểm cắt timing, 4 lane | 130,143 ms | 207,266 ms | 110,456 ms |

**Input.** PRE_DST + 1 MiB chồng 425.984 byte của node 0 và 57.344 byte của node 43. Hai slot ở 0x10600000 và 0x10700000, mỗi slot 737.280 byte, tách khỏi tám vùng DDR công khai mặc định. FW kiểm range, sequence và base, giữ khung camera cho ROI. Job chỉ nhận slot READY một lần. Baseline PRE2x đo riêng 775.564 chu kỳ (15,51 ms). Trên cây live, PRE của A11 cần 995.219 chu kỳ. Toàn bộ 1.111.958 chu kỳ PRE của A12 (22,239 ms) gối lên engine A11. Engine tích hợp của hai frame mất 67,434 và 67,679 ms. [Bản đồ DDR](./evidence_20261128_p10c_arch/audit/arena/fixed.log) · [Formal và hai chiều ownership](./evidence_20261128_p10c_arch/rtl_dv/pingpong/interlock.log) · [FW](./evidence_20261128_p10c_arch/fw/pingpong/PINGPONG.md)

**Head.** Channel-first và write-combining vẫn thực hiện 230.400 store S32, còn 28.800 beat ghi native và 270 fence trước ACK. Baseline đơn client ngày 27/11 cần 9,98 HCLK/từ, xấp xỉ 46,0 ms ghi. Trên cây live dưới tải tích hợp, riêng store của A11/A12 dùng 985.345/985.053 HCLK, xấp xỉ 19,71 ms/frame, vẫn vượt mục tiêu 10 ms. Bench riêng cho 2,127 HCLK/từ khi AHB chồng pha và 3,125 HCLK/từ với master single-transfer. Kết quả tích hợp cũ từ mô hình SP thiếu byte-enable đã bị loại. [Ordering, hazards, reset và bench](./evidence_20261128_p10c_arch/fw/head/HEAD.md) · [Đối chiếu đúng ảnh và primitive](./evidence_20261128_p10c_arch/rtl_dv/vehicle_fixture/positive_verified.log)

## Hồi quy, dọn tạm và hiện vật

- Pincheck xác minh 121 chân, 9 cặp vi sai, bắt 26/26 mutant. Ngoại lệ DDR_HCLK chỉ nhận đúng lệnh BUFG đã kiểm. MEAN36 chậm do output RAM dùng chung, lần ghi cuối dịch từ chu kỳ 340 tới 364. TB kiểm trực tiếp schedule và giữ trần 404, qua 1.032.497 checks và 17/17 cấu hình trên PRE2x. Lượt trên cây live sau ADD12 đạt 997.907 checks, 0 lỗi và đủ 17/17 cấu hình. [Verdict cuối từng cấu hình](./evidence_20261128_p10c_arch/rtl_dv/mean36/final_live.log) · [Kiểm độc lập verdict](./evidence_20261128_p10c_arch/rtl_dv/mean36/final_live_verified.log). COV-02 neo tại dòng 1242. Test CAMR kích thêm 43 hướng control-toggle, gồm lỗi camera, sticky W1C, ACK_DROP và ring reset. [Lệnh, số raw/waived và các điểm còn có thể kích](./evidence_20261128_p10c_arch/rtl_dv/step1_dv.md)
- Trên **`product_cut` đã chọn**, DDR native đủ **11/11, 40.504.794 checks**, DDR formal 9/9, ICD 204/204, CDC top 112 crossing và 0 lỗi/cảnh báo, giữ 7 waiver. Top kiểm 53 mục và 8 IRQ, FW trace 1.319 checks, RDC 32 checks với 4 tình huống. Cả bốn model được chạy lại và khớp oracle hợp đồng, gồm cả trạng thái nóng. Chạy trực tiếp trên cây live, VM-03b full tám shard đạt 4.979.203 checks, 1.027 ca và 0 lỗi. FW2 đạt 8/8 với 200 ghi nhận mềm của chính sách camera cũ, host app 1.649 checks, ABI 93, UART 40. [VM-03b live](./evidence_20261128_p10c_arch/rtl_dv/product_cut/final/live_vm03b/verified.log) · [FW và UART live](./evidence_20261128_p10c_arch/rtl_dv/product_cut/final/live_app/verified.log) RV32 GCC -Werror tạo BIN 44.612 byte, SHA-256 `f899415f774c311b74786eb47851310dfe71df03fd8ad5f47cd4433e75458d10`. [Lệnh và kết quả đúng SHA](./evidence_20261128_p10c_arch/rtl_dv/product_cut/final/RESULTS.md)
- Đã sửa runner để khóa tiến trình Gowin, kiểm file ảnh, topology, Fmax và STA. Bản project P10c và V2B lưu riêng. 123 file và các tùy chọn của IDE được đối chiếu theo byte. [Kiểm runner và V2B](./evidence_20261128_p10c_arch/pnr/build_tools/build_tools.md) · [Kiểm gate âm/dương](./evidence_20261128_p10c_arch/audit/route_gate_final/verification.md)
- Bản cắt timing 12 lane có 53/53 dataset. Launcher ngoài từng trả 1 ở bước kết thúc shell sau khi suite hoàn tất. Phép kiểm độc lập đọc lại 53 mã thoát/verdict, ghép được dữ liệu giống từng byte và chạy lại coverage judge. Coverage raw line/branch/control-toggle là 90,00%/89,08%/75,82%, sau waiver là 90,39%/89,08%/81,79%. Bản 4 lane đã sửa nhánh legacy có 53/53, raw 89,99%/89,13%/75,43%, sau waiver 90,37%/89,13%/81,64%. Functional bins 51/51. Đối chứng riêng đã kích thêm 56 hướng có thể đạt, gồm cạnh xuống lane_ready và hai chiều returned_error. [12 lane](./evidence_20261128_p10c_arch/rtl_dv/product_cut/final/case_verdicts.tsv) · [4 lane, lệnh, SHA và các điểm chưa hit](./evidence_20261128_p10c_arch/rtl_dv/product_cut_rq4/final/stage4_fixed/RESULTS.md)
- Dọn 19 đường dẫn trong dự án (11 .DS_Store, một khóa Word) và 1.302 đường dẫn trong 26 cây /tmp đã xác minh. Giữ 118 cây chưa đủ căn cứ xóa. Báo cáo cũ vẫn mở được từ bàn giao. [Danh sách đã xóa](./evidence_20261128_p10c_arch/cleanup/deleted_temp.log) · [Danh sách giữ](./evidence_20261128_p10c_arch/cleanup/retained.log) · [Đối chiếu nguồn lịch sử sau khi tích hợp](./evidence_20261128_p10c_arch/audit/protected_after_promotion.log)

## Phương án cần Chủ dự án quyết định

| Phương án | Căn cứ và ảnh hưởng | Rủi ro cần nghiệm thu |
|---|---|---|
| Giữ CR-P0-09 và mục tiêu 30 fps, ≤100 ms | Có thể chuyển lắp đủ CHW sang DMA. Riêng đọc ring + ghi CHW cần ít nhất 55,56 MB/s ở 30 fps. Lượt A11 đã đo 36,40 ms từ IRQ đến kết quả. | Ghép ghi hiện hành tốn thêm 504 logic và 1.021 FF whole-chip trước sửa reset, BSRAM synthesis không đổi. Diện tích DMA mới chưa đo. Phải kiểm CRC, thứ tự frame, fence và tranh chấp DDR. |
| Duyệt thay CR-P0-09 để xuất peak/candidate | Có thể bỏ 921.600 byte lưu CHW/frame, 230.400 store CPU và 28.800 beat ghi trên đường chính nếu bỏ hẳn chế độ raw. | Đổi giao diện và khả năng dựng lại raw head. Cần thiết kế mới, đo diện tích/STA và đối chứng tie-breaking, F1/G4 độc lập. |
| Tách mốc demo khỏi G2 sản phẩm | Khoảng 102,539 ms ở lượt tốt nhất tương đương 9,75 kết quả/s trong **một** khoảng đo. Mốc 12–15 fps cần 83,33–66,67 ms. | Nếu chỉ đổi tiêu chí, delta tài nguyên phần cứng là 0. Chưa đủ số đo để ký 12–15 fps. Vi phạm setup và quyền flash vẫn phải xử lý riêng. |

Không có thay đổi CR hoặc thao tác trên board trong phiên. Các số đo chưa chứng minh phải bỏ raw CHW mới đạt mục tiêu.
