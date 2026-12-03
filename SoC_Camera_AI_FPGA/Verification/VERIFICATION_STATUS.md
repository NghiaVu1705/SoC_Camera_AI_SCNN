# VERIFICATION_STATUS — truy vết Kế hoạch kiểm chứng ↔ môi trường DV ↔ kết quả chạy lại (10/11/2026)

**Cập nhật phiên P10 (10/11/2026, tối):** 11 module từng trống đã có TB; xem §7. Unit nay 46 lượt /
23.763.846 check; coverage closure 50/50. `src/rtl_p10/` đã có; RTL báo `P8-01/02/03_READY`
(và P8-06/07/08 RTL+TB), **chưa có `TOP_READY`**. Phase 2/3 DV đã làm một phần (§8); Phase 4–5 BLOCKED.

Nguồn kế hoạch: `../../Documents/Plan/Verification/EITS_Verification_Plan_20261110.tex` (102 việc, 67 đã làm theo kế hoạch). Đặc tả
(`Specification/…tex`) và Kế hoạch RTL (`Plan/RTL/…tex`) được đối chiếu ở các mục liên quan (§3). Kết quả dưới đây là **[ĐO] chạy lại ngày
10/11/2026 trên RTL ở `../src/`** bằng `bin/eits_dv`; log văn bản ở `results/<lớp>_20261110/`. Ký hiệu: ✔ chạy lại PASS; ○ không chạy lại
(lý do ghi); ✗ việc còn mở (không có DV); ★ lệch với tài liệu.

## 1. Truy vết theo từng việc của kế hoạch

### Môi trường (V0)
| ID | Kế hoạch | Chạy lại | Bằng chứng |
|---|---|---|---|
| V0-01 Runner unit TB | ✔ | ✔ | `unit/run_unit_tb.sh`; `eits_dv unit`: **46/46 PASS, 23.763.846 check** (`results/run_20261110_190947_unit`) |
| V0-02 Model DPB/SP | ✔ | ✔ | `prim_sim.v` của GowinIDE: SHA `7db6e995…f85d` MATCH (`results/pins_20261110`); không sao chép vào đây |
| V0-03 Sinh vector | ✔ | ✔ | `gen_vectors.py` chạy trong `TB_REQUANT` và `TB_LIF`, 24.031 / 24.121 check |
| V0-04 Log ngoài repo | ✔ | ✔ | build ở `$EITS_DV_OUT` (`/tmp`), `results/` chỉ chứa văn bản |
| V0-05 Kỷ luật TB | ✔ | ✔ | cả 31 lượt in `TB_*: PASS checks=N errors=0` |
| V0-06 Runner/model SoC | ✔ | ✔ | `eits_dv soc`: mọi runner rc 0 (§ tích hợp) |

### Unit TB 50 module (`eits_dv coverage`, `results/coverage_20261110`)
Kế hoạch: 39 phủ / 11 trống. **Phiên P10: 50/50 phủ (C=36, G=14), uncovered=0**
(`results/run_20261110_190407_coverage`). 11 module từng trống nay có TB (5 controller + 6 screen);
chất lượng từng TB ghi ở §7. "Phủ" = module được biên dịch trong closure của TB, **không** phải
coverage đo bằng công cụ.

### Số học (VN)
| ID | Kế hoạch | Chạy lại | Bằng chứng |
|---|---|---|---|
| VN-01 Requant oracle (315.606 vector, RNE 0..55) | ✔ | ○ một phần | TB_REQUANT 24.031 check + variant requant 503.194 đầu ra, 60.280 ties, 0 sai lệch; con số 315.606 vector không được in ra bởi runner nên không đối chiếu theo tên |
| VN-02 Requant TB | ✔ | ✔ | TB_REQUANT 24.031 |
| VN-03 LIF | ✔ | ✔ | TB_LIF (lane) 24.121; lif_state_store 230.869 / GG1 230.897 / legacy 230.869; TB_LIFV 1.201 |
| VN-04 ADD/MEAN | ✔ | ✔ | TB_ADD 6.006 + TB_MEAN 134 |
| VN-05 dot/MAC/array | ✔ | ✔ | TB_DOT16 5.010 + TB_MAC 48 + TB_ARRAY 3 |
| VN-06 8 file ghim SHA | ✔ | ✔ | `pins`: 8/8 MATCH, 40/40 canonical MATCH |

### Bộ điều khiển (VC)
| ID | Kế hoạch | Chạy lại | Ghi chú |
|---|---|---|---|
| VC-01 conv_tile_controller | ✗ | △ | TB smoke: lỗi cmd→code 1, plan→code 4, F/K; **chưa** 18 pha/4 profile/RQ 0..7 (`unit/eits_conv_tile_controller`, 5 check) |
| VC-02 conv_parent_adapter | ✗ | △ | TB smoke: proof-only→code 1, release→code 6, F/K; **chưa** 4 pha/PROOF 2549 bit/T·K≤1024 (`unit/eits_conv_parent_adapter`, 5 check) |
| VC-03 add_pair_controller | ✗ | ✔ | **full 2.715 check**: 1962-bit config, 128 pair, 7 slot×780 bit, 2 source half + 2 RQ/pair, 256/256/256/256, 128 write, clamp/tag/pixel/done; `p10/tb_p10_add_pair` |
| VC-04 lif_serial_join | ✔ (11.368.395) | ✔ | ★ TB_LIFJOIN nay **11.368.440** check mỗi lượt (GG=0 và GG=1): TB được bổ sung kiểm tra 36 output chặn bởi `rst_n` sau khi kế hoạch được viết |
| VC-05 mean96_service_frontend | ✗ | ✔ | **full session**: 432 dense/288 mean-in/8 mean-out/96 store/publish/release/result + 3 lỗi Begin/Cert; 1.259 check |
| VC-06 mean96_adapter | ✗ | △ | 5/10 stage (BEGIN..MEAN) + lỗi authority code 4 + pool code 3; STORE..RESULT cần mô hình hub-native; 117 check |
| VC-07 mean96_authority_ledger | ✔ | ✔ | TB_LEDGER 21 check (fail-closed) |

### Tích hợp SoC (VI) — `eits_dv soc`, `fw`, `pincheck`
| ID | Kế hoạch | Chạy lại | Bằng chứng |
|---|---|---|---|
| VI-01 V2 quick sim | ✔ 26 hàng, 2.312 | ✔ | `run_v2_sim.sh quick`: **26/26 PASS, 2.312 check** |
| VI-02 V2 full sim | ✔ 26 hàng, 2.317 | ○ | không chạy lại (~9.339 s CPU theo kế hoạch); `eits_dv soc --full` có sẵn |
| VI-03 10 bench video/DDR/VID | ✔ 10/10 | ✔ | `run_vid_unit.sh`: **10/10 PASS** (tổng 49.065.144 check) |
| VI-04 V0/V1/camera | ✔ | ✔ một phần | engine 13.807; exts 3×424; soc top 4×212 (ENGINE_MHZ 100/80/67/25); fw-jobs 27.457; camera 8.657; variant requant 0 sai lệch; lint V2 (shell, min) rc 0. Top camera V1 dài (`--v1`) không chạy lại |
| VI-05 Pin check | ✔ 121 chân, 19/19 | ✔ | `pin_check.py` "all checks passed" (gồm kiểm `eits_vid.cst` chứa nguyên văn các dòng của tệp tiền nhiệm, 146 câu lệnh; tệp đó đọc từ đường dẫn mặc định của script ngoài thư mục này); selftest **19/19 mutant bị bắt**. Công cụ còn in các `NOTE` (bank 2 TLVDS, 17 chân có chức năng cấu hình dùng làm I/O thường, 20 chân clock/PLL/test dùng như I/O) |
| VI-06 Firmware register tests | ✔ | ✔ | `make host-test`: **ALL PASS**; `check_regs` 157 mục, 0 sai lệch; VID-TESTS 1.324 check |
| VI-07 Top P10 smoke | ✗ | ✗ | chưa có top engine đầy đủ |
| VI-08 4 graph end-to-end | ✗ | ✗ | — |
| VI-09 Golden từng node | ✗ | ✗ | — |
| VI-10 Fault/reset/watchdog (job lifecycle) | ✗ | ✗ | — |

### Lint (VL) — `eits_dv lint`
| ID | Kế hoạch | Chạy lại | Bằng chứng |
|---|---|---|---|
| VL-01 Verilator 25 gốc | ✔ 22/25 | ✔ | **22/25 sạch**; 3 gốc còn lại đúng như kế hoạch: `mean96_adapter` 8 cảnh báo (6 UNUSEDSIGNAL, 2 PINCONNECTEMPTY), `mean96_authority_ledger` 33 (UNUSEDSIGNAL), `source_hub_guarded_screen` 36 PINMISSING |
| VL-02 Yosys 25 gốc | ✔ 25/25 | ✔ | **25/25 rc 0, 0 vấn đề `check`** |
| VL-03 iverilog compile | ✔ | ✔ | closure từng TB biên dịch trong runner (`-Wall`) |
| VL-04 Screen hub 36 PINMISSING | ✗ | ✗ | tái hiện đúng 36 PINMISSING, vẫn mở |
| VL-05 Warning mean96 | ✗ | ✗ | tái hiện 33 và 8 cảnh báo, vẫn mở |
| VL-06 8 pin SHA | ✔ | ✔ | như VN-06 |

Ghi chú phương pháp: với các gốc dùng SP/DPB, cảnh báo `SYNCASYNCNET` trên chân địa chỉ do **model vendor** sinh ra và không được tính; Yosys chỉ
nạp phần module SP/DPB cắt từ `prim_sim.v` dưới dạng blackbox (Yosys không phân tích được toàn bộ file). RTL đặt `RESET_MODE("SYNC")` ở cả 5 chỗ
dùng primitive.

### CDC/RDC (VD) — `eits_dv cdc`, `mutation`
| ID | Kế hoạch | Chạy lại | Bằng chứng |
|---|---|---|---|
| VD-01 Q5 TB 5760 retire | ✔ | ✔ | xem VC-04; **20/20 mutant bị bắt, 0 sống** (gồm RTL async cũ: ca glitch `rst_n` và ca reset giữa hai cạnh clock đều bắt được độc lập) |
| VD-02 Q5 CDC/RDC | ✗ | ✔ ★ | **đã làm**: 0 `negedge` trong 40 file; `lif_serial_join` 24 `$dff`, 0 `$adff`, 0 latch, mọi CLK = `clk`, `rst_n` không chạm chân CLK/async; 36 output chặn tổ hợp bằng `rst_n` (danh sách trong TB khớp netlist 36/36). Waiver và constraint: `docs/dv_history/Q5_TB_CDC_RDC.md` §4 |
| VD-03 V2 CDC audit V2A-SHELL | ✔ (08/11) | ○ | audit lịch sử, không có DV tự động ở đây |
| VD-04 V2B/MIN CDC audit | ✗ | ✗ | — |
| VD-05 RDC reset-domain | ✗ | ✗ | còn mở: RDC `ledger_cold_reset_n` và cây reset toàn chip |
| VD-06 SVA/formal | ✗ | ✗ | không có công cụ formal trong môi trường |

### Coverage (VW) và hồi quy/signoff (VR)
| ID | Kế hoạch | Chạy lại | Ghi chú |
|---|---|---|---|
| VW-01..05 | ✗ | ✗ | không có coverage tool; `coverage` chỉ cho bản đồ phủ module theo closure |
| VR-01 Unit regression | ✔ 31 lượt, 12.249.131 | ✔ ★ | **46 lượt, 0 lỗi, 23.763.846 check** (`results/run_20261110_190947_unit`); baseline 31 lượt = 23.617.558 |
| VR-02 Nightly/CI | ✗ | ✗ | `eits_dv all` là điểm vào duy nhất; chưa có lịch chạy |
| VR-03 Release regression + Gowin | ✗ | ✗ | Gowin không chạy trong môi trường DV này |
| VR-04 DV signoff | ✗ | ✗ | — |
| VR-05 G1/G2/G3 | ✗ | ✗ | cần top đầy đủ |
| VR-06 Evidence index | ✔ | ✔ | `docs/dv_history/`, `results/INDEX.md` |

## 2. Hai con số lệch với tài liệu (không sửa tài liệu)
1. **Unit regression**: tài liệu ghi 12.249.131 check; chạy lại cho **23.617.558** cho 31 lượt. Hai bộ 31 lượt có thành phần khác nhau: bộ này gồm
   25 TB mặc định + 6 biến thể (trong đó `lif_serial_join` GG=1), và `TB_LIFJOIN` nay mỗi lượt 11.368.440 check. 29 lượt không phải của
   `lif_serial_join` có tổng **880.678**, khớp con số đã báo trong repo. Tôi không đối chiếu được chính xác thành phần của 12.249.131.
2. **TB_LIFJOIN**: tài liệu ghi 11.368.395 check; nay 11.368.440 (TB mở rộng thêm kiểm tra `gated_all` cho 36 output chặn bởi `rst_n`).

## 3. Đối chiếu RTL ↔ đặc tả/kế hoạch (những gì đã đọc)
Đã đọc **toàn bộ** Kế hoạch kiểm chứng; với Đặc tả và Kế hoạch RTL đã đọc mục lục, các mục "Kiểm chứng", "Clock, reset và CDC", Q5/`lif_serial_join` và
các bảng bằng chứng, chưa đọc từng dòng toàn văn.

Bảng "Bằng chứng hiện có" của Đặc tả (chương Kiểm chứng) được chạy lại và **khớp** ở: 39/50 module và 11 module trống (đúng danh sách); numeric
(requant 24.031, LIF 24.121, dot16 5.010, MAC 48, array 3); 8/8 pin; lint 22/25 với ledger 33, adapter 8, hub screen 36 PINMISSING; Yosys 25/25;
V2 sim 26/26 với 2.312 check; V2 unit bench 10/10. **Không chạy lại**: V2 full sim (2.317), Gowin V2B 50 MHz (STA, bitstream), board.

Lỗi thời trong tài liệu, do công việc xong sau khi tài liệu được viết:
- Đặc tả (dòng ~1176, 1198, 1207) và Kế hoạch RTL (P7-08): "Q5 còn CDC/RDC" / `\notdone` → CDC/RDC đã làm (VD-02); P7-07 và VC-04 ghi 11.368.395 → 11.368.440.
- Đặc tả dòng ~932: "xác nhận top cấp `rst_n` đồng bộ với `clk` là điều kiện còn lại của Q5" khớp CONSTRAINT-Q5-1 (`docs/dv_history/Q5_TB_CDC_RDC.md` §4); điều kiện này thuộc tích hợp cấp top, chưa có DV vì chưa có top.
- Đặc tả mô tả `eits_lif_serial_join` là reset **đồng bộ** (Q5, nhánh A): nhất quán với RTL (0 flop async, 0 `negedge`).
- README của `reports/rtl_docs_build_20261110` ghi Kế hoạch kiểm chứng 22 trang; PDF thực tế 17 trang (khớp `Documents/README.md`).

## 4. Việc mở ưu tiên (theo kế hoạch D1–D6)
D1: 5 controller/mean96 — **đã có TB**, nhưng 3 controller lớn mới smoke và adapter mới 5/10 stage;
cần luồng hợp lệ đầy đủ khi có top P10 (xem §7). D2: 6 screen — **đã có TB pass-through**, hết
36 PINMISSING ở mức biên dịch TB; lint RTL vẫn 36 PINMISSING. D3: đã xong phần Q5; còn RDC cấp top.
D4–D6 cần top P10.

## 7. Phiên P10 — Phase 1 (10/11/2026 tối)

### 7.1 Việc đã làm và bằng chứng

| Việc | Lệnh | Kết quả | Bằng chứng |
|---|---|---|---|
| Unit 46 lượt | `bin/eits_dv unit` | 46/46 PASS, 23.763.846 check | `results/run_20261110_190947_unit/` |
| Coverage closure | `bin/eits_dv coverage` | 50/50 (C=36, G=14) | `results/run_20261110_190407_coverage/` |
| Pin SHA | `bin/eits_dv pins` | 8/8 + 40/40 + prim_sim MATCH | `results/run_20261110_190407_pins/` |
| Lint canonical | `bin/eits_dv lint` | 22/25 Verilator sạch, 25/25 Yosys | `results/run_20261110_190420_lint/` |
| Packing bit-exact | `bin/eits_dv packing` | 743 check, 0 lỗi | `results/run_20261110_190407_packing/` |
| Preprocess reference | `bin/eits_dv preproc` | 21 check, 0 lỗi | `results/run_20261110_190408_preproc/` |
| Variant lint | `bin/eits_dv variants` | Verilator/Yosys rc0; 3 warning NS mỗi file là giới hạn đã biết | `results/run_20261110_190418_variants/` |

### 7.2 Mười một module từng trống

| Module | TB | Check | Mức |
|---|---|---:|---|
| `conv_tile_controller` | `unit/eits_conv_tile_controller` | 5 | smoke (reset, cmd code 1, plan code 4, F/K) |
| `conv_parent_adapter` | `unit/eits_conv_parent_adapter` | 5 | smoke (reset, proof code 1, release code 6, F/K) |
| `add_pair_controller` | `unit/eits_add_pair_controller` | 5 | smoke (reset, schema code 1, numeric-ref code 2, F/K) |
| `mean96_service_frontend` | `unit/eits_mean96_service_frontend` | 1.259 | full session + 3 lỗi |
| `mean96_adapter` | `unit/eits_mean96_adapter` | 117 | 5/10 stage + 2 lỗi; STORE..RESULT cần hub-native |
| 6 `*_guarded_screen` | `unit/eits_*_guarded_screen` | 16.692–37.236 | pass-through screen↔child mọi output, F/K/F+K/recovery |
| `dot16_ns` STALLS=0/1 | `unit/eits_dot16_ns` | 195 / 6 | bit-exact; STALLS=1 giới hạn đã biết |
| `requant_ar4_ns` STALLS=0/1 | `unit/eits_requant_ar4_ns` | 241 / 5 | bit-exact; STALLS=1 giới hạn đã biết |

### 7.3 Điều kiện còn thiếu (không phải PASS giả)

- 3 controller lớn: chưa có luồng hợp lệ 18 pha/4 profile, 4 pha/PROOF, 7 slot;
  cần COMMAND/PROOF/descriptor của top P10.
- `mean96_adapter`: chưa qua STORE..RESULT vì cần mô hình `hub_raw_native`/
  `hub_actual_native` thật; RTL báo `previous_bad` với mô hình TB đơn giản.
- Golden `hw_handoff_v1` không có → VI-09 BLOCKED.
- `src/rtl_p10/` không có; `RTL_STATUS.md` rỗng → Phase 2–5 BLOCKED.
- Chưa có line/toggle/functional coverage tool; VW-01/02/04/05 vẫn mở.

### 7.4 Lệnh mới

`bin/eits_dv packing`, `bin/eits_dv preproc`, `bin/eits_dv variants`; `unit` nay
46 lượt. `all` đã gồm packing/preproc. Ba script sinh/kiểm mới nằm trong
`analysis/` và `oracle/` và có thể chạy lại độc lập.

## 8. P10 DV Phase 2–3 (10/11/2026 tối muộn)

RTL báo `P8-01_READY`, `P8-03_READY` (Phase 1) và `P8-02_READY` (Phase 2);
P8-06/07/08 RTL+TB đã xong nhưng chưa `TOP_READY`. DV viết TB độc lập trong
`p10/` (không dùng TB của RTL agent trong `src/rtl_p10/tb/`).

| TB | Phạm vi | Check | Bằng chứng |
|---|---|---:|---|
| `tb_p10_abi` | descriptor/K−1/CRC/param/CSR/FAULT/PLIC + **APB HOST window CR-P0-01** | **517** | `results/run_20261110_194250_p10` |
| `tb_p10_drain` | head 32 B/CRC-32/ring/≤6144 B/fault 0x08 | 72 | như trên |
| `tb_p10_seq` | LOAD→LOADED→COMPUTE, output_retired, wload_error 0x09 | 14 | như trên |
| `tb_p10_ddr` | 5 client, DMA/AHB64, 100.001 cycle, credit, fairness | 200.632 | như trên |
| `tb_p10_add_gen` | C=24/48/128, mask nhóm cuối, clamp, CR-P0-03 r2 | 134 | như trên |
| `tb_p10_up2x` | 2×2 nearest, row/col/last, backpressure | 326 | như trên |
| `tb_p10_mean6` | 96 kênh/36 mẫu, mask/tag/done | 132 | như trên |
| `tb_p10_mean2` | 128 kênh/2 mẫu, mask nhóm cuối | 6.604 | như trên |
| `tb_p10_traffic` | 2 pha, conflict, ACK timeout/stale/fault_clear | 149 | như trên |
| `tb_p10_event` | header 32 B/CRC16/payload/ack/wrap/overflow | 299 | như trên |
| `tb_p10_add_pair` | full 128 pair, 7 slot, 2 source + 2 RQ/pair | 2.715 | `results/run_20261110_200124_p10` |
| lint | 11 TB, Verilator --timing | 0 error | `results/run_20261110_200138_p10lint` |
| P10 module map | 18 module hiện có | 17 covered + 1 waiver | `results/run_20261110_194328_p10cov` |

CR-P0 status: **CR-P0-01 (APB host window) DONE** trong RTL, TB độc lập 517
check; **CR-P0-03 (RQ r2) DONE**, ADD_GEN dùng r2 và PASS 134 check;
**CR-P0-02 (P8-04 preprocess) PENDING** — không có `eits_p10_preprocess.v`;
**CR-P0-04 (P10 top) PENDING/BLOCKED** — không có `eits_soc_top_p10.v`, không
có `TOP_READY`.

Chưa làm: 2 controller lớn (`conv_tile`, `conv_parent`, vẫn smoke 5 check); mean96_adapter 5/10 stage;
quét tải 50/75/95% riêng; memory map/tensor/window ở RTL P10; event
header/COBS/UDP/SD (TB mới chỉ header/CRC16/ring, chưa COBS/UDP/SD);
BULK256/LEGACY32 ở RTL; 1-slice end-to-end; 4 graph; golden từng node;
VI-07..VI-10; G1/G2/G3. Không có `TOP_READY` và golden `hw_handoff_v1` hiện
vẫn thiếu → các mục này **BLOCKED**, không PASS giả.
