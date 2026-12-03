# SoC_Camera_AI_SCNN (EyeInTheSky — SCNN Hybrid Edge-AI Camera SoC)

Dự án thiết kế hệ thống **SoC Camera AI lai SCNN–CNN (Spiking/Convolutional Neural Network Hybrid)** hướng tới xử lý thị giác máy tính tại biên (phát hiện phương tiện/người lái, nhận diện mũ bảo hiểm, định vị và đọc biển số CTC) trên nền tảng **FPGA Gowin Tang Mega 138K Pro (`GW5AST-LV138FPG676AC1/I0`)** kết hợp vi xử lý **RISC-V AE350** và luồng tổng hợp vật lý **ASIC OpenROAD**.

---

## Cấu trúc thư mục

| Thư mục | Mô tả | Tài liệu chi tiết |
|---|---|---|
| [`AI/`](./AI) | Mã nguồn huấn luyện/lượng tử hóa INT8, đồ thị SCNN/CNN cho 4 mô hình (`coarse`, `helmet`, `plate`, `ocr`), cấu hình, trọng số đóng gói và kết quả đánh giá (`eval/`). | [`AI/README.md`](./AI/README.md) |
| [`SoC_Camera_AI_FPGA/`](./SoC_Camera_AI_FPGA) | Dự án FPGA trên Sipeed Tang Mega 138K Pro: thư viện RTL canonical & P10 engine (12 PE × SIMD16, LIF execution, preprocess/crop/homography, DDR3 hub), SoC tích hợp AE350 + DVP Camera + DVI TX, firmware C, kịch bản build `gw_sh` và bộ kiểm chứng (`Verification/`). | [`SoC_Camera_AI_FPGA/README.md`](./SoC_Camera_AI_FPGA/README.md) |
| [`SoC_Camera_AI_ASIC/`](./SoC_Camera_AI_ASIC) | Luồng thiết kế vật lý RTL-to-GDSII Dual-PDK (**ASAP7 7nm** + **Sky130HD 130nm**), 5 layout GDSII trên RTL `d1_21e`, kiểm tra đa góc BC/WC STA, KLayout Foundry DRC = 0 & Netgen LVS PASS (`Report-OpenROAD-d1_21e/`), cùng bản nền trước đó (`Report-OpenROAD/`). | [`ASIC_D1_21E_MASTER_REPORT.md`](./SoC_Camera_AI_ASIC/Report-OpenROAD-d1_21e/ASIC_D1_21E_MASTER_REPORT.md) |
| [`Documents/`](./Documents) | Bộ tài liệu kỹ thuật đồng bộ: Đặc tả vi kiến trúc & hợp đồng giao tiếp mức bit (`Specification/`), Kế hoạch RTL / Kiểm chứng / Firmware (`Plan/`), Waveform VCD tương tác offline (`Report/Waveforms/`), cấu hình IP Gowin (`Config_IP_Core_Gowin/`), sơ đồ nguyên lý board (`Schematic_board/`) và báo cáo tiến độ (`Report/Progress/*.md`). | [`Documents/README.md`](./Documents/README.md) |

---

## Điểm nhấn kỹ thuật

- **Kiến trúc bộ tăng tốc lai SCNN–CNN (P10 Engine):**
  - Mảng tính toán dùng chung **12 PE × SIMD16 (192 MAC/chu kỳ)** hỗ trợ thực thi tuần tự đa đồ thị (`coarse`, `helmet`, `plate`, `ocr`, tổng cộng 84 node / ~370K tham số INT8).
  - Tích hợp khối thực thi nơ-ron xung **LIF (Leaky Integrate-and-Fire)** có trạng thái thời gian lưu trữ qua DDR cùng tiền xử lý phần cứng (`eits_p10_preprocess`: letterbox, crop ROI, biến đổi homography 4 góc).
- **Hệ thống SoC tích hợp trên FPGA:**
  - Kết nối camera DVP → bộ đệm vòng DDR3 → bộ tiền xử lý & tăng tốc P10 → CPU RISC-V AE350 (giải mã, NMS, theo vết, CTC decode) → xuất hình DVI/HDMI.
- **Kiểm chứng & Tổng hợp:**
  - Bộ kiểm chứng tự động bao gồm unit testbenches, self-checking Golden Model (`1.024/1.024` `dot16` & `129/129` full-84-node SHA-256 bit-exact), kiểm tra hợp đồng giao tiếp 3 phía (`check_icd.py`), kiểm chứng hình thức (`SymbiYosys`), CDC/RDC, độ phủ Verilator (`90,38%`) và waveform VCD trích trực tiếp (`Documents/Report/Waveforms/`).
  - **Đóng timing FPGA (`d1_21e`):** `0/184.064` vi phạm timing trên 7/7 miền clock (`1,079 W`, `Tj = 38,2 °C`), tốc độ thực thi 4 mô hình `144,54 ms` (`149×–213×` speedup so với phần mềm trên RISC-V AE350 @ 50 MHz).
  - **Thiết kế vật lý ASIC Dual-PDK trên RTL `d1_21e`:**
    - **ASAP7 7nm:** 3 GDSII hoàn chỉnh gồm `tier1_csr` (`838,7/586,6 MHz` BC/WC), `tier2_dot16` (`862,1/637,7 MHz`, `6,66 TOPS/W`) và **`tier2_numeric` 12-PE AI core (`149.587` cell, `600,8/343,8 MHz`, `35,5 mW`, `230,7 GOPS`, `6,50 TOPS/W`, `0` ORFS DRC/Antenna)**.
    - **Sky130HD 130nm (Tapeout-Ready):** 2 GDSII (`sky130_dot16` `107,2 MHz` & `sky130_csr` `78,2 MHz`) đều đạt **`0` lỗi KLayout Foundry DRC (`sky130hd.lydrc`)** và **Netgen 1.5.316 LVS PASS (`Circuits match uniquely.`, 7.341/7.341 device · 9.237/9.237 net · `VDD/VSS` khớp)**!

---

## Hướng dẫn nhanh

- **Tài liệu đặc tả & kế hoạch:** xem [`Documents/README.md`](./Documents/README.md).
- **Tổng hợp & mô phỏng FPGA:** xem [`SoC_Camera_AI_FPGA/README.md`](./SoC_Camera_AI_FPGA/README.md) và [`SoC_Camera_AI_FPGA/Verification/README.md`](./SoC_Camera_AI_FPGA/Verification/README.md).
- **Mô hình SCNN/CNN & trọng số INT8:** xem [`AI/README.md`](./AI/README.md).
