# Verification — môi trường DV của EyeInTheSky SoC Camera AI

Môi trường kiểm chứng chạy lại được, gắn với **RTL trong `../src/`** (bản chụp 10/11/2026). Mọi DV đã làm trong cây
`EyeInTheSky_Next` được sao chép **nguyên văn từng byte** vào đây và chạy lại trên RTL ở thư mục này. Kế hoạch gốc:
`../../Documents/Plan/Verification/EITS_Verification_Plan_20261110.*`; trạng thái từng việc: `VERIFICATION_STATUS.md`.

## 1. Cấu trúc

| Thư mục / tệp | Nội dung | Nguồn |
|---|---|---|
| `bin/eits_dv` | bộ điều khiển (zsh): `unit coverage soc fw pincheck lint pins cdc mutation packing preproc variants tblint p10 p10lint all recollect` | mới |
| `unit/` | **36 unit TB** + `run_unit_tb.sh` (+ `gen_vectors.py`, TB `eits_lif_serial_join`) | `hardware/fpga/tb/` + 11 TB P10 mới |
| `soc_sim/` | 17 TB tích hợp SoC, models thay IP hãng, 5 script chạy, `lint_v2.sh` | `hardware/fpga/soc/sim/` |
| `p10/` | **11 TB độc lập** cho RTL P10: ABI+host APB, drain, seq, DDR 100k, add_gen, up2x, mean6, mean2, traffic, event, **add_pair full**; `run_p10_tb.sh` | mới (DV-owned, không dùng `src/rtl_p10/tb/`) |
| `oracle/` | oracle Python bit-exact (requant, LIF, packing ROWS192/PARAM_G12/LIF, preprocess reference), chỉ dùng thư viện chuẩn | `scripts/` + mới |
| `firmware_host/` | firmware `ae350_smoke` + host test (`make host-test`) | `firmware/target/ae350_smoke/` |
| `csr_docs/` | 3 tài liệu CSR mà `check_regs.py` đối chiếu với `eits_regs.h` | `hardware/fpga/soc/*.md` |
| `soc_flow/pin_check.py` | kiểm tĩnh bộ ràng buộc chân + selftest 19 mutant | `hardware/fpga/soc/flow/` |
| `analysis/` | `cdc_rdc_check.py`, `lint_roots.py`, `check_pins.py`, `module_coverage.py`, `mutation_lif_serial_join.py`, `gen_screen_tb.py`, `gen_controller_smoke_tb.py` | `cdc_rdc_check.py` sao chép từ repo; các tệp còn lại **mới** |
| `pins/` | SHA-256 kỳ vọng: 8 file RTL ghim, 40 file RTL canonical, `prim_sim.v` | tạo từ repo lúc sao chép |
| `docs/dv_history/` | nhật ký DV 12 phase, EVIDENCE E01–E40, báo cáo Q5 (TB/CDC/RDC), log bằng chứng Q5 | `reports/rtl_dv_20261109/` |
| `results/` | kết quả các lần chạy (chỉ văn bản: log, bảng tóm tắt) | tạo bởi `eits_dv` |
| `PROVENANCE.txt`, `MANIFEST_SHA256.txt` | nguồn gốc và SHA-256 của mọi tệp trong thư mục | — |

## 2. Cách chạy

```sh
cd "<...>/SoC_Camera_AI_FPGA/Verification"
bin/eits_dv unit        # 46 lượt: 36 TB + 10 biến thể (GG/LEGACY/STALLS)     ~4 phút
bin/eits_dv coverage    # phủ module trực tiếp/gián tiếp so với 11 việc mở
bin/eits_dv soc         # tích hợp SoC: engine, exts, soc, fw, V2 quick, bench video, camera, variant   ~20 phút
bin/eits_dv fw          # firmware host-test
bin/eits_dv pincheck    # ràng buộc chân + selftest
bin/eits_dv lint        # Verilator -Wall + Yosys trên 25 module gốc
bin/eits_dv pins        # SHA 8 file ghim, 40 file canonical, prim_sim.v
bin/eits_dv cdc         # 0 negedge + cấu trúc clock/reset của lif_serial_join
bin/eits_dv mutation    # 20 mutant của lif_serial_join so với TB_LIFJOIN
bin/eits_dv packing     # ROWS192/PARAM_G12/LIF_CFG2944 bit-exact + SHA manifest
bin/eits_dv preproc     # reference preprocess (Q0.8/RNE/pad128/gray/Q16.16) self-test
bin/eits_dv variants    # Verilator/Yosys cho dot16_ns và requant_ar4_ns
bin/eits_dv tblint      # Verilator --timing cho 13 TB P10 + closure DUT
bin/eits_dv p10         # 11 TB P10 độc lập (ABI/host APB, drain, seq, DDR 100k, P8-06/07/08, add_pair full)
bin/eits_dv p10lint     # Verilator --timing cho 11 TB P10
bin/eits_dv p10cov      # bản đồ phủ 18 module P10 (closure)
eits_dv all             # tất cả các lệnh trên
bin/eits_dv soc --full  # thêm ma trận V2 đủ hình học (nhiều giờ CPU)    bin/eits_dv soc --v1   # thêm top camera V1 (dài)
```

Biến môi trường: `EITS_SRC` (mặc định `../src`), `EITS_DV_OUT` (mặc định `/tmp/eits_dv_<stamp>`). Lệnh trả mã khác 0 nếu có
lượt nào không PASS. `bin/eits_dv recollect <OUTDIR> [nhãn]` chép log văn bản của một lần chạy trước vào `results/`.

## 3. Cách hoạt động

- Sản phẩm build và log nằm ở `$EITS_DV_OUT` **ngoài** thư mục này (đúng nguyên tắc "log ngoài repo"); chỉ log văn bản và bảng
  tóm tắt được chép vào `results/`. Không có `.vvp` hay netlist nào trong iCloud.
- Các script DV gốc giữ **nguyên văn** (chúng giả định bố cục repo và dùng `${0:A:h}`); riêng `unit/run_unit_tb.sh` được mở rộng
thêm closure cho TB P10 (không đổi hành vi 31 lượt cũ). Vì vậy `eits_dv` dựng một "root phản chiếu"
  trong `$EITS_DV_OUT/root`: sao chép thật `unit/`, `soc_sim/`, `oracle/`, `firmware_host/`, `csr_docs/`, `soc_flow/`, còn thư mục RTL
  là symlink về `../src/{rtl_canonical,rtl_soc,rtl_bisect,rtl_variants,ip_gowin,constraints}`. Symlink chỉ tồn tại trong `/tmp`,
  không có symlink nào trong iCloud (iCloud Drive không đồng bộ symlink đáng tin).
- Model DPB/SP (`prim_sim.v`) lấy từ GowinIDE cài sẵn (`/Applications/GowinIDE.app/.../simlib/gw5a/prim_sim.v`, đường dẫn mã cứng
  trong `run_unit_tb.sh`); **không sao chép vào thư mục này** vì bản quyền hãng. Thiếu tệp hoặc lệch SHA thì `pins` báo lỗi.
- `cdc_rdc_check.py` không quote đường dẫn, nên `eits_dv cdc` chép đầu vào sang `/tmp` (không dấu cách) trước khi gọi.

## 4. Công cụ

Icarus Verilog 13.0, Verilator 5.050, Yosys 0.67+post, Python 3 (chỉ thư viện chuẩn), `cc` (firmware host-test), `make`,
macOS `sandbox-exec` không cần ở đây. Phiên bản thực tế ghi ở `PROVENANCE.txt` và `results/*/`.

## 5. Nguồn gốc và tính toàn vẹn

- DV sao chép từ `EyeInTheSky_Next` (HEAD `3aafb019` + thay đổi chưa commit ngày 10/11/2026, gồm TB `eits_lif_serial_join`).
  Kiểm tra `diff -rq` giữa repo và bản sao: **0 khác biệt** cho `unit`, `soc_sim`, `firmware_host`, `docs/dv_history`; `oracle`, `csr_docs`,
  `soc_flow/pin_check.py` giống từng byte.
- RTL trong `../src/rtl_canonical`: **8/8 file ghim SHA và 40/40 file canonical khớp** `pins/`.
- `MANIFEST_SHA256.txt` băm mọi tệp trừ `results/`; muốn biết DV có bị sửa không: `cd` vào thư mục này rồi `shasum -a 256 -c MANIFEST_SHA256.txt`. Tệp do
  môi trường này **thêm** (không phải bản sao từ repo): `bin/eits_dv`, `analysis/{lint_roots,check_pins,module_coverage,mutation_lif_serial_join,gen_screen_tb,gen_controller_smoke_tb}.py`, `analysis/lint_p10_tbs.sh`,
  `oracle/{check_packing,preprocess_ref}.py`, 11 TB P10 trong `unit/`, 11 TB P10 trong `p10/`, `pins/`, `README.md`, `VERIFICATION_STATUS.md`, `results/`. Manifest được
  **tái tạo ngày 10/11/2026 sau Phase 1** để phủ các tệp mới; `unit/run_unit_tb.sh` được mở rộng closure cho TB mới
  (không đổi hành vi 31 lượt cũ).

## 6. Giới hạn (nêu thẳng)

1. Mô hình IP thay thế (AE350, DDR3, VFB, DVI, PLL) **không chứng minh hành vi IP thật**; không có board, firmware thật chạy trên chip,
   không soak, không flash.
2. RTL P10 đã có `P8-01/02/03_READY` và P8-06/07/08 RTL+TB, nhưng **chưa có `TOP_READY`**: `eits_engine_top_full` mới là skeleton 1-slice, `eits_soc_top_p10` chưa có. Vì vậy **chưa có integration smoke end-to-end**, chưa kiểm 4 graph, chưa đo G1/G2/G3.
3. **Đã có TB cho 11 module từng trống** (P10 Phase 1). Chất lượng: `mean96_service_frontend` full session;
   `mean96_adapter` 5/10 stage; 3 controller lớn (`conv_tile_controller`, `conv_parent_adapter`,
   `add_pair_controller`) mới **smoke** admission/guard (riêng `add_pair` đã có **full 2.715 check**
   trong `p10/`); 6 screen là pass-through equivalence. Luồng hợp lệ đầy đủ của 2 controller còn lại và
   STORE..RESULT của adapter cần top P10. P8-06/07/08 có TB độc lập
   (ADD_GEN/UP2X/mean6/mean2/traffic/event); P8-04 preprocess chưa có RTL (CR-P0-02 PENDING).
4. Không có coverage tool: "phủ module" ở đây nghĩa là module được biên dịch trong closure của một TB, **không phải** code hay functional
   coverage. Không có SVA/formal, không có STA/P&R trong thư mục này (chúng nằm ở `../` và do Gowin chạy).
5. Hằng địa chỉ word trong TB `eits_lif_serial_join` chép từ bảng RTL (kiểm nhất quán, không phải oracle độc lập); số học RQ/LIF trong TB
   đó dùng mô hình băm (số học đã có TB riêng).
6. `soc --full` (V2 đủ hình học, 2.317 check, ~9.339 s CPU theo kế hoạch) và `--v1` không được chạy lại trong lần dựng này.
7. Preprocess chỉ có reference Python + self-test; **chưa có RTL** nên chưa thể bit-exact RTL. Golden
   `hw_handoff_v1` không có trong project → VI-09 BLOCKED.
8. iCloud Drive đồng bộ mọi tệp ghi vào đây; `results/` chỉ chứa văn bản và nhỏ (vài MB).
