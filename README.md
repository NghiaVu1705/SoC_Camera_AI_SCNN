# SoC_Camera_AI_SCNN (EyeInTheSky — SCNN Hybrid Edge-AI Camera SoC)

Dự án thiết kế hệ thống **SoC Camera AI lai SCNN–CNN (Spiking/Convolutional Neural Network Hybrid)** hướng tới xử lý thị giác máy tính tại biên (phát hiện phương tiện/người lái, nhận diện mũ bảo hiểm, định vị và đọc biển số CTC) trên nền tảng **FPGA Gowin Tang Mega 138K Pro (`GW5AST-LV138FPG676AC1/I0`)** kết hợp vi xử lý **RISC-V AE350** và luồng tổng hợp vật lý **ASIC OpenROAD**.

---

## Cấu trúc thư mục

| Thư mục | Mô tả | Tài liệu chi tiết |
|---|---|---|
| [`AI/`](./AI) | Mã nguồn huấn luyện/lượng tử hóa INT8, đồ thị SCNN/CNN cho 4 mô hình (`coarse`, `helmet`, `plate`, `ocr`), cấu hình, trọng số đóng gói và kết quả đánh giá (`eval/`). | [`AI/README.md`](./AI/README.md) |
| [`SoC_Camera_AI_FPGA/`](./SoC_Camera_AI_FPGA) | Dự án FPGA trên Sipeed Tang Mega 138K Pro: thư viện RTL canonical & P10 engine (12 PE × SIMD16, LIF execution, preprocess/crop/homography, DDR3 hub), SoC tích hợp AE350 + DVP Camera + DVI TX, firmware C, kịch bản build `gw_sh` và bộ kiểm chứng (`Verification/`). | [`SoC_Camera_AI_FPGA/README.md`](./SoC_Camera_AI_FPGA/README.md) |
| [`SoC_Camera_AI_ASIC/`](./SoC_Camera_AI_ASIC) | Luồng thiết kế vật lý RTL-to-GDSII (Makefile, scripts, cấu hình thiết kế theo từng phân tầng và báo cáo tổng hợp trong `Report-OpenROAD/`). | [`SoC_Camera_AI_ASIC/Report-OpenROAD/GDS_PREVIEWS.md`](./SoC_Camera_AI_ASIC/Report-OpenROAD/GDS_PREVIEWS.md) |
| [`Documents/`](./Documents) | Bộ tài liệu kỹ thuật đồng bộ: Đặc tả vi kiến trúc & hợp đồng giao tiếp mức bit (`Specification/`), Kế hoạch RTL / Kiểm chứng / Firmware (`Plan/`), cấu hình IP Gowin (`Config_IP_Core_Gowin/`), sơ đồ nguyên lý board (`Schematic_board/`) và báo cáo tiến độ (`Report/Progress/*.md`). | [`Documents/README.md`](./Documents/README.md) |

---

## Điểm nhấn kỹ thuật

- **Kiến trúc bộ tăng tốc lai SCNN–CNN (P10 Engine):**
  - Mảng tính toán dùng chung **12 PE × SIMD16 (192 MAC/chu kỳ)** hỗ trợ thực thi tuần tự đa đồ thị (`coarse`, `helmet`, `plate`, `ocr`, tổng cộng 84 node / ~370K tham số INT8).
  - Tích hợp khối thực thi nơ-ron xung **LIF (Leaky Integrate-and-Fire)** có trạng thái thời gian lưu trữ qua DDR cùng tiền xử lý phần cứng (`eits_p10_preprocess`: letterbox, crop ROI, biến đổi homography 4 góc).
- **Hệ thống SoC tích hợp trên FPGA:**
  - Kết nối camera DVP → bộ đệm vòng DDR3 → bộ tiền xử lý & tăng tốc P10 → CPU RISC-V AE350 (giải mã, NMS, theo vết, CTC decode) → xuất hình DVI/HDMI.
- **Kiểm chứng & Tổng hợp:**
  - Bộ kiểm chứng tự động bao gồm unit testbenches, kiểm tra hợp đồng giao tiếp 3 phía (`check_icd.py`), kiểm chứng hình thức (`SymbiYosys`), kiểm tra CDC/RDC và độ phủ Verilator.
  - Đánh giá tổng hợp vật lý song song trên cả FPGA (Gowin EDA) và ASIC (OpenROAD).

---

## Hướng dẫn nhanh

- **Tài liệu đặc tả & kế hoạch:** xem [`Documents/README.md`](./Documents/README.md).
- **Tổng hợp & mô phỏng FPGA:** xem [`SoC_Camera_AI_FPGA/README.md`](./SoC_Camera_AI_FPGA/README.md) và [`SoC_Camera_AI_FPGA/Verification/README.md`](./SoC_Camera_AI_FPGA/Verification/README.md).
- **Mô hình SCNN/CNN & trọng số INT8:** xem [`AI/README.md`](./AI/README.md).
