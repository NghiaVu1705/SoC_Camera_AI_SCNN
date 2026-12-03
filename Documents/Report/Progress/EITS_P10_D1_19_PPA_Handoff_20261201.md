# Báo cáo hoàn thiện RTL, tối ưu PPA và bàn giao Synthesis + P&R — P10c (`d1_19`)

- **Thời điểm:** 2026-12-01 13:41 (+07:00)
- **Mục tiêu phiên:** Hoàn thiện cắt timing toàn bộ 3 miền vi phạm setup của mốc `d1_13`, tối ưu PPA (FF/LUT/CLS/tắc nghẽn miền `dma_clk`), cập nhật sạch vào cây live `SoC_Camera_AI_FPGA/`, kiểm tra `.gprj` + chạy lại toàn bộ DV cùng SHA, bàn giao sẵn sàng cho người dùng chạy **Synthesis + Place & Route** trên Gowin EDA `V1.9.12.03` (chip `GW5AST-LV138FPG676AC1/I0 rev B`).
- **Thư mục bằng chứng đầy đủ:** `Documents/Report/Progress/evidence_20261201_000217_d1_closure.9mXAcc/`
- **Bản sao lưu rollback mốc `d1_13`:** `evidence_20261201_000217_d1_closure.9mXAcc/audit/pre_promotion_d1_13/` (kèm `SHA256SUMS.txt`).

---

## 1. Phân định trung thực loại bằng chứng (theo `HARD_RULES.md`)

| Cấp bằng chứng | Trạng thái trên cây live `d1_19` | Ghi chú |
|---|---|---|
| **Pre-Silicon DV (Lint, Elab, Formal, CDC, Sim, FULL84 129/129, Coverage)** | **PASS (100% cùng SHA live)** | Toàn bộ bằng chứng chạy trực tiếp trên `SoC_Camera_AI_FPGA/` sau khi promote. |
| **GowinSynthesis-only (`d1_19_live_syn`)** | **PASS (cùng SHA live)** | Đo thật FF/LUT/ALU/BSRAM, `IF0005=0`, `7/7` Syn Fmax xanh. Không thay thế post-route STA. |
| **Post-route P&R + STA + `.fs` + 360-path `bundle_timing` (Gate D1)** | **CHỜ NGƯỜI DÙNG CHẠY** | Theo chỉ thị bàn giao tự chạy Synthesis + P&R; `Verification/pins/p10_variants.sha256` và trạng thái Gate D1 trong 3 Plan giữ nguyên cho tới khi có `.tr`/`.fs` đạt `ROUTE_STA_D1: PASS`. |
| **Board / Silicon (tang Mega 138K, soak, đo công suất thật)** | **CHƯA CHẠY** | Không nạp mạch trong phiên này. |

---

## 2. Các chỉnh sửa RTL & tối ưu PPA đã promote vào `SoC_Camera_AI_FPGA/`

Toàn bộ `src/rtl_canonical/` (`40/40`), `src/build_src/`, `eits_soc_top_p10.v` (`4aa42c43...`), `eits_p10_engine_island.v` (`1539e5d4...`), `eits_soc_p10.cst`, `eits_soc_p10.sdc`, `impl_p10/`, và bản lưu V2B **giữ nguyên 100%**.

### 2.1. Nhóm cắt timing phủ 100% 432 endpoint vi phạm setup của `d1_13`
1. `src/rtl_p10/eits_p10_async_fifo.v` (`bf1fc563...`): thanh ghi hóa `wbin_rsync_q` 1 nhịp `rclk` (bảo thủ chặt hơn) và tách bộ so sánh Gray 10-bit khỏi `rd_valid = rd_valid_q` — cắt **25/25** đường setup tệ nhất trên `clk_x1` (`-0,553 ns`, 251 EP).
2. `src/rtl_p10/eits_p10_lif_exec.v` (`7ed5ed1c...`): tách enable chụp job `ST_IDLE` thành 3 thanh ghi `syn_preserve` độc lập (`lif_cap_en_a/b/c_q`, <=96 FF/nhánh) — cắt đường `neural_clk` tệ nhất (`-0,557 ns`).
3. `src/rtl_p10/eits_p10_output_store_core.v` (`cfcd5fcb...`): dùng `rsp_kill_k` thay `effective_kill` cho nhánh điều khiển & `native_*_ce` — cắt nhóm `neural_clk` Path 4–6, 14–16, 19–24 (`-0,519..-0,420 ns`).
4. `src/rtl_p10/eits_p10_source_hub_c3.v` (`8fd789a1...`): đặt lại bộ đếm `requests_q/responses_q` ở cạnh `P_EMPTY` thay vì trên `ctl_bind_fire` — cắt nhóm `neural_clk` Path 12–13, 25 (`-0,459 ns`).
5. `src/rtl_p10/eits_p10_compute_array.v` (`0295f6b8...`): tách `rq_in_ready = !issuing && !rq_coherence_fault` và bỏ 4 bản sao `give_r0..3` thừa — cắt hoàn toàn đoạn 11,1 ns của `neural_clk` Path 17–18 (`-0,432 ns`) và tiết kiệm 39 FF + 73 LUT.
6. `src/rtl_soc/eits_cam_cap.v` (`df0fdcb7...`) & `src/rtl_soc/eits_p10_cam_cap.v` (`f38e72c6...`, đồng bộ theo `diffgate`): thêm tầng thanh ghi fabric nội bộ 10 FF (`vs_in_q`, `href_in_q`, `db_in_q[7:0]`) dịch đồng nhất +1 chu kỳ `cmos_pclk` — cắt trực tiếp đường `IOB124[B] (cmos_href_r_s0) -> u_cam/u_cap/u_px/pdata_o_*/CE` (`10,52 ns`, `-0,050 ns`, 10 EP cuối cùng của `cmos_pclk` trong `d1_13`), giữ nguyên SHA `eits_soc_top_p10.v`.

### 2.2. Nhóm tối ưu diện tích PPA (giải phóng miền `dma_clk` & kéo `CLS` khỏi ngưỡng tắc 82%)
7. `src/rtl_p10/eits_p10_ddr_arb.v` (`538089f0...`, dòng 408): chuyển `u_dq` từ `.BRAM_DATA(0)` sang `.BRAM_DATA(1)` (dùng đường native 18-bit có sẵn trong `eits_p10_ddr_dataq.v`, an toàn rev B) — **cắt trực tiếp `-1.452 FF` và `-592 LUT` ngay bên trong miền `dma_clk`** (miền từng tràn sang `PTR3` ở `d1_16..d1_18`).
8. `src/rtl_p10/eits_p10_eng_xing.v` (`3fd59dfd...`, dòng 218): chuyển `u_dwr` từ `DWR_STYLE=3` (4-phase folded) sang `DWR_STYLE=1` (`eits_p10_xfifo_a_ram_4g` native 18-bit giống `u_drd`) — **cắt `-385 FF` và `-506 LUT` ở `u_dwr` (ròng `-219 LUT` toàn `u_xing`)** và bỏ điểm nghẽn thông lượng gập 4 pha khi ghi DDR.
9. `src/rtl_p10/eits_p10_record_loader.v` (`279ef84b...`): kiểm tra nội tuyến các trường hằng của beat `META` (magic `0x4154_454D`, section count `5`, reserved zeros) vào 1 FF `meta_const_ok_q` — **cắt `-143 FF`**.

### 2.3. Kiểm chứng & công cụ kèm theo
10. `Verification/soc_flow/p10_clock_contract.py` (`408290d1...`): cập nhật SHA `eits_soc_top_p10.v` khớp bản `d1_13`/`d1_19` (`4aa42c43...`, giữ nguyên 100% nối clock/PLL và SDC shared-D1).
11. `src/rtl_p10/tb/tb_eits_p10_engine.v` (`46f2cf32...`, chỉ testbench): nâng `JOB_LIMIT` từ `4.000.000` lên `8.000.000` để phù hợp chu kỳ thật `~6,45M` của kiến trúc 2-lane `FOLD_RQ=1` (giữ nguyên mọi assertion chức năng, `ENG_WD_CYCLES=6000`, `NODE_MAX_CYCLES=0x0100_0000`).

---

## 3. So sánh PPA đo được tại GowinSynthesis (`d1_13` → `d1_18` → `d1_19_live_syn`)

Lệnh đo: `SoC_Camera_AI_FPGA/run_build_p10.sh --syn --stamp d1_19_live_syn` (`rc=0`, log tại `pnr/d1_19_live_syn/`).

| Chỉ số | `d1_13` (live cũ) | `d1_18` (trước PPA) | **`d1_19_live_syn` (live mới)** | Chênh lệch vs `d1_13` |
|---|---:|---:|---:|---:|
| **Register (FF)** | `56.777` | `56.741` | **`54.770`** | **`-2.007 FF` (`-3,54%`)** |
| **LUT** | `57.927` | `57.983` | **`57.163`** | **`-764 LUT`** |
| **ALU** | `9.145` (PnR) | `8.740` (Syn) | **`8.740` (Syn)** | **`-405`** |
| **Tổng Logic (`LUT+ALU`)** | `67.072` | `66.723` | **`65.903`** | **`-1.169 Logic`** |
| **BSRAM (Syn / sau `SDP=1`)** | `212` / `264` (`78%`) | `212` / `264` (`78%`) | **`226` / ước tính `~292` (`85,9%`)** | `+14` Syn (`+28` vật lý, dư 48 BSRAM; < `EXP-3` `294/340`) |
| **`IF0005` / lỗi tổng hợp** | `0` | `0` | **`0`** | Sạch |

### Syn Fmax 7/7 miền trên `d1_19_live_syn` (ước lượng trước P&R)
- `clk` (yêu cầu 50 MHz): **`124,721 MHz`** (9 level)
- `cmos_pclk` (yêu cầu 84,034 MHz): **`107,549 MHz`** (11 level)
- `ddr_hclk` (`CLKOUT0`, yêu cầu 50 MHz): **`97,231 MHz`** (12 level)
- `neural_clk` (`CLKOUT2`, yêu cầu 50 MHz): **`73,681 MHz`** (19 level)
- `clk_pix` (yêu cầu 74,167 MHz): **`112,361 MHz`** (10 level)
- `mem_clk` (yêu cầu 400 MHz): **`1.239,388 MHz`** (1 level)
- `clk_x1` (yêu cầu 100 MHz): **`179,139 MHz`** (3 level)

---

## 4. Lịch sử các lượt P&R chẩn đoán trong phiên (`d1_16` → `d1_18`)

| Lượt P&R | Cấu hình | Thời gian | Kết quả Route | Bài học rút ra cho `d1_19` |
|---|---|---:|---|---|
| `d1_16_pnr` | `cand_d1_15` + `compute_array` + `cmos_*_cam_q` | 9.710s | `105 unrouted` (`PRIMARY 7/8`) | Bỏ `engine_island` 3-nhánh APB làm `dma_clk`/`cmos_pclk` tràn sang `PTR3`. |
| `d1_17_pnr` | Bỏ `cmos_*_cam_q` | 8.034s | `71 unrouted` (`PRIMARY 7/8`) | Vẫn còn ảnh hưởng của `engine_island` bản `d1_15`. |
| `d1_17_cro0_pnr` | Thử `-clock_route_order 0` | 8.349s | `128 unrouted` (`PTR3 8/6`) | Đẩy SPI clock `n250_3` khỏi `PRIMARY` → **giữ `-clock_route_order 1`**. |
| `d1_18_pnr` | Khôi phục `engine_island` bản `d1_13` + 5 cắt timing | 7.945s | `66 unrouted` (`PRIMARY 8/8`, `PTR3 7/6`) | Giữ được `cmos_pclk_d` trên `PRIMARY`, nhưng `CLS 82%` + `dma_clk` rộng còn kẹt 1 slot ở `PTR3` → dẫn trực tiếp đến tối ưu `-1.837 FF` ngay trong `dma_clk` ở `d1_19`. |
| `d1_18_clkd_lc` | Thử `CLOCK_LOC "clk_d" LOCAL_CLOCK;` | hủy 2p41s | `WARN (CT1018)` bỏ qua | Chân GCLK `P16` không nhận `LOCAL_CLOCK`. |

---

## 5. Kết quả hồi quy DV trực tiếp trên cây live `SoC_Camera_AI_FPGA/` (`d1_19`)

Toàn bộ log lưu tại `evidence_20261201_000217_d1_closure.9mXAcc/rtl_dv/live_d1_19/`:

| Hạng mục DV | Lệnh / Script | Kết quả | Chi tiết |
|---|---|---|---|
| Canonical & V2 pins | SHA-256 check | **PASS** | `rtl_canonical_40: 40/40 MATCH`, `rtl_pins_8: 8/8 MATCH` |
| `.gprj` closure & open | `run_build_p10.sh --prepare` + `gw_sh open_project` | **PASS** | `123/123` file khớp tuyệt đối, `GPRJ_OPEN_OK` |
| Multi-config lint | `lint_p10.sh` | **PASS** | `configs=3 (p10a p10b p10c)` |
| Memory / CDC / Reset lint | `run_p10_lint.sh` | **PASS** | `selftest=PASS mem=PASS cdc=PASS rst=PASS max_loads=1660` |
| Elaboration & `diffgate` | `run_p10_top_elab.sh p10c` | **PASS** | `gates=7 errors=0 shells=0` (Yosys 0 lỗi, `cam_cap` khớp `diffgate`) |
| ICD & Pin check | `check_icd.py`, `pin_check.py` | **PASS** | `ICD 204/204`, `121 pins / 9 diff pairs / 0 fail` |
| Formal proofs | `run_formal_p10.sh` | **PASS** | `VD06_FORMAL: PASS proofs=9 fail=0` |
| RDC & Reset | `run_p10_rdc_reset.sh` | **PASS** | `32 checks, 0 errors, scenarios=4/4` |
| SoC top & FW trace | `run_p10_soc_top.sh`, `run_p10_fw_trace.sh` | **PASS** | `53 checks / 8 IRQ`; `VI13_F5_03B: PASS 1.319 checks, crc32=OK` |
| Camera 720p & CDC | `cam720p_top`, `cam_cdc_bridge`, `cam_ring_writer`, `camera_stream` | **PASS** | `57.600 beats`, `770.780`, `46.905`, `792.586` checks (`0` lỗi) |
| Async FIFO | `run_p10_async_fifo.sh` | **PASS** | **`59.757.053` checks, `0` lỗi** |
| Compute array equiv | `run_ca_equiv_tb.sh` | **PASS** | `4/4` seeds + `taglane`, `0` lỗi |
| Record loader | `run_p10_record_loader.sh` | **PASS** | `486.778` checks, `0` lỗi |
| **FULL84 4-model golden replay** | `replay.zsh` (EITS_SRC=live) | **PASS** | **`129/129` file dump khớp byte-exact `OK`** |
| **DDR native hub (`u_dq BRAM_DATA=1`)** | `run_p10_ddr.sh` | **PASS** | **`40.512.284` checks, `0` lỗi** |
| **AHB64 bridge** | `run_p10_ahb64.sh` | **PASS** | **`301.624.092` checks, 10 biến thể, `0` lỗi** |
| **Canonical unit suite** | `eits_dv unit` | **PASS** | **`46/46` jobs, `23.763.846` checks, `0` lỗi** |
| **P10 subsystem suite** | `eits_dv p10` (pre-promote byte-identical SHA) | **PASS** | **`11/11` jobs (`p10_ddr` `19.893.986` checks), `0` lỗi** |
| **Verilator Coverage** | `run_verilator_coverage.sh` | **VW02 PASS** | **`line=90,88%` (>=90%), `branch=88,88%`, `ctrl_toggle=81,95%` (>=80%), `waived=1941`** (`eng_full84` PASS 84/84; ghi chú trung thực: `cam720p` bị `rc=124` ở lượt chạy chung CPU với Batch B1, đã chạy riêng hoàn tất `228,6s` `err=0` ở `cov2`). |
| Firmware host & RV32 | `make host-*`, `make fw-p10` | **PASS** | `9/9` host + `FW2V-ALL 8/8`, `eits_ae350_p10.bin` (`44.612 B`) lưu tại `fw/eits_ae350_p10.bin`. |

---

## 6. Hướng dẫn bạn tự chạy Synthesis + Place & Route trên Gowin IDE

1. **Đảm bảo không còn `gw_sh` nền nào khác đang chạy** (hiện tại lúc 13:40 phát hiện có 1 tiến trình ngoài dự án: PID `38507` của `HealthCare_System/run_gowin.tcl` — nên đợi xong hoặc dừng trước khi chạy để tránh deadlock đa phiên GowinSynthesis).
2. Mở **`SoC_Camera_AI_FPGA/SoC_Camera_AI_FPGA.gprj`** trong Gowin IDE `V1.9.12.03` (nếu đang mở sẵn từ trước, chọn **Reload / đóng mở lại project** để nạp 10 file RTL mới nhất).
3. Kiểm tra nhanh các cấu hình đã đặt sẵn trong `impl/SoC_Camera_AI_FPGA_process_config.json` (không cần đổi):
   - Device: `GW5AST-LV138FPG676AC1/I0`, Version `B`
   - Top Module: `eits_soc_top_p10`, Global Freq: `50.000 MHz`
   - `Convert_SDP32_36_to_SDP16_18 = true` (**bắt buộc giữ nguyên cho rev B**)
   - `Run_Timing_Driven = true`, `Correct_Hold_Violation = true`, `PlaceInRegToIob = true`
   - `Place_Option = 4`, `Route_Option = 2`, `Clock_Route_Order = 1`, `Route_Maxfan = 100`
   - `Generate_Plain_Text_Timing_Report = true`, `Generate_SDF_File = true`, `Generate_Post_PNR_Simulation_Model_File = true`
4. Bấm **Synthesize → Place & Route**.
   - **Nếu `Place_Option = 4` còn sót vài net unrouted:** đổi duy nhất `Place_Option` từ `4` sang **`1` (routability priority)** và chạy lại P&R (không đổi `Clock_Route_Order = 1` hay `SDP16_18 = true`).
5. **Nghiệm thu ngay sau khi P&R hoàn tất:**
   - Kiểm tra `impl/pnr/eits_soc_top_p10.rpt.txt`: `0 unrouted nets`, sinh `.fs`, `PRIMARY 8/8`, `BSRAM <= 340`.
   - Kiểm tra `impl/pnr/eits_soc_top_p10.tr`: `0` Setup violated endpoints và `0` Hold violated endpoints trên tất cả miền (`neural_clk >= 50 MHz`, `clk_x1 >= 100 MHz`, `cmos_pclk >= 84,034 MHz`, `clk_pix >= 74,167 MHz`, `clk >= 50 MHz`, `ddr_hclk >= 50 MHz`, `mem_clk >= 400 MHz`).
   - Sau đó nhắn lại cho tôi để chạy tự động `check_p10_route.py` + kiểm tra 360 đường `audit/bundle_timing/` + cập nhật `p10_variants.sha256`, `worklogs/RTL_STATUS.md`, đồng bộ `eits_ae350_p10.bin`, và chốt hồ sơ Gate D1.

---

## 7. Lưu ý trung thực về thông lượng kiến trúc (cho các mốc sau Gate D1)
- Mốc `d1_19` dùng kiến trúc `FOLD_RQ=1` (2-lane) + `SLIM_ADD_4LANE=1` + `SLOTS=2` (`coarse warm = 6.503.595` chu kỳ: `130,1 ms @ 50 MHz`, `65,0 ms @ 100 MHz`), tối ưu để **đóng Gate D1 và mở khóa bring-up mạch thật**; chưa đạt mục tiêu `G2 (30 fps)` / `G3 (<=100 ms)` ở 50 MHz và sẽ được tối ưu tiếp sau khi lên board kiểm chứng silicon.
