# SoC_Camera_AI_SCNN (EyeInTheSky — SCNN Hybrid Edge-AI Camera SoC)

Dự án thiết kế hệ thống **SoC Camera AI lai SCNN–CNN (Spiking/Convolutional Neural Network Hybrid)** xử lý thị giác máy tính tại biên (phát hiện phương tiện/người lái, nhận diện mũ bảo hiểm, định vị 4 góc và đọc biển số OCR, điều phối đèn giao thông an toàn cứng) trên nền tảng **FPGA Gowin Tang Mega 138K Pro (`GW5AST-LV138FPG676AC1/I0`)** kết hợp vi xử lý **RISC-V AE350** và luồng thiết kế vật lý **ASIC OpenROAD Dual-PDK (ASAP7 7nm + Sky130HD 130nm)**.

---

## Cấu trúc thư mục

| Thư mục | Nội dung |
|---|---|
| [`SoC_Camera_AI_FPGA/`](./SoC_Camera_AI_FPGA/) | Mã nguồn RTL toàn chip (`src/rtl_p10/`, `src/rtl_soc/`, `src/rtl_canonical/`, `src/build_src/`, `src/ip_gowin/`, `src/constraints/`), trọng số phần cứng INT8 đóng gói (`weights/`), firmware C11 cho RISC-V AE350 (`firmware/`), bộ kiểm chứng DV 5 tầng (`Verification/`), dự án Gowin (`SoC_Camera_AI_FPGA.gprj`, `run_build_p10.sh`) và công cụ nạp/sign-off (`tools/bringup/`). |
| [`SoC_Camera_AI_ASIC/`](./SoC_Camera_AI_ASIC/) | Mã nguồn RTL chuẩn ASIC `d1_21e` (`RTL/asic_d1_21e/`), cấu hình và kịch bản luồng OpenROAD Dual-PDK (`designs_d1_21e/run_tier.sh`, `scripts/`), kết quả STA/DRC/LVS và 5 ảnh layout GDSII (`Report-OpenROAD-d1_21e/`). |

---

## Điểm nhấn kỹ thuật (`d1_21e`)

- **Động cơ gia tốc AI SCNN–LIF (0 dấu phẩy động):**
  - Một đường ống phần cứng dùng chung **12 PE × SIMD16 (192 MAC/chu kỳ)**, tầng lượng tử hóa gập **2-lane Folded RNE** (giảm 55% DSP, 0 sai lệch bit) và **12 làn nơ-ron xung LIF** (chỉ dịch phải 3 bit, cộng và so ngưỡng) thực thi luân phiên trọn bộ 4 mô hình INT8 (84 node, 370.438 tham số).
  - Khối tiền xử lý phần cứng **PRE2x HW** thu nhỏ letterbox 2:1 trong **15,51 ms** (nhanh 5,66×), kết hợp khối điều khiển đèn an toàn cứng `eits_p10_traffic` ở cấp RTL.
- **Đóng timing toàn chip FPGA (`GW5AST-LV138FPG676AC1/I0`):**
  - **0 / 184.064** vi phạm Setup/Hold trên cả 7/7 miền xung nhịp, **360/360** đường AHB64 CDC đạt sạch phân tích SDF (`+14,343 ns`), công suất toàn SoC **1,079 W** (`Tj = 38,19 °C`).
  - Thực thi trọn chuỗi 4 mô hình trong **144,54 ms** @ 50 MHz — tăng tốc **149×–213×** so với chạy phần mềm C trên RISC-V AE350 cùng chip.
- **Kiểm chứng đa tầng (DV 5 tầng):**
  - Khớp từng bit **129/129** tệp đầu ra SHA-256 trên toàn bộ 84 node (`1.024/1.024` `dot16`, `15.942/15.942` Compute Array), **9/9** bài kiểm chứng hình thức Formal (`yosys-smtbmc`), **37.533** ca kiểm tra an toàn đèn, **204/204** ICD, độ phủ dòng Verilator **90,38%**.
- **Thiết kế vật lý ASIC Dual-PDK (OpenROAD / KLayout / Magic / Netgen):**
  - **ASAP7 7nm:** 3 layout GDSII ([xem ảnh GDSII](./SoC_Camera_AI_ASIC/Report-OpenROAD-d1_21e/gds_previews/)) gồm `tier1_csr` (`838,7 / 586,6 MHz` BC/WC), `tier2_dot16` (`862,1 / 637,7 MHz`, `6,66 TOPS/W`) và **`tier2_numeric` 12-PE SCNN Core** (`149.587` cell, `360×360 µm`, `600,8 / 343,8 MHz` BC/WC, `35,5 mW`, `230,7 GOPS`, `6,50 TOPS/W`, `0` ORFS DRC/Antenna).
  - **Sky130HD 130nm:** 2 layout GDSII (`sky130_dot16` `107,2 MHz` và `sky130_csr` `78,2 MHz`) đạt **`0` lỗi KLayout Foundry DRC (`sky130hd.lydrc`)**; khối `sky130_dot16` vượt qua **[Netgen 1.5.316 LVS PASS](./SoC_Camera_AI_ASIC/Report-OpenROAD-d1_21e/sky130_dot16/lvs/lvs_netgen_cell.rpt)** (`Circuits match uniquely.`, `7.341/7.341` linh kiện, `9.237/9.237` net, khớp 100% `VDD/VSS`).
