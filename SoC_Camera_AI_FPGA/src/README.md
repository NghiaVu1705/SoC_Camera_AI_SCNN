# src — nguồn RTL và constraint của dự án Gowin

| Thư mục | Vai trò |
|---|---|
| `build_src/` | **Bộ nguồn được biên dịch** bởi `SoC_Camera_AI_FPGA.gprj`: 56 tệp Verilog + `eits_soc.cst` + `eits_soc.sdc` của ảnh V2B e50 (top `eits_soc_top_v2`, engine 50 MHz, `HAS_ENGINE=1`, DDR3 SHELL, camera PMOD) |
| `rtl_canonical/` | Bản sao đầy đủ 40 tệp RTL canonical từ `hardware/fpga/rtl/` (50 module, 60 điểm instantiate); dùng làm archive/đối chiếu, không phải tất cả đều reachable trong ảnh V2B |
| `rtl_soc/` | Bản sao đầy đủ `hardware/fpga/soc/rtl/**` (top V0/V1/V2, engine top, camera, video, `seq_shell`, `seq_min`, clock/reset, bus/CSR) |
| `ip_gowin/` | Bản sao `hardware/fpga/ip/gowin/**` (AE350, PLL, DDR3, VFB, DVI TX, camera line buffer) |
| `constraints/` | Toàn bộ CST/SDC nguồn + bản mở rộng `eits_soc.cst`/`eits_soc.sdc` dùng trong build |
| `rtl_variants/` | Biến thể timing/thử nghiệm từ `hardware/fpga/soc/rtl_variants/` (archive, không biên dịch trong ảnh này) |
| `rtl_bisect/` | `eits_engine_stub.v` và nguồn bisect từ `hardware/fpga/soc/rtl_bisect/` (archive) |
| `model/` | Layer program, slice job CSR, contract, manifest của 4 model (xem `model/README.md`); **trọng số ở `../weights/`** |
| `../firmware/` | Firmware nguồn AE350 smoke test + binary `eits_smoke_v2.bin` (xem `../firmware/README.md`) |
| `board/` | Bitstream `eits_soc.fs/.bin`, firmware nạp board, hướng dẫn nạp (xem `board/README.md`) |
| `MANIFEST_SHA256.txt` | SHA-256 của các tệp nguồn/constraint đã liệt kê |

Trọng số model nằm ở `SoC_Camera_AI_FPGA/weights/` (ngoài `src/`), có `weights/README.md` và `weights/SHA256SUMS.txt`.

Nguồn được tạo từ cây làm việc `EyeInTheSky_Next` ngày 10/11/2026. Bộ `build_src`
khớp từng byte với thư mục `src/` do `hardware/fpga/soc/flow/run_soc.sh` tạo ở chế độ
dry-run với cấu hình V2B e50. Xem `../BUILD_REPORT.md` để biết kết quả build.
