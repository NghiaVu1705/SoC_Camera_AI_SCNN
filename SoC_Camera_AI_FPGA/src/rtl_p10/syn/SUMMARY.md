# P10 OOC synthesis summary (Phase 1)

Evidence date: 2026-11-10.  All OOC runs use GowinSynthesis through
`gw_sh`, part `GW5AST-LV138FPG676AC1/I0` (device version B), `-global_freq 100`,
`sysv2017`, no CST/SDC.  The TCL is `/tmp/eits_p10_ooc.tcl`; raw logs are in
`/tmp/eits_p10_phase1/ooc_*.log` and project trees in `/tmp/eits_p10_ooc/`.
Only this summary is stored in the repository.

Command pattern:

```sh
GOWIN=/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE
export DYLD_LIBRARY_PATH=$GOWIN/lib DYLD_FRAMEWORK_PATH=$GOWIN/lib
export QT_QPA_PLATFORM=offscreen
"$GOWIN/bin/gw_sh" /tmp/eits_p10_ooc.tcl <top> <outdir> <files...>
```

| Top | LUT | ALU | FF | BSRAM | DSP | Fmax (MHz) | Slack (ns) | Result |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| `eits_p10_csr` | 1618 | 108 | 1117 | 0 | 0 | 110.380 | +0.940 | PASS >=100 MHz |
| `eits_p10_prog_store` | 228 | 0 | 170 | 8 | 0 | n/a (no timing path) | n/a | PASS (BSRAM inferred) |
| `eits_p10_ddr_arb` | 2528 | 8 | 389 | 0 | 0 | 102.809 | +0.273 | PASS >=100 MHz |
| `eits_p10_dma` | 770 | 116 | 755 | 18 | 0 | 136.815 | +2.691 | PASS >=100 MHz |
| `eits_p10_ahb64_bridge` | 316 | 7 | 244 | 0 | 0 | 234.907 | +5.743 | PASS >=100 MHz |
| `eits_p10_ddr_subsys` | 2602 | 114 | 1572 | 18 | 0 | 110.600 | +0.958 | PASS >=100 MHz |

Notes:
- The CSR OOC contains the CSR + CRC engine only; the program store is a
  separate OOC (8 BSRAM).  Instantiated together the P8-01 pair is about
  1846 LUT, 1287 FF, 8 BSRAM (sum of the two independent reports).
- The DMA OOC includes the two 256-bit stream FIFOs and the descriptor RAM;
  Gowin maps the FIFOs to BSRAM (18 blocks total including the descriptor RAM).
- The DDR subsystem OOC combines DMA + arbiter + AHB64 bridge; the 110.6 MHz
  result is above the Phase 6 100 MHz target before place and route.
- GowinSynthesis reports a synthesis timing estimate, not a routed Fmax.
  Final setup/hold must be re-measured after P&R in Phase 6.
- The initial CSR estimate was 88.087 MHz.  Two pipeline changes fixed it:
  (1) register the descriptor dependency decision and remove the 84:1
  written-bitmap mux from the decode path; (2) split DECODE into
  DECODE/DECODE2 and DEP into DEP/DEP2 so the dependency mux feeds a register.
  The final estimate is 110.380 MHz.

## TB and lint evidence

| Check | Command (summary) | Result | Log |
|---|---|---|---|
| P8-01 TB | `iverilog -g2012 ... tb_eits_p10_csr.v` + `vvp` | PASS checks=38 errors=0 | `/tmp/eits_p10_phase1/csr_tb.log` |
| P8-03 TB | `iverilog -g2012 ... tb_eits_p10_ddr_subsys.v` + `vvp` | PASS checks=108 errors=0 | `/tmp/eits_p10_phase1/ddr_tb.log` |
| Verilator lint | `verilator --lint-only -Wall -Wno-DECLFILENAME --top-module ...` for all 8 modules | 0 warnings / 0 errors | `/tmp/eits_p10_phase1/lint_verilator.log` |
| Yosys check | `read_verilog -sv; hierarchy -top ...; check` for all 8 tops | 0 problems | `/tmp/eits_p10_phase1/yosys_check.log` |
| Pin check | `cd src/rtl_canonical && sha256sum -c ../../Verification/pins/rtl_pins_8.sha256` | 8/8 OK | `/tmp/eits_p10_phase1/pins.log` |

## Known limitations / open items

1. `eits_p10_ddr_subsys` clocks the AHB64 bridge with the same `clk` as the
   native UI.  The P10 SoC top must add the AE350 DDR_H (50 MHz) to native UI
   (100 MHz) CDC adapter before `TOP_READY`; the bridge itself is verified.
2. The native-UI model intentionally ignores the byte mask; VFB/DMA use the
   full mask and CPU tests use distinct 32-byte beats.  The RTL still drives
   the correct 32-bit mask.
3. CAPS.K_MAX is a 4-bit field in the frozen map; P10 uses `0xF` as a
   saturated marker and carries the real K in the descriptor.  This is an
   encoding note, not a change to the frozen descriptor/CSR offsets.
4. SCOREBOARD2 packs done[83:64], busy_any/fault_any and a busy count; the P0
   table does not define bit positions for the busy/fault halves.

## Phase 2 — P8-02 sequencer + P8-05 output drain

Status: `P8-02_READY` (P8-05 implemented and covered by the same top smoke).

| Top | LUT | ALU | FF | BSRAM | DSP | Fmax (MHz) | Slack (ns) | Result |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| `eits_p10_output_drain` | 904 | 168 | 926 | 0 | 0 | 114.327 | +1.253 | PASS >=100 MHz |
| `eits_p10_sequencer` | 2102 | 115 | 1040 | 8 | 0 | 118.820 | +1.584 | PASS >=100 MHz |
| `eits_engine_top_full` | 2775 | 284 | 1967 | 8 | 0 | 111.014 | +0.992 | PASS >=100 MHz |

TB results:

| Check | Command (summary) | Result | Log |
|---|---|---|---|
| P8-05 drain | `iverilog -g2012 ... tb_eits_p10_output_drain.v` + `vvp` | PASS checks=50 errors=0 | `/tmp/eits_p10_phase2_drain_tb.log` |
| P8-02 sequencer | `iverilog -g2012 ... tb_eits_p10_sequencer.v` + `vvp` | PASS checks=15 errors=0 | `/tmp/eits_p10_phase2_seq_tb.log` |
| P8-02/05 top smoke | `iverilog -g2012 ... tb_eits_engine_top_full.v` + `vvp` | PASS checks=12 errors=0 | `/tmp/eits_p10_phase2_top_tb.log` |
| Verilator lint | `--lint-only -Wall -Wno-DECLFILENAME` for drain/sequencer/top | 0 warnings | `/tmp/eits_p10_phase2_lint.log` |
| Yosys check | `read_verilog -sv; hierarchy -top ...; check` | 0 problems | `/tmp/eits_p10_phase2_yosys.log` |

Coverage of the Phase 2 scope:
- Weight reload handshake (`wload_req`/`wload_done`) is exercised on two
  consecutive nodes with layer 0 and layer 1; a forced `wload_error` produces
  FAULT cause 0x09.
- `output_retired` gates COMMIT: JOB_DONE is held at 0 while the drain has
  not retired, then releases when the head is written.
- Output drain: 32-byte head, payload <=6144 B, 1-MiB-ring parameter,
  CRC-32 over payload, commit address/length, overflow -> fault 0x08.
- Top smoke: one CONV node, one weight reload, one 2-beat tile, head/payload
  memory checks, JOB_DONE, scoreboard and PARAM_VALID.

## Phase 3 — P8-06 ADD_GEN/UP2X, P8-07 mean6x6/mean2, P8-08 traffic/spool

Status: P8-06/07/08 implemented; OOC reports below. ADD_GEN has a documented
timing waiver because its critical path is inside the SHA-pinned
`eits_requant_lane` (the P10 file cannot be edited).

| Top | LUT | ALU | FF | BSRAM | DSP | Fmax (MHz) | Slack (ns) | Result |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| `eits_p10_add_gen` | 19989 | 2340 | 5589 | 0 | 24 | 81.393 | -2.286 | WAIVER: pinned RQ path |
| `eits_p10_upsample2x` | 73 | 0 | 48 | 0 | 0 | 230.342 | +5.659 | PASS |
| `eits_p10_mean6x6_frontend` | 510 | 1158 | 526 | 0 | 0 | 144.605 | +3.085 | PASS |
| `eits_p10_mean2_frontend` | 337 | 209 | 451 | 0 | 0 | 135.853 | +2.639 | PASS |
| `eits_p10_traffic` | 109 | 124 | 41 | 0 | 0 | 148.992 | +3.288 | PASS |
| `eits_p10_event_spool` | 791 | 211 | 997 | 0 | 0 | 116.255 | +1.398 | PASS |

TB results:

| Check | Result | Log |
|---|---|---|
| P8-06 ADD_GEN | PASS checks=85 errors=0 | `/tmp/eits_p10_phase3_add_tb.log` |
| P8-06 UP2X | PASS checks=24 errors=0 | `/tmp/eits_p10_phase3_up2x_tb.log` |
| P8-07 mean6x6 | PASS checks=131 errors=0 | `/tmp/eits_p10_phase3_mean6_tb.log` |
| P8-07 mean2 | PASS checks=7323 errors=0 | `/tmp/eits_p10_phase3_mean2_tb.log` |
| P8-08 traffic | PASS checks=58 errors=0 | `/tmp/eits_p10_phase3_traffic_tb.log` |
| P8-08 spool | PASS checks=463 errors=0 | `/tmp/eits_p10_phase3_spool_tb.log` |

Waiver W-P10-ADD-GEN:
- The critical path is `g_lane[0].u_rq_b/shift1_0_s0 -> round_up_s0`, i.e.
  the rounding stage of the pinned `eits_requant_lane`; the wrapper itself is
  not the limiter.
- The 8 pinned files cannot be changed in this session. A future P10 RQ
  variant with an extra rounding pipeline stage must be created under
  `src/rtl_p10/` with STALLS=0/1 TB and a new pin tuple before the full-chip
  100 MHz gate.
- P8-10 LUT/timing remediation must budget the 24 RQ lanes (24 DSP, ~20k LUT)
  or replace the four-channel ADD profile with a time-multiplexed 12-lane
  version.

## CR-P0-01 — APB host-load window (2026-11-10)

RTL: `eits_p10_csr.v` host window 0x080..0x08C; `eits_p10_sequencer.v`
muxes the CSR host pulse with the legacy external port; `eits_engine_top_full`
exposes it through APB.  `PROG_BASE`/`PARAM_BASE` unchanged.

| Check | Result | Log |
|---|---|---|
| Host-load TB | PASS checks=269 errors=0 | `/tmp/eits_p10_cr_p0_01_host_tb.log` |
| CSR regression | PASS checks=38 errors=0 (unchanged) | `/tmp/eits_p10_phase1/csr_tb.log` |
| Sequencer regression | PASS checks=15 errors=0 | `/tmp/eits_p10_phase2_seq_tb.log` |
| Top smoke regression | PASS checks=12 errors=0 | `/tmp/eits_p10_phase2_top_tb.log` |
| Verilator lint | 0 warnings for CSR/sequencer/top | `/tmp/eits_p10_cr_p0_01_03_lint.log` |
| Yosys | 0 problems | `/tmp/eits_p10_cr_p0_01_03_yosys.log` |

OOC (100 MHz, GowinSynthesis):

| Top | LUT | FF | BSRAM | Fmax (MHz) |
|---|---:|---:|---:|---:|
| `eits_p10_csr` | 1938 | 1371 | 0 | 122.588 |
| `eits_p10_sequencer` | 2281 | 1294 | 8 | 122.741 |
| `eits_engine_top_full` | 3045 | 2221 | 8 | 108.640 |

## CR-P0-03 — RQ r2 variant (2026-11-10)

`eits_p10_requant_lane_r2.v`: same ports/numerics as the pinned
`eits_requant_lane`, one extra registered rounding stage (latency 6),
valid/tag/error pipelines extended.  Used only by `eits_p10_add_gen`.

| Check | Result | Log |
|---|---|---|
| RQ r2 TB STALLS=0/1 | PASS checks=1202 errors=0 | `/tmp/eits_p10_cr_p0_03_rq_tb.log` |
| ADD_GEN TB | PASS checks=85 errors=0 | `/tmp/eits_p10_cr_p0_03_addgen_tb.log` |
| OOC RQ r2 | 733 LUT, 609 FF, 122.000 MHz | `/tmp/eits_p10_cr_p0_03_ooc_rq.log` |
| OOC ADD_GEN | 17,211 LUT + 5,028 ALU, 9,837 FF, 24 DSP, 120.397 MHz | `/tmp/eits_p10_cr_p0_03_ooc_addgen.log` |

Waiver **W-P10-ADD-GEN is closed**; ADD_GEN now meets the 100 MHz synthesis
target.

## CR-P0-02 / CR-P0-04 status

Not completed in this session.  No partial `eits_p10_preprocess.v` or
`eits_soc_top_p10.v` was left behind.  P8-04 remains **NOT STARTED**; P8-10
remains the Phase 2 skeleton with no full store/numeric/LIF integration, no
1-slice full-top/4-graph smoke, and no `TOP_READY`.  Full-chip P&R remains
BLOCKED (no `AUTHORIZE_FULL_PNR`).

## CR-P0-02 rev B — camera raw ring writer + preprocess (2026-11-10)

Quick fix:
- `rtl.f` (P10 RTL + canonical `eits_add_vector`/`eits_mean_vector`) and
  `tb.f` (RTL + all TBs) added.  `iverilog -f rtl.f -s eits_engine_top_full`
  and `iverilog -f tb.f -s tb_eits_p10_csr` compile with rc=0
  (`/tmp/eits_p10_rtl_f_engine_compile.log`, `/tmp/eits_p10_tb_f_csr_compile.log`).

Camera raw ring writer:
- `eits_p10_cam_ring_writer.v` taps the pre-VFB RGB565 stream, packs 16 pixels
  per 256-bit beat, reserves one 720p frame at VS, exposes frame_base/seq/EOF,
  ACK/free_bytes and `cam_stall`.  Intended for ODMA client 3; no new arbiter
  client.
- TB: PASS checks=117 errors=0 (`/tmp/eits_p10_cr_p0_02_cam_tb.log`).
- OOC: 396 LUT, 910 FF, 129.105 MHz (`/tmp/eits_p10_cr_p0_02_ooc_cam.log`).

Preprocess: **NOT DONE**.  No `eits_p10_preprocess.v`/TB was written; no
`P8-04_READY`.  Remaining work is the full PRE_* register block, source
window/line buffer, RGB565->RGB888, coarse bilinear, nearest, OCR gray,
homography and oracle bit-exact vectors.

## CR-P0-02 rev B — camera async FIFO (2026-11-10)

`eits_p10_async_fifo.v`: dual-clock, gray pointers, 512 x 256 bit.
TB PASS checks=715 (fill/drain 512, full/empty, concurrent 200).
OOC: 76 LUT, 87 FF, 8 BSRAM, wclk 272.331 MHz, rclk 228.741 MHz.
Logs: `/tmp/eits_p10_cr_p0_02_afifo_tb.log`,
`/tmp/eits_p10_cr_p0_02_ooc_afifo.log`.

## CR-P0-05 — full-engine integration record contract (2026-11-10)

Frozen by session `RTL-S1-INTEGRATION-CR-P0-05`.  The addendum
`INTEGRATION_ADDENDUM.md` defines the five static records
(`cmd_config`/`setup_command` 3312 bit, `proof_record` 2549 bit,
`release_record` 2587 bit, `ctl_descriptor` 335 bit, `ctl_frame_config`
840 bit), the four dynamic records (`source_pool_status` 136 bit,
`weight_binding` 143 bit, `output_binding` 533 bit, `src_rsp_record`
1874 bit) and the weight/params/LIF loader layout.

Generator `tools/gen_p10_records.py` (RTL-owned, firmware untouched):

| Check | Result | Log |
|---|---|---|
| 84-node bundle, 110,720 B <= 128 KiB | PASS | `/tmp/eits_p10_s1/gen_records.log` |
| SHA-256 | `ca2052a30a18d7d245ac0fbc10e2e01005c4e7c9c0bf28c852b6c937af36ba63` | `/tmp/eits_p10_s1/records.bundle.sha256` |
| header CRC-32 | `0x749234a4` | `/tmp/eits_p10_s1/records.map.json` |
| section SHA-256 (6/6) | PASS | `/tmp/eits_p10_s1/gen_records.log` |
| command/proof/release intrinsic + release mirror (84/84) | PASS | generator `--check` |
| identity overlay (84/84) | PASS | generator `--check-identity-overlay` |

Record loader `eits_p10_record_loader.v`:

| Check | Result | Log |
|---|---|---|
| `iverilog -g2012 -Wall` compile | rc=0 | `/tmp/eits_p10_s1/loader_syntax.log` |
| Verilator `--lint-only -Wall` | 0 warnings | `/tmp/eits_p10_s1/lint_verilator.log` |
| Yosys `hierarchy/check` | 0 problems | `/tmp/eits_p10_s1/yosys_check.log` |
| TB 1 record + 84 records + backpressure + negative + canonical oracles | PASS checks=1551 errors=0 | `/tmp/eits_p10_s1/tb_run.log` |
| Pins 8 pinned + 40 canonical | 48/48 OK, 0 FAILED | `/tmp/eits_p10_s1/pins.log` |

OOC (100 MHz, GowinSynthesis, `GW5AST-LV138FPG676AC1/I0`, no CST/SDC):

| Top | LUT | ALU | FF | BSRAM | DSP | Fmax (MHz) | Slack (ns) | Result |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| `eits_p10_record_loader` | 1,085 | 95 | 11,236 | 0 | 0 | 138.176 | +2.763 | PASS >=100 MHz |

Raw log and report: `/tmp/eits_p10_s1/ooc_loader.log`,
`/tmp/eits_p10_s1/ooc/eits_p10_record_loader_ooc/impl/gwsynthesis/eits_p10_record_loader_syn.rpt.html`.

Scope note: this is OOC synthesis only.  No place-and-route, bitstream, board
action or full-engine top was run in S1.

## Session S2 — P8-04 camera CDC + preprocess (2026-11-10)

Status: `P8-04_READY` (functional); one timing waiver
`W-P10-PREPROCESS` (75.151 MHz OOC, 50 MHz top-clock plan).

Files:
- `eits_p10_cam_cdc_bridge.v`
- `eits_p10_preprocess.v`
- `tools/gen_preprocess_vectors.py`
- `tb/tb_eits_p10_preprocess.v`, `tb/tb_eits_p10_cam_cdc.v`,
  `tb/tb_eits_p10_cam_preprocess.v`

Freeze: `INTEGRATION_ADDENDUM.md` section 17 (source layout, PRE_* map, fit
rule, bilinear/nearest/gray/homography, scratch, CHW writer).

### Golden vectors

```
python3 tools/gen_preprocess_vectors.py --out /tmp/eits_p10_s2_vectors --check-oracle
```
`VECGEN: oracle check PASS checks=73 errors=0`; five expected tensors plus the
1280x720 source frame, SHA-256 in `vectors.json`
(`/tmp/eits_p10_s2_vecgen.log`).

### Testbenches

| TB | Command | Result | Log |
|---|---|---|---|
| preprocess (4 models + perspective + cfg errors) | `iverilog -g2012 -Wall -s tb_eits_p10_preprocess ...; vvp` | `PASS checks=28692 errors=0` | `/tmp/eits_p10_s2_pre_tb.log` |
| camera CDC bridge (2 frames, full/empty, overflow) | `iverilog ... -s tb_eits_p10_cam_cdc ...; vvp` | `PASS checks=560 errors=0` | `/tmp/eits_p10_s2_camcdc.log` |
| camera -> FIFO -> ODMA -> preprocess -> tensor | `iverilog ... -s tb_eits_p10_cam_preprocess ...; vvp` | `PASS checks=80647 errors=0` | `/tmp/eits_p10_s2_campre.log` |

The preprocess TB compares every written 32-byte beat with the Python oracle
for coarse, helmet, plate identity, plate perspective and OCR, and checks four
configuration-error cases.  The integration TB streams one real 1280x720
RGB565 frame from `src_frame.hex` through the writer, the 512x256 async FIFO,
the ODMA client-3 of `eits_p10_ddr_subsys` and the coarse preprocess, then
compares all 57,600 camera beats and all 23,040 tensor beats.

### Lint / Yosys / compile

```
verilator --lint-only -Wall -Wno-DECLFILENAME --top-module eits_p10_preprocess eits_p10_preprocess.v
verilator --lint-only -Wall -Wno-DECLFILENAME --top-module eits_p10_cam_cdc_bridge \
  eits_p10_cam_cdc_bridge.v eits_p10_cam_ring_writer.v eits_p10_async_fifo.v
yosys -q -p "read_verilog -sv ...; hierarchy -top ...; check"
iverilog -g2012 -Wall -Wno-timescale -f rtl.f -s eits_engine_top_full ...
iverilog -g2012 -Wall -Wno-timescale -f tb.f -s tb_eits_p10_preprocess ...
```
Verilator 0 warnings (`/tmp/eits_p10_s2_lint_pre.log`,
`/tmp/eits_p10_s2_lint_cam.log`); Yosys 0 problems (only the existing
`homo`/`cfg_homo` small-array notes, `/tmp/eits_p10_s2_yosys_pre.log`,
`/tmp/eits_p10_s2_yosys_cam.log`); `rtl.f` and all three TB compiles rc=0
(`/tmp/eits_p10_s2_rtl_f_compile.log`, `/tmp/eits_p10_s2_tb_*_compile.log`).

### OOC Gowin (100 MHz constraint, no CST/SDC)

| Top | LUT | ALU | FF | BSRAM | DSP (MULTALU27X18 / MULT12X12 / MULT27X36 / MULTADDALU12X12) | Fmax (MHz) | Slack (ns) |
|---|---:|---:|---:|---:|---|---:|---:|
| `eits_p10_preprocess` | 12585 | 1512 | 16655 | 25 | 20 / 5 / 10 / 1 | 75.151 | -3.307 |
| `eits_p10_cam_cdc_bridge` | 468 | 171 | 996 | 8 | 0 | 129.538 (cmos_pclk), 228.741 (dma_clk) | +2.280 |

Logs: `/tmp/eits_p10_s2_ooc_pre8.log` (report tree
`/tmp/eits_p10_s2_ooc_pre8/.../eits_p10_preprocess_syn.rpt.html`),
`/tmp/eits_p10_s2_ooc_cam.log` (`eits_p10_cam_cdc_bridge_syn.rpt.html`).

Waiver W-P10-PREPROCESS: the preprocess fails the 100 MHz OOC target.  Two
pipeline iterations raised it from 42.883 to 75.151 MHz (registered pixel
extraction/accumulator, five-stage row geometry, 48-bit RNE divider with a
final rounding stage, precomputed left/right edges).  The remaining critical
path is the nearest-LUT index/read into `p_cache_miss` and the 48-bit
homography divider.  The block is safe at 50 MHz (100/2) for the S3 top; to
reach 100 MHz, add a registered `sx_lut` read + one more setup stage and split
the divider compare/subtract, then re-run OOC.  This is a timing waiver, not a
functional failure.

Pins after all edits: `sha256sum -c` 8/8 pinned + 40/40 canonical = 48 OK
(`/tmp/eits_p10_s2_pins.log`).  No canonical, Verification, firmware or
Documents file was modified; no impl P&R output changed (the only impl mtime
is an external Gowin IDE process-config timestamp; `impl_p10/` is empty and no
P&R ran).

## Session S3 — preprocess 100 MHz closure (2026-11-11)

`eits_p10_preprocess` was pipelined (registered LUT ports, split 48-bit
divider compare/apply, registered row products, split coarse/nearest and
row/rect stages, registered start/rect checks).  Arithmetic is unchanged; the
four-model TB still passes all 28,692 checks and the camera->DMA->preprocess
integration TB passes 80,647 checks.

OOC Gowin (100 MHz, no CST/SDC):

| Top | LUT | ALU | FF | BSRAM | Fmax (MHz) | Slack (ns) |
|---|---:|---:|---:|---:|---:|---:|
| `eits_p10_preprocess` | 5,410 | 1,584 | 5,636 | 26 | 108.640 | +0.795 |

Logs: `/tmp/eits_p10_s3_ooc/pre_final.log`,
`/tmp/eits_p10_s3_ooc/pre_final/eits_p10_preprocess_ooc/impl/gwsynthesis/eits_p10_preprocess_syn.rpt.html`.
**W-P10-PREPROCESS is closed.**

## Session S3 — full-engine OOC (synthesis estimate, not signoff)

| Top | LUT | ALU | FF | BSRAM | Fmax (MHz) |
|---|---:|---:|---:|---:|---:|
| `eits_engine_top_full` | 9,001 | 3,960 | 16,344 | 148 | 41.343 |

Vendor primitives, no simulation model.  This is a synthesis estimate, not a
routed result.  The engine one-node smoke does not pass (numeric
`WAIT_NUM_PERMIT` stall); no top OOC or 84-node result is claimed.  See
`worklogs/RTL_STATUS.md` §S3.

## Campaign P10 — DDR subsystem rework, GowinSynthesis OOC (2026-11-11, stamp 20261111_1630)

Command: `src/rtl_p10/syn/20261111_1630/run_ooc_ddr_subsys.sh` (`gw_sh build_p10_ooc.tcl`, 100 MHz, no CST/SDC;
GW5AST-LV138FPG676AC1/I0, device version B). Text reports: `src/rtl_p10/syn/20261111_1630/`
(`ooc_ddr_subsys.log` ends with `rc=0`; SHA-256 list `SHA256SUMS.txt`).

| Top | LUT | ALU | FF | BSRAM | Fmax clk / hclk (MHz) | Worst slack (ns) |
|---|---:|---:|---:|---:|---:|---:|
| `eits_p10_ddr_subsys` (lane D rework: `eits_p10_fifo`/`ddr_dataq` with `syn_ramstyle="distributed_ram"`) | 10,824 | 296 | 17,788 | 2 | 116.149 / 204.155 | +1.390 |

The log carries seven `IF0005: Not support distributed RAM in current device`. GW5AST-138B has no SSRAM
(Spec lines 1157-1158, UG300E), so every "LUTRAM" array became flip-flops plus a read multiplexer:
BSRAM 18 -> 2 as planned, but LUT 2,602 -> 10,824 and FF 1,572 -> 17,788 against the Phase-1 numbers above.
The lane D Yosys proxy (4,222 LUT) did not show this. The RTL Plan cut item "DMA FIFOs to distributed RAM" is
therefore not realisable on this device; P8-03e (BSRAM <= 2) is met by count only. Memory-style rules
(BSRAM or flip-flops with explicit attributes, never `distributed_ram`) replace it; this OOC is repeated after
that change. Clock-period check only: no P&R number is claimed.

## Campaign P10 — Phase 13 MM/RG OOC & MEM-E Remediation (2026-11-11, stamps 20261111_2000_MM, 20261111_2033_RG, 20261111_2308_MEME)

Reports in `src/rtl_p10/syn/20261111_2000_MM/`, `src/rtl_p10/syn/20261111_2033_RG/`, and `src/rtl_p10/syn/20261111_2308_MEME/`.

| Top | Stamp | LUT | ALU | FF | BSRAM | DSP | Fmax (MHz) | Notes |
|---|---|---:|---:|---:|---:|---:|---:|---|
| `eits_p10_ddr_hub` | `2000_MM` | 4,675 | 260 | 4,768 | 0 | 0 | 111.794 | 5-client hub + arbiter + AHB64 RC bridge |
| `eits_p10_eng_xing` | `2000_MM` | 1,680 | 64 | 6,419 | 0 | 0 | 189.215 | sync/async engine-to-DDR crossing FIFOs |
| `eits_p10_regs_traf` + `eits_p10_traffic` | `2033_RG` | 428 | 190 | 246 | 0 | 2 | 127.389 | Q1 traffic safety core + APB regs |
| `eits_p10_ddr_subsys` (post MEM-E) | `2308_MEME` | 5,274 | 288 | 5,500 | 2 | 0 | 117.165 | `0` `IF0005` warnings; LUT `-5,550`, FF `-12,288` vs `1630` |

## Campaign P10 — Phase 12 WP8 Engine Top & C3 Area Reduction OOC (2026-11-12, stamps 20261112_0800_wp8, 20261112_1040_dw_c3)

Reports in `src/rtl_p10/syn/20261112_0800_wp8/` and `src/rtl_p10/syn/20261112_1040_dw_c3/` (50 MHz constraint):

| Top | Stamp | LUT | ALU | Logic (LUT+ALU) | FF | BSRAM (syn) | Fmax (MHz) | Notes |
|---|---|---:|---:|---:|---:|---:|---:|---|
| `eits_engine_top_full` (`ooc/`) | `0800_wp8` | 95,611 | 15,398 | 111,009 | 69,589 | 238 | 32.514 | Pre-C3 intermediate OOC (`52` levels) |
| `eits_engine_top_full` (`ooc_final/`) | `0800_wp8` | 95,816 | 15,456 | 111,272 | 72,280 | 238 | 26.796 | Final WP8 OOC (`40` levels, slack `-11.786 ns`, `u_hub -> u_tc`) |
| `eits_source_hub` | `0800_wp8` | 52,619 | 680 | 53,299 | 18,170 | 126 | 66.152 | DW formatter OOC alone `38,359` logic (`38,309 LUT + 50 ALU`) |
| `eits_conv_tile_controller` | `0800_wp8` | 13,069 | 3,990 | 17,059 | 3,479 | 0 | 61.136 | `18` logic levels |
| `eits_shared_numeric_domain` | `0800_wp8` | 18,653 | 7,311 | 25,964 | 19,144 | 0 | 74.453 | `16` logic levels |
| `eits_p10_engine_island` | `0800_wp8` | 104,232 | 17,391 | 121,623 | 78,370 | 256 | 29.731 | Engine + `eits_p10_preprocess` (`43` levels) |

After swapping in `eits_p10_source_hub_c3` / `eits_p10_dw_row_formatter_c3`:
- Yosys ABC LUT4 on DW core: `26,256 -> 23,959 LUT4` (`-2,297`, `-8.8%`; per `worklogs/RTL_STATUS.md`).
- Whole-chip pre-clean `20261112_1040_dw_c3/eits_soc_top_p10_syn.rpt.html`: `136,565` logic (`116,680 LUT + 19,885 ALU`) / `138,240` (`99%`), FF `104,864`, BSRAM `319/340` (still inflated by `eits_p10_sim_prim.v`).

## Campaign P10 — Whole-Chip Synthesis & P&R (`eits_soc_top_p10`, 2026-11-12, stamps 20261112_1108_clean, 20261112_1108_pnr)

- **Whole-Chip Synthesis (`src/rtl_p10/syn/20261112_1108_clean/eits_soc_top_p10_syn.rpt.html`)**:
  - Logic: **116,526 LUT** + **19,887 ALU** = **136,413 / 138,240 (99%)** (margin `1,827`); Registers: **103,809 / 139,140 (75%)** (`103,808 FF` + `1 DLCE` latch).
  - Subtree rollup (`eits_soc_top_p10_syn_resource.html`): `g_p10.u_isl` = `114,996` logic (`u_eng` = `104,667`, of which `u_hub` = `43,301` [`u_dw` self `19,427` LUT, `u_stem` self `16,093` LUT]; `u_pre` = `7,833`), non-engine SoC = `21,417`.
  - BSRAM reported by synthesis (inferred + explicit split): **241 / 340 (71%)** (`48 SP + 62 SDPB + 35 SDPX9B + 96 DPB`); DSP: `30 MULTALU27X18`, `213 MULT12X12`, `22 MULT27X36`, `1 MULTADDALU12X12`.
  - Pre-route Fmax estimates: `clk` **110.682 MHz** (`50` MHz), `cmos_pclk` **43.948 MHz** (`50` MHz), `ae350 CLKOUT0` **88.996 MHz** (`50` MHz), `ae350 CLKOUT2` **42.618 MHz** (`50` MHz), `neural_clk` **30.749 MHz** (`50` MHz, 41 logic levels, worst path `u_hub/u_guarded/expected_q_0_s0 -> u_tc`, slack `-12.020 ns`), `tmds` **54.303 MHz** (`74.167` MHz), `dma fclkdiv` **42.939 MHz** (`100` MHz, 27 logic levels in `g_hub.u_ddr_hub/u_arb`).
- **Whole-Chip P&R (`impl_p10/20261112_1108_pnr/pnr/eits_soc_top_p10.rpt.txt` & `gw_sh.log`)**:
  - Note: First attempt `impl_p10/20261112_1040_pnr/` failed at netlist parsing (`PA2122`) because `eits_p10_sim_prim.v` was included; fixed in `run_build_p10.sh` for `20261112_1108_pnr`.
  - Post-placement resource usage (`eits_soc_top_p10.rpt.txt`): **CLS 69,099 / 69,120 (100%, 21 slices free)**, **Logic 137,226 / 138,240 (100%: 116,453 LUT + 20,773 ALU)**, **Register 103,809 / 139,140 (75%)**, **BSRAM 329 / 340 (97%: 48 SP, 115 SDPB, 70 SDPX9B, 96 DPB)**, **DSP 181.5 / 298 (61%)**, `PRIMARY 8/8`, `LW 8/8`.
  - Outcome: Placement completed in `16m56s`, but routing failed after `3h59m48s` with **`ERROR (PR0004): There are total 153977 unrouted nets`**. No post-route timing report (`.tr.html`) or bitstream (`.fs`) was produced. Whole-chip area/BSRAM reduction (~17k–30k logic headroom for routing + `nonconv`/LIF integration) is required before re-running P&R.

## Campaign P10 — Phase 1 Complete Engine OOC (`eits_engine_top_full`, `nonconv` + LIF, 2026-11-17, stamp `20261117_stage1`)

Reports in `src/rtl_p10/syn/20261117_stage1/ooc_final/eits_engine_top_full/` (`build_p10_ooc.tcl`, 50 MHz constraint, part `GW5AST-LV138FPG676AC1/I0` dev B, real RTL without `eits_p10_sim_prim.v`):
- **Engine OOC totals (`eits_engine_top_full_syn.rpt.html`)**:
  - **Logic**: **133,294** (**113,076 LUT** + **20,218 ALU**) / `138,240` (`97%`); **Register (FF)**: **91,683** / `139,140` (`66%`, `0` latches).
  - **BSRAM**: **229 / 340** (`68%`: `48 SP + 6 SDPB + 11 SDPX9B + 164 DPB`); **SSRAM (`IF0005`)**: `0` warnings.
  - **DSP primitives**: `9 MULTALU27X18 + 216 MULT12X12 + 12 MULT27X36` (`u_ext` 7 DSP, `u_lif` 2 DSP, `u_tc` 13, `u_sl` 5, `u_os/u_core` 3, `u_tw` 2, `u_par` 1; ADD reuses the 12 shared RQ lanes on `u_nd` with `0` extra DSPs).
  - **OOC Fmax (`clk`)**: **24.676 MHz** (`50.000 MHz` constraint, slack `-11.913 ns`, 39 logic levels, worst path inside `u_tc/tc_src_ctl_record_165_s -> u_tc/phase_q_0_s0`; neither `u_ext` nor `u_lif` is on the critical cone).
- **Subtree breakdown (`eits_engine_top_full_syn_resource.html`)**:
  - `u_nc` self: `1,237 LUT + 377 ALU`, `1,305 FF`; `u_ext` (`eits_p10_nonconv_ext`): `6,217 LUT + 278 ALU`, `3,193 FF`, `1 BSRAM` (`m2_ram`); `u_add`: `338 LUT + 396 ALU`, `109 FF`; `u_up2x`: `29 LUT`, `27 FF`; `u_m2` + `u_mean`: `297 LUT + 108 ALU`, `320 FF`.
  - `u_lif` self: `3,037 LUT + 149 ALU`, `7,240 FF`; `u_lif_state`: `1,000 LUT + 364 ALU`, `406 FF`, `64 BSRAM`; `u_spike_store` + `u_core`: `1,064 LUT + 567 ALU`, `732 FF`, `4 BSRAM`; `u_lif_vec`: `220 LUT + 352 ALU`; `u_lif_join`: `2,165 LUT + 1,167 ALU`, `3,689 FF`.
  - Whole-chip Note: Because `u_hub` (`C3`) + non-engine SoC (`21,417`) already totaled `136,413` pre-LIF/ADD, `P12-10` area reduction (~30k+ logic + BSRAM consolidation) remains required before full-chip P&R closure.

## Campaign P10 — P&R routability and OOC re-measure (`20261121_ooc`, 2026-11-21)

| Top | Stamp | Flow | LUT | ALU | Logic | FF | BSRAM | Fmax (MHz) | Notes |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| `eits_engine_top_full` (`src/rtl_p10/syn/20261121_ooc/`) | `20261121_ooc` | OOC GowinSynthesis, 50 MHz, `build_p10_ooc.tcl`, 105-file closure | 45,237 | 7,831 | **53,068** | 36,063 | **161** | **62.678** | 19 logic levels, slack **+4.046 ns**; `IF0005 = 0`. Same tree as the whole-chip build `impl_p10/20261121_stage2_p4/`. |
| `eits_soc_top_p10` (`impl_p10/20261121_stage2_p4/`) | `20261121_stage2_p4` | whole chip, `place_option 4` / `route_option 2` | — | — | 81,778 (P&R) | 64,584 | 323 | — | **237 unrouted nets** (`PR0004`), CLS 61,331/69,120 (89 %), DSP 160/298. Best measured configuration; routing did not close, so no post-route timing exists. |

Routing matrix on identical RTL (`place_option 4` unless stated): `route_option 2` **237**; `route_option 0` **383**; `route_option 1` **22,693**; `place_option 3` / `route_option 2` **1,621** (this is the previous session's baseline); `-max_fanout 32` **3,997**; loader-slot pointer variant (562 fewer LUTs) **518** at place4 and **3,985** at place3 — the variant was reverted because it measured worse for routability. `-timing_driven 0` and `-resource_sharing 1` leave the synthesis area unchanged.

### Round 2 (2026-11-21): the 237-net floor

| Flow (`eits_soc_top_p10`) | Stamp | Netlist | Unrouted | CLS | Logic/FF | BSRAM |
|---|---|---|---:|---|---:|---:|
| place4 / route2, tree before the wiring cut | `20261121_stage2_p4` | 68,627 LUT syn | **237** | 61,331 (89 %) | 81,778 / 64,584 | 323 |
| place4 / route2, tree after the wiring cut (tile controller no longer forwards the 2 x 1536-bit vectors) | `20261121_stage2_l` | 69,189 LUT syn (identical totals) | **237** | 61,331 | 81,778 / 64,584 | 323 |
| + `-max_fanout 256` | `20261121_stage2_m` | +54 FF | 303 | — | — | — |
| + `-max_fanout 128` | `20261121_stage2_n` | — | 589 | — | — | — |
| rewired tree, `-timing_driven 0` (P&R ignores the timing objective) | `20261121_stage2_o` | 69,189 LUT syn | **237** | 61,331 | 81,778 / 64,584 | 323 |

Two different netlists and the timing-driven / non-timing-driven P&R all give exactly 237: the failure set is structural, not placement noise (FINDING-14/16 in `worklogs/RTL_STATUS.md`). The wiring cut is bit-exact (engine smoke `checks=51`, chain `checks=57`) and neutral for P&R.

### Whole-chip pre-route timing per clock (winning configuration, `impl_p10/20261121_stage2_l/eits_soc_top_p10_syn.rpt.html`)

| Clock | Constraint (MHz) | Actual Fmax (MHz) | Logic levels |
|---|---:|---:|---:|
| `clk` | 50.000 | 121.849 | 10 |
| `cmos_pclk` | 50.000 | 58.018 | 20 |
| `u_clk_rst/u_pll_ae350/…/CLKOUT0` | 50.000 | 80.610 | 15 |
| `u_clk_rst/u_pll_ae350/…/CLKOUT2` | 50.000 | 62.060 | 19 |
| **`u_clk_rst/u_pll_neural/…/CLKOUT1` (engine)** | 50.000 | **51.572** | 23 |
| `u_tmds_pll/…/CLKOUT1` (pixel) | 74.167 | 60.975 | — |
| `u_eits_ddr3_shell/u_main_pll/…/CLKOUT2` | 400.000 | 1239.388 | — |
| `u_eits_ddr3_shell/…/fclkdiv/CLKOUT` (DDR UI) | 100.000 | 57.984 | — |

The engine domain (`neural` `CLKOUT1`) went from 30.749 MHz (12/11) and 24.676 MHz (17/11 OOC) to **51.572 MHz** — the area work of the last sessions also cleared the engine timing cone. Pre-route estimates only: post-route STA does not exist while routing leaves 237 nets.
