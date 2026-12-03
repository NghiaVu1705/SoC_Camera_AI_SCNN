# Báo cáo hoàn thiện RTL, tối ưu PPA và bàn giao Synthesis + P&R — P10c (`d1_19`, 2026-12-01)

- **Dự án**: EyeInTheSky (`SoC_Camera_AI`), mục tiêu FPGA **Gowin GW5AST-LV138FPG676AC1/I0 rev B** (Sipeed Tang Mega 138K Pro Dock), Gowin EDA **V1.9.12.03**.
- **Mốc bàn giao**: Cây live `SoC_Camera_AI_FPGA/` đã được cập nhật từ `d1_13` lên **`d1_19`** (có bản sao lưu hoàn nguyên đầy đủ tại `evidence_20261201_000217_d1_closure.9mXAcc/audit/pre_promotion_d1_13/`), **chưa chạy P&R** để người dùng tự chạy **Synthesis + P&R** trên Gowin IDE.
- **Trạng thái Gate D1 hiện tại**: **CHỜ POST-ROUTE P&R** (`p10_variants.sha256` và 3 file Plan giữ nguyên mốc cũ cho đến khi lượt Synthesis + P&R trên cây live đạt `ROUTE_STA_D1: PASS` và chạy kiểm tra `bundle_timing` 360 đường).
- **Kho bằng chứng**: `Documents/Report/Progress/evidence_20261201_000217_d1_closure.9mXAcc/`.

---

## 1. Tóm tắt thay đổi RTL & tối ưu PPA (`d1_13` → `d1_19`)

Toàn bộ `src/rtl_canonical/` (`40/40 MATCH`), `src/build_src/`, `eits_soc_top_p10.v` (`4aa42c43...`), `eits_p10_engine_island.v` (`1539e5d4...`), `eits_soc_p10.cst`, `eits_soc_p10.sdc`, `impl_p10/` và bộ V2B archive đều được giữ nguyên tuyệt đối.

| # | File trong `SoC_Camera_AI_FPGA/` | Nhóm mục tiêu | Thay đổi kỹ thuật & Tác dụng | SHA-256 (bản live `d1_19`) |
|---:|---|---|---|---|
| 1 | `src/rtl_p10/eits_p10_async_fifo.v` | Timing `clk_x1` (`-0,553 ns`, 251 EP) | Đăng ký `wbin_rsync_q` (+1 nhịp bảo thủ ở read side) và `rd_valid = rd_valid_q`; cắt 25/25 đường tệ nhất `rgray_s2 -> sk1_d/CE`, `req_addr_q/CE`. | `bf1fc563...` |
| 2 | `src/rtl_p10/eits_p10_lif_exec.v` | Timing `neural_clk` (`-0,557 ns`) | Tách `lif_cap_en_a/b/c_q` (`syn_preserve=1`) độc lập với comparator shape; cắt đường `pw0_q -> dst_q/lease_q/CE`. | `7ed5ed1c...` |
| 3 | `src/rtl_p10/eits_p10_output_store_core.v` | Timing `neural_clk` (`-0,519 ns`) | Dùng `rsp_kill_k` thay cho `effective_kill` tại `ctl_ready`/`ctl_rsp_valid`/`native_*_ce` và đường drain; cắt các đường `os_wt_q -> drain_global_q/acked_q`. | `cfcd5fcb...` |
| 4 | `src/rtl_p10/eits_p10_source_hub_c3.v` | Timing `neural_clk` (`-0,459 ns`) | Re-arm `requests_q/responses_q` ở trạng thái `P_EMPTY` thay vì `ctl_bind_fire`; cắt đường `u_rl/cmd_buf -> u_hub/requests_q/CE`. | `8fd789a1...` |
| 5 | `src/rtl_p10/eits_p10_compute_array.v` | Timing `neural_clk` (`-0,432 ns`) + Area | Tách `rq_in_ready = !issuing && !rq_coherence_fault` (bỏ `give_r0..3` thừa); cắt đường `os_wt_q -> write_ready -> u_fold -> mac_skid_acc_q/CE` (`-39 FF`, `-73 LUT`). | `0295f6b8...` |
| 6 | `src/rtl_soc/eits_cam_cap.v` & `src/rtl_soc/eits_p10_cam_cap.v` | Timing `cmos_pclk` (`-0,050 ns`, 10 EP) | Thêm tầng thanh ghi fabric 10 FF `(vs_in_q, href_in_q, db_in_q)` ngay đầu vào (đồng nhất 2 file qua `diffgate`); cắt đường xuyên chip 10,52 ns `IOB124 cmos_href_r_s0 -> u_px/pdata_o/CE`. | Xem `SHA256SUMS.txt` |
| 7 | `src/rtl_p10/eits_p10_ddr_arb.v` | **PPA `dma_clk` (giải tỏa `PTR3`)** | Bật `u_dq` `.BRAM_DATA(1)` (dùng đường `g_bram_dm` 18-bit native có sẵn trong `eits_p10_ddr_dataq.v`); giảm **`-1.452 FF` và `-592 LUT`** ngay trong miền `dma_clk` (chỉ tốn `+8` syn BSRAM = `+16` vật lý sau `SDP=1`). | Xem `SHA256SUMS.txt` |
| 8 | `src/rtl_p10/eits_p10_eng_xing.v` | **PPA `dma_clk`/`neural_clk` + băng thông** | Đổi `u_dwr` `DWR_STYLE` từ `3` (gập 4 pha) về `1` (native 18-bit `eits_p10_xfifo_a_ram_4g`); giảm **`-385 FF` và `-219 LUT`** (riêng `u_dwr` `-506 LUT`, `-385 FF`), tốn `+6` syn BSRAM (`+12` vật lý) và bỏ độ trễ gập 4 pha trên luồng ghi DDR. | Xem `SHA256SUMS.txt` |
| 9 | `src/rtl_p10/eits_p10_record_loader.v` | PPA `neural_clk` | Đánh giá inline hằng số META (`magic`, `section=5`, `reserved=0`) vào 1-bit `meta_const_ok_q` thay vì giữ `meta_buf[255:0]`; giảm **`-143 FF`**. | Xem `SHA256SUMS.txt` |
| 10 | `src/rtl_p10/tb/tb_eits_p10_engine.v` | Testbench (không tổng hợp) | Nâng `JOB_LIMIT` `4_000_000 → 8_000_000` cho kiến trúc 2-lane `FOLD_RQ=1` (`coarse ~6,49M` chu kỳ), giữ nguyên 100% kiểm tra chức năng, lỗi, và watchdog phần cứng. | Xem `SHA256SUMS.txt` |
| 11 | `Verification/soc_flow/p10_clock_contract.py` | Provenance script | Cập nhật SHA `eits_soc_top_p10.v` khớp bản live `d1_13` (`4aa42c43...`, mạch clock/PLL & SDC giữ nguyên 100%). | `42af6e69...` |

Toàn bộ manifest SHA-256 & patch hoàn nguyên lưu tại `audit/pre_promotion_d1_13/` và `audit/promoted_d1_19/`.

---

## 2. Kết quả đo PPA thực tế (GowinSynthesis-only `d1_19_syn` vs `d1_13` / `d1_18`)

> **Lưu ý phân biệt mức bằng chứng**: bảng dưới là số liệu đo thật từ **GowinSynthesis V1.9.12.03** (`d1_19_syn`, log tại `pnr/d1_19_syn/`); số liệu **post-route STA / CLS / unrouted / Power / `.fs`** sẽ có sau khi người dùng chạy Synthesis + P&R trên Gowin IDE.

| Chỉ số | `d1_13` (live cũ, post-PnR) | `d1_18` (Syn) | **`d1_19` (Syn đo thật)** | Chênh lệch `d1_19` vs `d1_13` |
|---|---:|---:|---:|---:|
| **Register (FF)** | `56.777` | `56.741` | **`54.771`** | **`-2.006 FF`** (`-3,5%`, riêng `dma_clk`: **`-1.837 FF`**) |
| **Logic (`LUT + ALU`)** | `67.072` (`57.927+9.145`) | `66.723` (`57.983+8.740`) | **`65.905` (`57.165+8.740`)** | **`-1.167 Logic`** |
| **BSRAM (Syn / ước tính vật lý `SDP=1`)** | `212 / 264 (78%)` | `212 / 264 (78%)` | **`226 / ~292 (85,9%)`** | `+14` syn (`+28` vật lý, còn dư **48 BSRAM**, thấp hơn `EXP-3` `294/340`) |
| **DSP** | `131,5 / 298 (45%)` | `131,5 / 298` | **`131,5 / 298 (45%)`** | `0` |
| **Lỗi tổng hợp / `IF0005`** | `0 / 0` | `0 / 0` | **`0 / 0`** | Sạch |

### Syn Fmax 7/7 miền trên `d1_19_syn` (`pnr/d1_19_syn/eits_soc_top_p10_syn.rpt.html`)
- `clk` (yêu cầu 50 MHz): **`124,721 MHz`** (9 level)
- `cmos_pclk` (yêu cầu 84,034 MHz): **`107,549 MHz`** (11 level)
- `ddr_hclk` (`CLKOUT0`, 50 MHz): **`97,745 MHz`** (12 level)
- `neural_clk` (`CLKOUT2`, 50 MHz): **`73,681 MHz`** (19 level)
- `clk_pix` (`TMDS CLKOUT1`, 74,167 MHz): **`112,361 MHz`** (10 level)
- `mem_clk` (`MAIN CLKOUT2`, 400 MHz): **`1.239,388 MHz`** (1 level)
- `clk_x1` (`fclkdiv`, 100 MHz): **`179,139 MHz`** (3 level)

---

## 3. Bằng chứng hồi quy DV đầy đủ trực tiếp trên cây live `SoC_Camera_AI_FPGA/` (`d1_19`)

Toàn bộ log lưu tại `evidence_20261201_000217_d1_closure.9mXAcc/rtl_dv/live_d1_19/`:

| Hạng mục kiểm chứng | Kết quả (`rc`) | Quy mô kiểm tra | Log |
|---|---:|---|---|
| **Pin chuẩn canonical** | **PASS (`0`)** | `rtl_pins_8: 8/8 MATCH`, `rtl_canonical_40: 40/40 MATCH` | `live_d1_19/canon_pins.log` |
| **Closure `.gprj` & mở dự án** | **PASS (`0`)** | `123/123` file khớp 100% với `run_build_p10.sh --prepare`; `gw_sh open_project` → `GPRJ_OPEN_OK` | `audit/promoted_d1_19/gprj_open.log` |
| `lint_p10.sh` | **PASS (`0`)** | `3/3` cấu hình (`p10a p10b p10c`), `shells=0` | `live_d1_19/lint_p10.log` |
| `run_p10_lint.sh` | **PASS (`0`)** | `selftest=PASS mem=PASS cdc=PASS rst=PASS max_loads=1660` | `live_d1_19/p10_lint.log` |
| `run_p10_top_elab.sh p10c` | **PASS (`0`)** | `7/7` gates (`diffgate` + Yosys `hierarchy -check` 0 lỗi) | `live_d1_19/top_elab.log` |
| `check_icd.py` | **PASS (`0`)** | `204/204` checks, `fail=0` | `live_d1_19/check_icd.log` |
| `pin_check.py` | **PASS (`0`)** | `121` pins, `9` diff pairs, `0` failures | `live_d1_19/pin_check.log` |
| `run_formal_p10.sh` | **PASS (`0`)** | `VD06_FORMAL: PASS proofs=9 fail=0` | `live_d1_19/formal.log` |
| `run_p10_rdc_reset.sh` | **PASS (`0`)** | `32` checks, `4/4` scenarios, `0` errors | `live_d1_19/rdc_reset.log` |
| `run_p10_soc_top.sh` | **PASS (`0`)** | `53` checks, `8/8` hw_irqs, `0` errors | `live_d1_19/soc_top.log` |
| `run_p10_fw_trace.sh` | **PASS (`0`)** | `VI13_F5_03B: PASS` (`1.319` checks, `128 B` head, `crc32=OK`) | `live_d1_19/fw_trace.log` |
| `run_p10_cam720p_top.sh` | **PASS (`0`)** | `15` checks, `57.600` frame beats, `160` pre beats | `live_d1_19/cam720p_top.log` |
| `run_p10_cam_cdc_bridge.sh` | **PASS (`0`)** | `15` configs, `770.780` checks, `0` errors | `live_d1_19/cam_cdc_bridge.log` |
| `run_p10_cam_ring_writer.sh` | **PASS (`0`)** | `5` configs, `46.905` checks, `0` errors | `live_d1_19/cam_ring_writer.log` |
| `run_p10_camera_stream.sh` | **PASS (`0`)** | `6` configs, `792.586` checks, `0` errors | `live_d1_19/camera_stream.log` |
| `run_p10_async_fifo.sh` | **PASS (`0`)** | `59.757.053` checks, `0` errors | `live_d1_19/async_fifo.log` |
| `run_ca_equiv_tb.sh` | **PASS (`0`)** | `4/4` seeds + `taglane`, `0` errors | `live_d1_19/ca_equiv.log` |
| `run_p10_record_loader.sh` | **PASS (`0`)** | `486.778` checks, `23` scenarios, `0` errors | `live_d1_19/record_loader.log` |
| **`FULL84` 4-model golden replay** | **PASS (`0`)** | **`129/129` dump khớp bit-exact `OK`** (`coarse cold=6.490.456`, `warm=6.503.595`, `helmet=128.533`, `plate=351.221`, `OCR=256.715`) | `live_d1_19/full84_replay_live_d1_19.log` |
| **`run_p10_ddr.sh`** | **PASS (`0`)** | **`40.512.284` checks**, `0` errors (`u_dq BRAM_DATA=1` + `u_dwr STYLE=1`) | `live_d1_19/ddrnat.log` |
| **`run_p10_ahb64.sh`** | **PASS (`0`)** | `10` variants, **`301.624.092` checks**, `0` errors | `live_d1_19/ahb64.log` |
| `eits_dv unit` | **PASS (`0`)** | `46/46` jobs, `23.763.846` checks, `0` errors | `live_d1_19/eits_dv_unit.log` |
| `eits_dv p10` | **PASS (`0`)** | `11/11` jobs (`p10_ddr` `19.893.986` checks), `0` errors | `live_d1_19/eits_dv_p10.log` |
| **`run_verilator_coverage.sh`** | **PASS (`0`)** | **`53/53` datasets**, **`VW02_COVERAGE: PASS`** (`line=90,88% >= 90%`, `branch=88,97%`, `ctrl_toggle=82,01% >= 80%`, `waived=1.937`) | `live_d1_19/coverage/verilator_coverage.log` |

> **Lưu ý hiệu năng kiến trúc (minh bạch cho các mốc G2/G3 sau này)**: `d1_19` giữ kiến trúc `FOLD_RQ=1` (2-lane RQ) + `SLIM_ADD_4LANE=1` + `SLOTS=2` (`coarse warm = 6.503.595` chu kỳ = `130,1 ms @ 50 MHz`, `65,0 ms @ 100 MHz`) để đóng **Gate D1** và mở khóa bring-up board; các mốc **G2 (30 fps)** / **G3 (<= 100 ms)** về sau vẫn cần bước nâng xung / tối ưu thông lượng theo lộ trình.

---

## 4. Hướng dẫn chạy Synthesis + P&R trên Gowin IDE & kiểm tra chốt Gate D1

1. **Đảm bảo không còn tiến trình `gw_sh` nào khác đang chạy** trước khi bấm chạy (tránh xung đột/treo GowinSynthesis trên macOS).
2. Mở dự án **`SoC_Camera_AI_FPGA/SoC_Camera_AI_FPGA.gprj`** trên Gowin EDA **V1.9.12.03** (nếu đã mở sẵn, bấm **Reload** để nạp 11 file đã cập nhật).
3. Kiểm tra nhanh **Process Configuration** (đã được giữ sẵn trong `impl/SoC_Camera_AI_FPGA_process_config.json`):
   - **Device**: `GW5AST-LV138FPG676AC1/I0` **Version B**
   - **Convert SDP32/36 to SDP16/18**: **True** (bắt buộc cho silicon rev B)
   - **Timing Driven**: **True**, **Correct Hold Violation**: **True**, **Promote Physical Constraint Warning to Error**: **True**
   - **Place Option**: **`4`** (ưu tiên chạy đầu tiên; nếu vì lý do seed cục bộ vẫn còn vài net chưa route thì chuyển sang **`1` — routability priority**), **Route Option**: **`2`**, **Clock Route Order**: **`1`**, **Route Maxfan**: **`100`**
   - **Generate Plain Text Timing Report / SDF / Post-PNR Verilog Netlist**: **True**
4. Chạy **Synthesize** → **Place & Route**.
5. **Xác nhận Gate D1 ngay sau khi P&R xong**:
   - Kiểm tra trong `SoC_Camera_AI_FPGA/impl/pnr/eits_soc_top_p10.rpt.txt`: `0 unrouted nets`, `PRIMARY 8/8` (`cmos_pclk_d` trên `PRIMARY`), `BSRAM <= 340`, `.fs` hợp lệ.
   - Kiểm tra trong `SoC_Camera_AI_FPGA/impl/pnr/eits_soc_top_p10.tr`: **0 Setup Violated Endpoints**, **0 Hold Violated Endpoints** trên toàn bộ 7 miền clock (`neural_clk >= 50 MHz`, `clk_x1 >= 100 MHz`, `cmos_pclk >= 84,034 MHz`, `clk_pix >= 74,167 MHz`, `ddr_hclk >= 50 MHz`, `clk >= 50 MHz`, `mem_clk >= 400 MHz`).
   - Sau khi P&R xanh, nhắn lại để tôi chạy tiếp **bộ kiểm tra 360 đường post-route `bundle_timing`**, đồng bộ `firmware/bin/eits_ae350_p10.bin` (`44.612 B`, SHA `f899415f...`), cập nhật `Verification/pins/p10_variants.sha256` và chốt `RTL_STATUS.md` / 3 bản Plan.
