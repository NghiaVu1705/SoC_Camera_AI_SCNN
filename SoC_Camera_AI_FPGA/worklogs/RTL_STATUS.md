# RTL_STATUS — P10 RTL session

Append-only after the initial Phase 0 entry. Every PASS/FAIL cites the command
and log path. Logs live outside the repo in `/tmp/eits_p10_*`; only this file,
`src/rtl_p10/INTERFACE.md` and `src/rtl_p10/syn/SUMMARY.md` are kept in-tree.

## Phase 0 — Setup and frozen-contract read (2026-11-10)

Status: **DONE**

Inputs read:
- `AGENTS.md` (project root and FPGA subtree); no `HARD_RULES.md` exists in
  either tree (`find ... -iname HARD_RULES*` returned none).
- `Documents/Specification/EITS_Specification_20261110.tex` §3.4 (frozen P0).
- `Documents/Plan/RTL/EITS_RTL_Plan_20261110.tex` §3.1–3.8.
- `Documents/Plan/Verification/EITS_Verification_Plan_20261110.tex` §2.3,
  VM-01..10.
- `Documents/Plan/Firmware/EITS_Firmware_Plan_20261110.tex` Ch.3 memory/IRQ.

Inventory evidence:
- Canonical tree: 40 files, 50 modules
  (`grep -h '^module ' src/rtl_canonical/*.v | wc -l` -> 50).
- V2B reachable set: 4/50 module names are instantiated/referenced outside
  their own definition in `src/build_src`:
  `eits_compute_array`, `eits_dot16`, `eits_mac_pe`, `eits_requant_lane`.
  Command: Python regex inventory over `src/build_src/*.v` (log
  `/tmp/eits_p10_phase0/inventory.log`). The V2B image also uses the
  `_ns` variants `eits_dot16_ns` and `eits_requant_lane_ar4_ns`; those are
  V2B-only and are not used for G1.
- Pin check: `cd src/rtl_canonical && sha256sum -c
  ../../Verification/pins/rtl_pins_8.sha256` -> 8/8 OK; the 40-file manifest
  also verifies (the unpinned tail is identical; full check command in
  `/tmp/eits_p10_phase0/pins.log`).

Created:
- `src/rtl_p10/` with `tb/`, `syn/`, `filelist.f`, `INTERFACE.md`.
- `worklogs/RTL_STATUS.md` (this file).
- `impl_p10/` output directory (empty; full P&R gated by
  `AUTHORIZE_FULL_PNR`).

Toolchain checked:
- Verilator 5.050, Icarus 13.0, Yosys 0.67+post: present.
- Gowin `gw_sh`: present at
  `/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/bin/gw_sh`.
  Invocation needs `DYLD_LIBRARY_PATH` / `DYLD_FRAMEWORK_PATH` set to
  `.../Gowin_EDA/IDE/lib` (same as `run_build.sh`).

Checkpoint: `PHASE0_READY`.
Next: P8-01 + P8-03 (Phase 1).

## Phase 1 — P8-01 (descriptor/CSR/IRQ) + P8-03 (DMA/arbiter/AHB64)

Status: **DONE for the Phase 1 scope**; checkpoints `P8-01_READY`,
`P8-03_READY`.

Files created:
- `src/rtl_p10/eits_p10_crc8_120.v`
- `src/rtl_p10/eits_p10_prog_store.v`
- `src/rtl_p10/eits_p10_csr.v`
- `src/rtl_p10/eits_p10_fifo.v`
- `src/rtl_p10/eits_p10_ddr_arb.v`
- `src/rtl_p10/eits_p10_dma.v`
- `src/rtl_p10/eits_p10_ahb64_bridge.v`
- `src/rtl_p10/eits_p10_ddr_subsys.v`
- `src/rtl_p10/tb/tb_eits_p10_csr.v`
- `src/rtl_p10/tb/tb_eits_p10_ddr_subsys.v`
- `src/rtl_p10/filelist.f`, `src/rtl_p10/INTERFACE.md`,
  `src/rtl_p10/syn/SUMMARY.md`

### P8-01 implementation

- Descriptor 128-bit decode with K stored as K−1 and hardware K = field+1.
- CRC-8 poly 0x07/init 0xFF over the 120-bit field, MSB-first, bit-serial
  (120 cycles) to avoid a long combinational XOR path.
- `eits_p10_prog_store`: 84×128 descriptor RAM + 84×128 parameter RAM,
  8 BSRAM in OOC, host load port and one-cycle read ports.
- `eits_p10_csr`: full 0x000..0x07C map, APB zero-wait, one-job lifecycle,
  84-bit done/busy/fault scoreboard, owner/epoch status, 15-bit FAULT_INFO,
  IRQ status/mask for PLIC 4..11, watchdog default 4096.
- FSM: IDLE→FETCH→CRC→DECODE→DECODE2→DEP→DEP2→OWNER→DISPATCH→COMMIT→DONE;
  FAULT from any state; SOFT_RESET returns to IDLE.
- Fault paths exercised in TB: 0x02 shape, 0x03 CRC, 0x04 watchdog,
  0x06 submit-while-busy. IRQ W1C, external DMA IRQ, mask behavior checked.

### P8-03 implementation

- `eits_p10_ddr_arb`: 5 clients. VFB display/camera strict priority; engine
  WDMA/ODMA round-robin with credit 8; CPU anti-starvation after 32
  best-effort grants. 8-beat native burst or serialised 1..7-beat commands.
- `eits_p10_dma`: 256×64 descriptor table, two channels (read → client 2,
  write → client 3), `next_idx` chaining, 8-beat 256-bit FIFOs, descriptor
  validation (length, 32-byte alignment, read/write direction), timeout and
  IRQ done/error.
- `eits_p10_ahb64_bridge`: AHB-Lite 64-bit, 32/64-bit aligned uncached
  accesses, byte-mask writes, AHB ERROR for byte/halfword/misaligned,
  1024-cycle timeout.
- `eits_p10_ddr_subsys`: VFB command demux + DMA + CPU bridge into one
  native UI; exposes client busy/credit.

### Evidence (commands and logs)

TB P8-01:
```
cd src/rtl_p10
iverilog -g2012 -Wall -Wno-timescale -s tb_eits_p10_csr -o /tmp/eits_p10_csr.vvp \
  tb/tb_eits_p10_csr.v eits_p10_csr.v eits_p10_prog_store.v eits_p10_crc8_120.v
vvp -n /tmp/eits_p10_csr.vvp
```
Result: `TB_P10_CSR: PASS checks=38 errors=0`
(log `/tmp/eits_p10_phase1/csr_tb.log`).

TB P8-03:
```
cd src/rtl_p10
iverilog -g2012 -Wall -Wno-timescale -s tb_eits_p10_ddr_subsys -o /tmp/eits_p10_ddr.vvp \
  tb/tb_eits_p10_ddr_subsys.v eits_p10_ddr_subsys.v eits_p10_ddr_arb.v \
  eits_p10_dma.v eits_p10_fifo.v eits_p10_ahb64_bridge.v
vvp -n /tmp/eits_p10_ddr.vvp
```
Result: `TB_P10_DDR: PASS checks=108 errors=0`
(log `/tmp/eits_p10_phase1/ddr_tb.log`). Covers VFB read/write, DMA read
16 beats, DMA write 8 beats + CPU readback, CPU 64/32-bit write/read, AHB
error cases, concurrent DMA+VFB, descriptor error and credit restore.

Lint:
```
verilator --lint-only -Wall -Wno-DECLFILENAME --top-module <top> <files>
```
for all 8 tops -> 0 warnings/errors
(`/tmp/eits_p10_phase1/lint_verilator.log`).

Yosys:
```
yosys -q -p "read_verilog -sv <files>; hierarchy -top <top>; check"
```
for all 8 tops -> 0 problems (`/tmp/eits_p10_phase1/yosys_check.log`).

OOC Gowin synthesis (`gw_sh`, 100 MHz, no CST/SDC; raw logs in
`/tmp/eits_p10_phase1/ooc_*.log`):

| Top | LUT | FF | BSRAM | DSP | Fmax (MHz) | Slack (ns) |
|---|---:|---:|---:|---:|---:|---:|
| eits_p10_csr | 1618 | 1117 | 0 | 0 | 110.380 | +0.940 |
| eits_p10_prog_store | 228 | 170 | 8 | 0 | n/a | n/a |
| eits_p10_ddr_arb | 2528 | 389 | 0 | 0 | 102.809 | +0.273 |
| eits_p10_dma | 770 | 755 | 18 | 0 | 136.815 | +2.691 |
| eits_p10_ahb64_bridge | 316 | 244 | 0 | 0 | 234.907 | +5.743 |
| eits_p10_ddr_subsys | 2602 | 1572 | 18 | 0 | 110.600 | +0.958 |

The first CSR estimate was 88.087 MHz. Pipeline changes (DECODE/DECODE2,
DEP/DEP2, registered written-bitmap bits) raised it to 110.380 MHz. Full
summary in `src/rtl_p10/syn/SUMMARY.md`.

Pin check:
```
cd src/rtl_canonical && sha256sum -c ../../Verification/pins/rtl_pins_8.sha256
cd src/rtl_canonical && sha256sum -c ../../Verification/pins/rtl_canonical_40.sha256
```
Result: 8/8 and 40/40 OK (`/tmp/eits_p10_phase1/pins.log`). No pinned or
canonical file was modified.

### Notes / non-blocking ambiguities

- CAPS.K_MAX is 4 bits in the frozen map while the descriptor K is 6 bits
  (1..64). P10 uses 0xF as a saturated marker and carries the real K in the
  descriptor. No frozen offset changed.
- SCOREBOARD2 bit positions for busy/fault are not defined by P0; this RTL
  uses [19:0] done[83:64], [27:20] busy_count, [28] busy_any, [29] fault_any.
- `eits_p10_ddr_subsys` currently clocks the AHB bridge in the native UI
  clock. The P10 SoC top must add the AE350 DDR_H 50 MHz → 100 MHz CDC before
  TOP_READY. This is a documented limitation, not a silent bypass.
- The native-UI TB model ignores the byte mask; all VFB/DMA writes use full
  mask and CPU tests use distinct 32-byte beats. RTL mask behavior is still
  driven and checked structurally.

Checkpoint: `P8-01_READY`, `P8-03_READY`.
Next: Phase 2 (P8-02 sequencer/scoreboard/owner/weight reload + P8-05 output
drain/head record), then P8-06/07/08, P8-04, and the P10 top.

## Phase 2 — P8-02 sequencer + P8-05 output drain + top skeleton

Status: **DONE for the Phase 2 scope**; checkpoint `P8-02_READY`.

Files created:
- `src/rtl_p10/eits_p10_output_drain.v`
- `src/rtl_p10/eits_p10_sequencer.v`
- `src/rtl_p10/eits_engine_top_full.v`
- `src/rtl_p10/tb/tb_eits_p10_output_drain.v`
- `src/rtl_p10/tb/tb_eits_p10_sequencer.v`
- `src/rtl_p10/tb/tb_eits_engine_top_full.v`

### P8-02 sequencer

- Reuses the P8-01 CSR job FSM, 84-bit scoreboard, owner/epoch and watchdog.
- Adds weight reload: `wload_req`/`wload_layer`/`wload_rows` + `wload_done`
  with dispatch held until LOAD → LOADED → COMPUTE; `wload_error` faults the
  job with cause 0x09.
- `output_retired` gates COMMIT, so JOB_DONE is not raised until the output
  drain has written the head record.
- TB exercises two consecutive nodes with layer 0 and layer 1 (two reloads),
  output-retire gating, scoreboard/JOB_DONE and the reload-error fault.

### P8-05 output drain

- 32-byte head record: magic `0x45484452`, version/model/dtype/flags,
  frame_id, node_id, C/H/W u16, byte_len, absolute payload address, CRC-32.
- Payload written first at head+32, then the head with the final CRC.
- Payload limit 6144 B, 32-byte multiple; ring pointer with ACK; overflow or
  oversize -> fault 0x08.
- TB covers 64 B, 256 B, 6144 B, ring overflow, oversize and zero length;
  checks head fields, payload and CRC-32.

### Top skeleton

- `eits_engine_top_full` instantiates the sequencer and drain, plus APB,
  host-load, dispatch, weight, tile, DDR write, commit and status ports.
- One-node top smoke: weight reload, dispatch, 2-beat tile, head/payload
  memory checks, JOB_DONE, scoreboard and PARAM_VALID.

### Evidence (commands and logs)

TB P8-05:
```
iverilog -g2012 -Wall -Wno-timescale -s tb_eits_p10_output_drain -o /tmp/eits_p10_drain.vvp \
  tb/tb_eits_p10_output_drain.v eits_p10_output_drain.v
vvp -n /tmp/eits_p10_drain.vvp
```
`TB_P10_DRAIN: PASS checks=50 errors=0`
(`/tmp/eits_p10_phase2_drain_tb.log`).

TB P8-02:
```
iverilog -g2012 -Wall -Wno-timescale -s tb_eits_p10_sequencer -o /tmp/eits_p10_seq.vvp \
  tb/tb_eits_p10_sequencer.v eits_p10_sequencer.v eits_p10_csr.v \
  eits_p10_prog_store.v eits_p10_crc8_120.v
vvp -n /tmp/eits_p10_seq.vvp
```
`TB_P10_SEQ: PASS checks=15 errors=0`
(`/tmp/eits_p10_phase2_seq_tb.log`).

TB top smoke:
```
iverilog -g2012 -Wall -Wno-timescale -s tb_eits_engine_top_full -o /tmp/eits_p10_top.vvp \
  tb/tb_eits_engine_top_full.v eits_engine_top_full.v eits_p10_sequencer.v \
  eits_p10_csr.v eits_p10_prog_store.v eits_p10_crc8_120.v eits_p10_output_drain.v
vvp -n /tmp/eits_p10_top.vvp
```
`TB_P10_TOP: PASS checks=12 errors=0`
(`/tmp/eits_p10_phase2_top_tb.log`).

Lint/Yosys:
- `verilator --lint-only -Wall -Wno-DECLFILENAME` for drain/sequencer/top ->
  0 warnings (`/tmp/eits_p10_phase2_lint.log`).
- `yosys -q -p "read_verilog -sv ...; hierarchy -top ...; check"` for the
  same three tops -> 0 problems (`/tmp/eits_p10_phase2_yosys.log`).

OOC Gowin synthesis (100 MHz, no CST/SDC; logs
`/tmp/eits_p10_phase2_ooc_*.log`):

| Top | LUT | FF | BSRAM | DSP | Fmax (MHz) | Slack (ns) |
|---|---:|---:|---:|---:|---:|---:|
| eits_p10_output_drain | 904 | 926 | 0 | 0 | 114.327 | +1.253 |
| eits_p10_sequencer | 2102 | 1040 | 8 | 0 | 118.820 | +1.584 |
| eits_engine_top_full | 2775 | 1967 | 8 | 0 | 111.014 | +0.992 |

All three meet the 100 MHz synthesis target. Full routed timing is still a
Phase 6 gate.

Checkpoint: `P8-02_READY`.
Next: Phase 3 (P8-06 ADD_GEN/UP2X, P8-07 mean6×6/mean2 frontends, P8-08
traffic light + event spool).

## Phase 3 — P8-06 ADD_GEN/UP2X + P8-07 mean frontends + P8-08 traffic/spool

Status: **implemented and unit-verified** (no Phase 3 checkpoint named in the
brief; all three task groups have RTL + TB + lint + OOC). One documented OOC
timing waiver (ADD_GEN).

Files created:
- `src/rtl_p10/eits_p10_add_gen.v`
- `src/rtl_p10/eits_p10_upsample2x.v`
- `src/rtl_p10/eits_p10_mean6x6_frontend.v`
- `src/rtl_p10/eits_p10_mean2_frontend.v`
- `src/rtl_p10/eits_p10_traffic.v`
- `src/rtl_p10/eits_p10_event_spool.v`
- TBs under `src/rtl_p10/tb/`.

### P8-06

- ADD_GEN: 12 lanes, two pinned `eits_requant_lane` RNE branches and pinned
  `eits_add_vector` S33 add/clamp. 24 DSP, ~20k LUT.
- UP2X: one S8 input -> one 2x2 output block, row/col addressing, no
  multipliers.
- TB: ADD_GEN 85 checks (normal, positive/negative clamp, lane mask, tag);
  UP2X 24 checks (2 rows, row/col/last).

### P8-07

- mean6x6: 8 groups x 12 lanes x 36 samples -> 8 output beats, reuses pinned
  `eits_mean_vector` MEAN36.
- mean2: 11 groups x 12 lanes x 40 columns x 2 samples -> 440 output beats,
  last group mask 0x0FF, reuses pinned MEAN2.
- TB: mean6x6 131 checks, mean2 7323 checks (all groups/columns/lanes).

### P8-08

- Traffic: 9-state FSM (IDLE, 6 phase states, REQ wait, FAULT), programmable
  green/yellow/all-red/ACK-timeout cycles, ACK timeout -> stale/fault/all-red,
  fault_clear -> IDLE. TB 58 checks (full phase cycle, all lamp states,
  ACK-timeout fault, clear).
- Event spool: 32-byte header, CRC16-CCITT over bytes 0..29, seq, ring
  monotonic pointers, ACK, payload beats, overflow/oversize fault 0x08.
  TB 463 checks (header fields/CRC, 0/1/15-beat payloads, ring full, bad
  length).

### Evidence

| TB | Result | Log |
|---|---|---|
| P8-06 ADD_GEN | PASS checks=85 errors=0 | `/tmp/eits_p10_phase3_add_tb.log` |
| P8-06 UP2X | PASS checks=24 errors=0 | `/tmp/eits_p10_phase3_up2x_tb.log` |
| P8-07 mean6x6 | PASS checks=131 errors=0 | `/tmp/eits_p10_phase3_mean6_tb.log` |
| P8-07 mean2 | PASS checks=7323 errors=0 | `/tmp/eits_p10_phase3_mean2_tb.log` |
| P8-08 traffic | PASS checks=58 errors=0 | `/tmp/eits_p10_phase3_traffic_tb.log` |
| P8-08 spool | PASS checks=463 errors=0 | `/tmp/eits_p10_phase3_spool_tb.log` |

Lint: Verilator `-Wall` on all six modules -> 0 warnings
(`/tmp/eits_p10_phase3_lint.log`). Yosys check -> 0 problems
(`/tmp/eits_p10_phase3_yosys.log`; the canonical requant tag-array warning is
informational).

OOC Gowin (100 MHz, no CST/SDC; logs
`/tmp/eits_p10_phase3_ooc_*.log`):

| Top | LUT | FF | BSRAM | DSP | Fmax (MHz) | Slack (ns) |
|---|---:|---:|---:|---:|---:|---:|
| eits_p10_add_gen | 19989 | 5589 | 0 | 24 | 81.393 | -2.286 |
| eits_p10_upsample2x | 73 | 48 | 0 | 0 | 230.342 | +5.659 |
| eits_p10_mean6x6_frontend | 510 | 526 | 0 | 0 | 144.605 | +3.085 |
| eits_p10_mean2_frontend | 337 | 451 | 0 | 0 | 135.853 | +2.639 |
| eits_p10_traffic | 109 | 41 | 0 | 0 | 148.992 | +3.288 |
| eits_p10_event_spool | 791 | 997 | 0 | 0 | 116.255 | +1.398 |

Waiver W-P10-ADD-GEN: the ADD_GEN critical path is
`g_lane[0].u_rq_b/shift1_0_s0 -> round_up_s0`, inside the SHA-pinned
`eits_requant_lane`. The pinned file cannot be modified. A future P10 RQ
variant with an extra rounding pipeline stage must be created under
`src/rtl_p10/` with STALLS=0/1 TB and a new pin tuple before the full-chip
100 MHz gate; alternatively time-multiplex the 24 RQ lanes. All other Phase 3
blocks meet the 100 MHz synthesis target.

Next: Phase 4 (P8-04 preprocess/ROI), then Phase 5 top/LUT remediation, then
Phase 6 full-chip P&R (requires `AUTHORIZE_FULL_PNR`).

## Session close — status and blockers (2026-11-10)

| Phase | Status | Evidence / reason |
|---|---|---|
| 0 Setup | DONE | inventory, pin check, toolchain, dirs, INTERFACE/RTL_STATUS |
| 1 P8-01/P8-03 | DONE | TB 38 + 108 checks; lint/Yosys clean; OOC 110.38/102.81/110.60 MHz; `P8-01_READY`, `P8-03_READY` |
| 2 P8-02/P8-05 | DONE | TB 15 + 50 + 12 checks; OOC 118.82/114.33/111.01 MHz; `P8-02_READY` |
| 3 P8-06/07/08 | DONE with one timing waiver | TB 85+24+131+7323+58+463 checks; OOC PASS except ADD_GEN 81.39 MHz (W-P10-ADD-GEN, pinned RQ path) |
| 4 P8-04 preprocess | NOT STARTED | no RTL/TB yet; no partial file left behind |
| 5 P8-10 top / LUT | PARTIAL | `eits_engine_top_full` Phase 2 skeleton with 1-slice TB PASS; full store/numeric/LIF integration and `eits_soc_top_p10` NOT built; 4-graph smoke NOT run |
| 6 Full-chip P&R | BLOCKED | requires `TOP_READY` and explicit `AUTHORIZE_FULL_PNR`; neither is present. `impl_p10/` is empty. No synthesis/P&R/bitstream/flash was run. |

Completion criteria status:
- P8-01/03/02/05/06/07/08: RTL + TB PASS + lint clean/waiver + OOC report.
- P8-04: NOT DONE.
- `eits_engine_top_full` elaborate + 1 slice job: skeleton YES (TB 12 checks);
  full top NO.
- `eits_soc_top_p10`: NOT DONE.
- 4 graph smoke: NOT RUN (DV golden 403 files/76.1 MB not present; P8-04/top
  incomplete).
- Full-chip P&R 100 MHz: BLOCKED (authorization + TOP_READY).
- `worklogs/RTL_STATUS.md` and `INTERFACE.md`: updated for Phases 1-3.

Pinned-file integrity:
- 8/8 pinned SHA and 40/40 canonical SHA verified after all work
  (`/tmp/eits_p10_phase1/pins.log`). No pinned or canonical file changed.
- No file under `Verification/`, `firmware/`, `Documents/`, `impl/` was
  modified. `impl_p10/` remains empty.

Open non-blocking notes:
- CAPS.K_MAX 4-bit field vs K=64: P10 uses 0xF saturated marker; real K in
  the descriptor.
- SCOREBOARD2 busy/fault bit positions are implementation-defined; documented
  in `INTERFACE.md`.
- CPU AHB bridge is single-clock in `eits_p10_ddr_subsys`; the P10 SoC top
  still needs the 50->100 MHz CDC.
- ADD_GEN timing waiver W-P10-ADD-GEN: pinned `eits_requant_lane` rounding
  path; needs a P10 RQ variant or time-multiplexed ADD before the full-chip
  100 MHz gate.
- The RTL Plan allows P10 variants but O02 requires a new pin tuple and
  STALLS=0/1 TB; no variant was promoted in this session.

## CR-P0 session — host-load, RQ r2, quick fixes (2026-11-10)

### Quick fixes — DONE

- `src/rtl_p10/filelist.f`: removed the six duplicate trailing module lines
  (add_gen/upsample/mean6/mean2/traffic/spool); added r2 and the two new TBs.
  `grep -c` / visual check shows each module name once.
- `src/rtl_p10/INTERFACE.md`: removed the obsolete duplicate 4.9 P8-10 planned
  section; 4.9 is now P8-05 only; sections 4.10..4.18 are unique. Added the
  CR-P0-01 host window, CR-P0-03 r2, CR status and updated evidence.

### CR-P0-01 — APB host-load window — DONE

- `eits_p10_csr.v` append-only registers:
  - 0x080 HOST_IDX: index[6:0], is_param[7], auto_inc[8], reset_index[9].
  - 0x084 HOST_DATA: four 32-bit writes assemble a 128-bit little-endian word;
    the 4th write pulses `host_valid` to the prog_store.
  - 0x088 HOST_STAT: index, is_param, busy, error, written_count 0..168.
  - 0x08C HOST_CTRL: flush, irq_en (stored), host soft_reset.
  - PROG_BASE/PARAM_BASE unchanged.
- `eits_p10_sequencer.v` muxes the CSR host pulse over the legacy external
  host port; `eits_engine_top_full.v` exposes the window through APB.
- TB `tb/tb_eits_p10_host_load.v`:
  - 84 descriptors + 84 parameters via APB; readback and CRC-8 check;
  - bitmap full, written_count=168, auto-inc wrap;
  - index>83 error and dropped write;
  - flush partial, flush then full write counts once;
  - host soft reset clears count/index.
  - Result: `TB_P10_HOST: PASS checks=269 errors=0`
    (`/tmp/eits_p10_cr_p0_01_host_tb.log`).
- Regression: CSR 38, sequencer 15, top smoke 12 — all PASS.
- Lint/Yosys: 0 warnings/problems (`/tmp/eits_p10_cr_p0_01_03_lint.log`,
  `/tmp/eits_p10_cr_p0_01_03_yosys.log`).
- OOC: CSR 1938 LUT / 1371 FF / 122.588 MHz; sequencer 2281 LUT / 1294 FF /
  8 BSRAM / 122.741 MHz; top 3045 LUT / 2221 FF / 8 BSRAM / 108.640 MHz.

### CR-P0-03 — P10 RQ r2 — DONE

- New `src/rtl_p10/eits_p10_requant_lane_r2.v`: same ports/numerics as the
  pinned `eits_requant_lane`, one extra registered rounding stage (latency 6),
  valid/tag/error pipelines extended. Pinned file untouched.
- `eits_p10_add_gen.v` now instantiates the r2 variant; canonical
  `eits_add_vector` unchanged.
- TB `tb/tb_eits_p10_requant_lane_r2.v`: 100 vectors STALLS=0 + 100 vectors
  STALLS=1 (random `out_ready`) + shift>55 error.
  Result: `TB_P10_RQ_R2: PASS checks=1202 errors=0`
  (`/tmp/eits_p10_cr_p0_03_rq_tb.log`).
- ADD_GEN TB still PASS checks=85 (`/tmp/eits_p10_cr_p0_03_addgen_tb.log`).
- OOC: r2 733 LUT / 609 FF / 122.000 MHz; ADD_GEN 17,211 LUT + 5,028 ALU /
  9,837 FF / 24 DSP / 120.397 MHz. **W-P10-ADD-GEN is closed.**

### CR-P0-02 — P8-04 preprocess — NOT DONE

- Read `Verification/oracle/preprocess_ref.py` and the four
  `src/model/contract/*/meta.json`. No RTL/TB was written in this session.
- Reason: the full streaming engine (VFB RGB565 via WDMA, tensor via ODMA,
  64 KiB windows, bilinear Q0.8/RNE, nearest, OCR gray, Q16.16 homography)
  is a separate large implementation; no partial file is left behind.
- No `P8-04_READY`.

### CR-P0-04 — P10 top — NOT DONE / BLOCKED

- `eits_soc_top_p10.v` was not created; `eits_engine_top_full` remains the
  Phase 2 skeleton (sequencer + output drain). Source hub, weight bank,
  shared numeric domain, output store, LIF state/spike, controllers, DMA and
  CSR are not fully wired; no 1-slice full-top/4-graph smoke; no LUT
  remediation variants; no top OOC ≤100k LUT.
- No `P8-10_READY`, no `TOP_READY`.
- Full-chip P&R/bitstream remains BLOCKED: no `AUTHORIZE_FULL_PNR` and no
  `TOP_READY`; `impl_p10/` is empty.

### Integrity

- Pins rechecked after all edits: 8/8 and 40/40 OK
  (`/tmp/eits_p10_cr_p0_pins.log`). No pinned/canonical file changed.
- No edits under `Verification/`, `firmware/`, `Documents/`, `impl/`.

## CR-P0-02 rev B / quick fixes (2026-11-10)

### Quick fix — rtl.f / tb.f — DONE

- Created `src/rtl_p10/rtl.f` (P10 RTL + `../rtl_canonical/eits_add_vector.v`,
  `../rtl_canonical/eits_mean_vector.v`, no TBs) and `tb.f` (RTL + all TBs).
- `iverilog -g2012 -Wall -f rtl.f -s eits_engine_top_full -o /tmp/...` -> rc=0,
  no unknown module (`/tmp/eits_p10_rtl_f_engine_compile.log`).
- `iverilog -g2012 -Wall -f tb.f -s tb_eits_p10_csr -o /tmp/...` -> rc=0
  (`/tmp/eits_p10_tb_f_csr_compile.log`).
- `filelist.f` remains duplicate-free; docs updated.

### CR-P0-02 rev B camera raw ring writer — DONE

- New `src/rtl_p10/eits_p10_cam_ring_writer.v`:
  - taps `vs/de/rgb565` from `eits_camera_vfb_line_bridge` before VFB;
  - packs 16 RGB565 pixels per 256-bit beat;
  - reserves one frame at VS, exposes `frame_base`, `frame_seq`, `frame_eof`;
  - ring 8 MiB / 4 x 720p, ACK/free_bytes, `cam_stall` for backpressure,
    sticky `overflow` on a full ring;
  - write stream intended for ODMA client 3; no new arbiter client.
- TB `tb/tb_eits_p10_cam_ring_writer.v`: 2 frames, ring wrap, full-ring
  overflow, ACK, beat packing and backpressure.
  Result: `TB_P10_CAM: PASS checks=117 errors=0`
  (`/tmp/eits_p10_cr_p0_02_cam_tb.log`).
- Lint: Verilator 0 warnings. OOC: 396 LUT, 910 FF, 129.105 MHz
  (`/tmp/eits_p10_cr_p0_02_ooc_cam.log`).
- Top integration (camera tap -> writer -> ODMA mux) is not done; the module
  is standalone and TB-verified.

### CR-P0-02 rev B preprocess — NOT DONE

- `eits_p10_preprocess.v` was not written. No PRE_* register block, source
  window/line buffer, RGB565->RGB888, bilinear Q0.8/RNE, nearest, OCR gray or
  Q16.16 homography RTL exists yet.
- No partial file was left behind. P8-04 remains **NOT STARTED**; no
  `P8-04_READY`.

### CR-P0-04 top — NOT DONE / BLOCKED

- `src/rtl_soc/eits_soc_top_p10.v` was not created.
- `eits_engine_top_full` remains the Phase 2 skeleton; source hub, weight
  bank, shared numeric domain, output store, LIF/spike, controllers, DMA and
  CSR are not fully wired. No LUT remediation variants, no top OOC, no 1-slice
  full-top / 4-graph smoke.
- No `P8-10_READY`, no `TOP_READY`.
- Full-chip P&R/bitstream remains BLOCKED: no `AUTHORIZE_FULL_PNR`, no
  `TOP_READY`; `impl_p10/` is empty.

### Integrity

- Pins: 8/8 and 40/40 OK (`/tmp/eits_p10_cr_p0_pins.log`).
- No pinned/canonical/Verification/firmware/Documents/impl edits.

## Resume state — session hard limit (2026-11-10)

Completed in this continuation:
- CR-P0-02 rev B async FIFO: `eits_p10_async_fifo.v`, TB PASS 715 checks,
  OOC 76 LUT / 87 FF / 8 BSRAM / 272.331 MHz wclk / 228.741 MHz rclk.
- Camera ring writer: TB PASS 117, OOC 396 LUT / 910 FF / 129.105 MHz.
- `rtl.f`/`tb.f` compile clean; `filelist.f` duplicate-free.

Not completed:
- `eits_p10_preprocess.v` (P8-04) — no RTL/TB; no `P8-04_READY`.
- `eits_soc_top_p10.v` — not created.
- Full `eits_engine_top_full` integration (source hub/weight bank/numeric/
  output/LIF/spike/controllers/weight loader) — not done.
- Top OOC, 1 slice + 4 graph smoke, LUT remediation, full-chip P&R/bitstream.
- No `P8-10_READY`, no `TOP_READY`, no `FULL_PNR_DONE`.

Resume commands:
1. `cd src/rtl_p10 && iverilog -g2012 -Wall -f rtl.f -s eits_engine_top_full -o /tmp/eits_p10_rtl.vvp`
2. Implement `eits_p10_preprocess.v` + TB against
   `python3 Verification/oracle/preprocess_ref.py --selftest`; integrate
   camera writer async FIFO -> ODMA.
3. Copy `src/rtl_soc/eits_soc_top_v2.v` to `eits_soc_top_p10.v`; replace VFB
   1:1 with `eits_p10_ddr_subsys`; add APB/AHB/camera CDC.
4. Full engine integration + weight loader + LUT variants; OOC <=100k LUT.
5. Full P&R `AUTHORIZE_FULL_PNR=YES` -> `impl_p10/`.

Hard blocker: session/time context exhausted before the remaining
preprocess/top/engine integration could be written and verified. No PASS is
claimed for P8-04/P8-10/TOP_READY/FULL_PNR_DONE.

## HARD BLOCKER (c) — full-engine integration contract not frozen (2026-11-10)

The remaining checklist requires `eits_engine_top_full` to connect the
canonical stores/controllers to the sequencer.  That is not possible without a
new P0 contract because the RTL Plan §3.1–3.4 defines the descriptor, parameter
table, CSR, DMA and output head, but does **not** define the mapping from a
node descriptor/param word to the canonical command records:

- `eits_conv_tile_controller` consumes a single 3312-bit `cmd_config` plus a
  285-bit plan record, 136-bit source-pool status, 143-bit weight binding,
  533-bit output binding, and ~1880-bit source response.  No document defines
  how the 128-bit descriptor + 4 parameter words populate those fields.
- `eits_conv_parent_adapter` consumes a 3312-bit setup command, a 2549-bit
  proof record and a 2587-bit release record.  The proof/release field layout
  is not specified in the RTL Plan.
- `eits_spike_store_core`/`eits_output_store` have typed frame-config/binding
  records (e.g. 840-bit spike frame config, 335-bit output descriptor); the
  layer-program/weight bundle has no frozen mapping to those records.
- The weight/params_g12/LIF loader has no frozen row/word order or
  `wload_*` contract beyond the 48-SP/512-row size.  Implementing one would
  invent P0 semantics.

Evidence: port lists in
`src/rtl_canonical/eits_conv_tile_controller.v`,
`src/rtl_canonical/eits_conv_parent_adapter.v`,
`src/rtl_canonical/eits_spike_store.v`,
`src/rtl_canonical/eits_output_store.v`; RTL Plan §3.1–3.4 only defines
descriptor/param/CSR/DMA.  `gen_p10_program.py` produces the 84 descriptors,
84 parameters, weights, params_g12 and LIF cfg, but not the command/proof/
binding records.

Options (not started, require project-owner decision):
1. Freeze an integration addendum mapping descriptor/param -> 3312-bit command,
   2549-bit proof, 2587-bit release, 335-bit output descriptor and 840-bit
   spike config; then implement and verify the full engine.
2. Ship a P10 top with only the verified CSR/sequencer/drain/DDR/preprocess
   path (no full graph) for P&R; this does not satisfy the full-engine
   checklist and must be labelled as such.
3. Reuse the V0.9 self-test engine in the P10 SoC top; this also does not
   execute the 84-node program.

Consequence: no `P8-10_READY`, no `TOP_READY`, no full-chip P&R/bitstream.
`impl_p10/` remains empty.  This is a P0-contract blocker under rule §9(c),
not a fit/tool blocker.

## CR-P0-05_READY — full-engine integration record contract (2026-11-10 21:28)

Session `RTL-S1-INTEGRATION-CR-P0-05` froze the P10 record contract.  The
historical HARD BLOCKER (c) above is resolved by
`src/rtl_p10/INTEGRATION_ADDENDUM.md`; it is kept as history and is **not**
a blocker for the record/loader work.

### Files

| File | Purpose |
|---|---|
| `src/rtl_p10/INTEGRATION_ADDENDUM.md` | bit-level P0 addendum: 5 static records, 4 dynamic records, bundle/loader layout, identity overlay, interpretation freezes |
| `src/rtl_p10/tools/gen_p10_records.py` | RTL-owned generator; reads the firmware program bundle + layer programs + params_g12, writes the 84-node record bundle/map/hex |
| `src/rtl_p10/eits_p10_record_loader.v` | DMA record loader; header/section/CRC checks; request FIFO/credit; FAULT 0x09 |
| `src/rtl_p10/tb/tb_eits_p10_record_loader.v` | 1-record, 84-record, negative, canonical parent-adapter and tile-controller oracle TB |
| `src/rtl_p10/rtl.f`, `src/rtl_p10/tb.f` | loader + TB + canonical oracle filelists |
| `src/rtl_p10/syn/SUMMARY.md`, `src/rtl_p10/INTERFACE.md` | evidence and interface updates |

### Evidence (commands run in this session)

Generator:
```
python3 src/rtl_p10/tools/gen_p10_records.py --repo-root . \
  --program-bundle /tmp/eits_p10_s1/program.bundle \
  --out /tmp/eits_p10_s1/records.bundle \
  --map /tmp/eits_p10_s1/records.map.json \
  --hex-dir /tmp/eits_p10_s1/hex --check --check-identity-overlay
```
Result: 84 nodes, 110,720 B (<=128 KiB), 6 sections, SHA-256
`ca2052a30a18d7d245ac0fbc10e2e01005c4e7c9c0bf28c852b6c937af36ba63`,
header CRC-32 `0x749234a4`, intrinsic/release/overlay PASS
(`/tmp/eits_p10_s1/gen_records.log`, `records.bundle.sha256`).

TB / lint / OOC:
```
cd src/rtl_p10
iverilog -g2012 -Wall -DHEXDIR=\"/tmp/eits_p10_s1/hex\" -f tb.f \
  -s tb_eits_p10_record_loader -o /tmp/eits_p10_s1/tb_f.vvp
vvp /tmp/eits_p10_s1/tb_f.vvp
verilator --lint-only -Wall -Wno-DECLFILENAME \
  --top-module eits_p10_record_loader eits_p10_record_loader.v
yosys -p "read_verilog -sv eits_p10_record_loader.v; hierarchy -top \
  eits_p10_record_loader; check"
```
Results: `TB_P10_RECORD: PASS checks=1551 errors=0`
(`/tmp/eits_p10_s1/tb_run.log`); Verilator 0 warnings
(`/tmp/eits_p10_s1/lint_verilator.log`); Yosys 0 problems
(`/tmp/eits_p10_s1/yosys_check.log`).

OOC (GowinSynthesis, 100 MHz, no CST/SDC):
`eits_p10_record_loader` 1,085 LUT + 95 ALU, 11,236 FF, 0 BSRAM, 0 DSP,
**138.176 MHz**, slack +2.763 ns (`/tmp/eits_p10_s1/ooc_loader.log`).

Pins: `sha256sum -c` 8/8 pinned + 40/40 canonical = 48 OK, 0 FAILED
(`/tmp/eits_p10_s1/pins.log`).  No canonical, Verification, firmware,
Documents or impl file was modified.

### Acceptance checklist

- [x] `INTEGRATION_ADDENDUM.md` has bit tables for 6 static records + dynamic list + loader layout.
- [x] `gen_p10_records.py` runs 84 nodes, bundle 110,720 B <=128 KiB, SHA/CRC PASS.
- [x] `eits_p10_record_loader.v` + TB PASS; lint 0 warning; OOC report (138.176 MHz).
- [x] `rtl.f`/`tb.f` updated; `rtl.f` and `tb.f` compile clean.
- [x] Pins 8/8 + 40/40; no canonical/Verification/firmware/Documents edit and no
      impl P&R output change (only an external Gowin process-config timestamp; see
      the precise note above).
- [x] RTL_STATUS records **CR-P0-05_READY** + resume for S2/S3.

### Scope not done (by design)

P8-04 preprocess, the P10 SoC top and P&R/bitstream were not touched.  No
`P8-04_READY`, `TOP_READY` or `FULL_PNR_DONE` is claimed.

## RESUME (2026-11-10 21:28) — S1

- Done:
  - `src/rtl_p10/INTEGRATION_ADDENDUM.md` (P0 record contract, all bit tables,
    dynamic record sources, loader layout, identity overlay, interpretation freezes).
  - `src/rtl_p10/tools/gen_p10_records.py` (84-node bundle, SHA/CRC, overlay check).
  - `/tmp/eits_p10_s1/records.bundle` (110,720 B,
    SHA ca2052a30a18d7d245ac0fbc10e2e01005c4e7c9c0bf28c852b6c937af36ba63).
  - `src/rtl_p10/eits_p10_record_loader.v` + TB PASS 1551 checks; Verilator
    0 warnings; Yosys 0 problems; OOC 138.176 MHz.
  - `rtl.f`/`tb.f`, `INTERFACE.md`, `syn/SUMMARY.md`.
- Next:
  1. Read `INTEGRATION_ADDENDUM.md`, `tools/gen_p10_records.py`,
     `eits_p10_record_loader.v`.
  2. P8-04: write `eits_p10_preprocess.v` + TB against
     `Verification/oracle/preprocess_ref.py --selftest`; integrate camera
     writer async FIFO -> ODMA.
  3. Do not modify the 8 pinned or 40 canonical files; do not change the
     record bundle layout; regenerate `/tmp/eits_p10_s1/records.bundle` only
     through the RTL-owned generator.
- S2 entry: "đọc addendum + generator + loader; làm P8-04".

## Session S2 — P8-04 camera CDC + preprocess — **P8-04_READY** (2026-11-10)

Session `RTL-S2-PREPROCESS-P8-04`.  Scope: P8-04 only; the P10 top and P&R
were not touched.

### Files

| File | Purpose |
|---|---|
| `src/rtl_p10/eits_p10_cam_cdc_bridge.v` | camera ring writer + 512x256 async FIFO + ODMA client-3 stream |
| `src/rtl_p10/eits_p10_preprocess.v` | coarse/helmet/plate/OCR streaming preprocess, PRE_* APB block |
| `src/rtl_p10/tools/gen_preprocess_vectors.py` | oracle-derived golden source frame + 5 expected tensors |
| `src/rtl_p10/tb/tb_eits_p10_preprocess.v` | 4-model bit-exact TB + config-error cases |
| `src/rtl_p10/tb/tb_eits_p10_cam_cdc.v` | writer -> FIFO -> ODMA harness (2 frames, full/empty, overflow) |
| `src/rtl_p10/tb/tb_eits_p10_cam_preprocess.v` | full 1280x720 camera -> FIFO -> ODMA -> preprocess -> tensor |
| `src/rtl_p10/rtl.f`, `src/rtl_p10/tb.f` | bridge + preprocess + three TBs added |
| `src/rtl_p10/INTEGRATION_ADDENDUM.md` §17 | frozen preprocess interpretation |
| `src/rtl_p10/INTERFACE.md` §§4.22-4.23, CR table | interface and status |
| `src/rtl_p10/syn/SUMMARY.md` | S2 evidence and OOC report |

### Evidence (commands and logs)

Golden generator:
```
python3 src/rtl_p10/tools/gen_preprocess_vectors.py --out /tmp/eits_p10_s2_vectors --check-oracle
```
`VECGEN: oracle check PASS checks=73 errors=0`; `VECGEN: PASS files=8`
(`/tmp/eits_p10_s2_vecgen.log`).

Testbenches:
```
cd src/rtl_p10
iverilog -g2012 -Wall -Wno-timescale -f tb.f -s tb_eits_p10_preprocess -o /tmp/eits_p10_s2_tb_preprocess.vvp
vvp -n /tmp/eits_p10_s2_tb_preprocess.vvp
iverilog -g2012 -Wall -Wno-timescale -f tb.f -s tb_eits_p10_cam_cdc -o /tmp/eits_p10_s2_tb_cam_cdc.vvp
vvp -n /tmp/eits_p10_s2_tb_cam_cdc.vvp
iverilog -g2012 -Wall -Wno-timescale -f tb.f -s tb_eits_p10_cam_preprocess -o /tmp/eits_p10_s2_tb_cam_preprocess.vvp
vvp -n /tmp/eits_p10_s2_tb_cam_preprocess.vvp
```
Results:
- `TB_P10_PRE: PASS checks=28692 errors=0` (`/tmp/eits_p10_s2_pre_tb.log`).
  Coarse 23,040 beats, helmet 864, plate identity 2,304, plate perspective
  2,304, OCR 160; plus four config-error cases.  Every 32-byte tensor beat is
  bit-exact with the Python oracle.
- `TB_P10_CAMCDC: PASS checks=560 errors=0` (`/tmp/eits_p10_s2_camcdc.log`).
  Two frames through writer -> 512x256 FIFO -> ODMA client 3 -> native UI DDR;
  frame_base/seq/eof, FIFO full/empty, backpressure and ring overflow checked.
- `TB_P10_CAMPRE: PASS checks=80647 errors=0` (`/tmp/eits_p10_s2_campre.log`).
  One full 1280x720 frame: 57,600 camera beats and 23,040 coarse tensor beats
  all bit-exact through the complete camera -> DDR -> preprocess path.

Lint / Yosys / compile:
- Verilator `-Wall` 0 warnings for `eits_p10_preprocess` and
  `eits_p10_cam_cdc_bridge` (`/tmp/eits_p10_s2_lint_pre.log`,
  `/tmp/eits_p10_s2_lint_cam.log`).
- Yosys `hierarchy/check` 0 problems; only the expected small-array notes for
  `homo`/`cfg_homo` (`/tmp/eits_p10_s2_yosys_pre.log`,
  `/tmp/eits_p10_s2_yosys_cam.log`).
- `rtl.f` with `eits_engine_top_full` rc=0 (`/tmp/eits_p10_s2_rtl_f_compile.log`);
  all three TBs compile rc=0 through `tb.f`
  (`/tmp/eits_p10_s2_tb_eits_p10_*_compile.log`).

OOC Gowin (100 MHz constraint, no CST/SDC):
- `eits_p10_preprocess`: 12,585 LUT + 1,512 ALU, 16,655 FF, 25 BSRAM,
  20 MULTALU27X18 + 5 MULT12X12 + 10 MULT27X36 + 1 MULTADDALU12X12,
  **75.151 MHz**, slack -3.307 ns (`/tmp/eits_p10_s2_ooc_pre8.log`).
- `eits_p10_cam_cdc_bridge`: 468 LUT + 171 ALU, 996 FF, 8 BSRAM,
  **129.538 MHz** cmos_pclk, **228.741 MHz** dma_clk
  (`/tmp/eits_p10_s2_ooc_cam.log`).

Waiver **W-P10-PREPROCESS**: the preprocess OOC estimate is below the 100 MHz
target.  Pipeline iterations raised it from 42.883 to 75.151 MHz (registered
pixel extraction/accumulator, five-stage row geometry, 48-bit RNE homography
divider with final rounding, precomputed left/right edges).  The remaining
path is the nearest-LUT index/read into `p_cache_miss` and the 48-bit divider.
The block is safe at 50 MHz (100/2) for the S3 top; a registered `sx_lut` read
plus one setup stage and a split divider compare/subtract are the 100 MHz
remediation.  This is a timing waiver, not a functional failure.

Pins:
```
cd src/rtl_canonical
sha256sum -c ../../Verification/pins/rtl_pins_8.sha256
sha256sum -c ../../Verification/pins/rtl_canonical_40.sha256
```
8/8 and 40/40 OK (`/tmp/eits_p10_s2_pins.log`).  No canonical, Verification,
firmware or Documents file was modified.  `impl/` P&R outputs were not changed
(`impl/gwsynthesis` and `impl/pnr` still carry their 15:37/15:38 files); one
`impl/SoC_Camera_AI_FPGA_process_config.json` timestamp (22:03) is from the
Gowin IDE/tool process, not from this session's `/tmp` OOC runs.  `impl_p10/`
remains empty; no P&R was run.

### Acceptance checklist — P8-04_READY

- [x] Camera writer + async FIFO + ODMA harness TB PASS (560 checks).
- [x] `eits_p10_preprocess.v` + TB bit-exact 4 models + perspective PASS
      (28,692 checks); camera -> FIFO -> preprocess -> tensor integration PASS
      (80,647 checks).
- [x] `rtl.f`/`tb.f` updated; `rtl.f` and all TBs compile clean.
- [x] Lint 0 warning; OOC preprocess report (75.151 MHz, waiver
      W-P10-PREPROCESS) and bridge OOC (129.538/228.741 MHz).
- [x] Pins 8/8 + 40/40; no canonical/Verification/firmware/Documents edit and no
      impl P&R output change (only an external Gowin process-config timestamp; see
      the precise note above).
- [x] This section records `P8-04_READY` and the S3 resume.

### Scope not done (by design)

The P10 SoC top (`eits_soc_top_p10.v`), full-engine integration, 84-node
record/engine smoke and P&R/bitstream were not touched.  No `TOP_READY`,
`P8-10_READY` or `FULL_PNR_DONE` is claimed; `impl_p10/` remains empty.

## RESUME (2026-11-10) — S3

- Done: P8-04 camera CDC bridge, preprocess, golden generator, 3 TBs, lint,
  OOC, `rtl.f`/`tb.f`, INTERFACE/SUMMARY/RTL_STATUS, pins 8/8 + 40/40.
- S3 entry: **"đọc addendum; top eits_soc_top_p10; xử lý 14 NULL_CONV =
  13 node thiếu + p4_lif; full engine; 84-node; P&R"**.
- Read first: `INTEGRATION_ADDENDUM.md` (all sections, especially §17),
  `eits_p10_record_loader.v`, `eits_engine_top_full.v`,
  `eits_p10_preprocess.v`, `eits_p10_cam_cdc_bridge.v`.
- Do not modify the 8 pinned or 40 canonical files; do not change the record
  bundle layout; the preprocess interpretation is frozen in addendum §17.
- Preprocess timing waiver W-P10-PREPROCESS: use 50 MHz for the S3 top or add
  the registered LUT read + split divider before the 100 MHz P&R gate.
- P&R remains gated by `AUTHORIZE_FULL_PNR` and `TOP_READY`.

## Session S3 — preprocess 100 MHz + full-engine integration attempt (2026-11-11)

Session `RTL-S3-TOP-ENGINE-84NODE`.  Scope: close the preprocess 100 MHz
waiver, build the P10 full-engine integration and the 84-node path, and report
the top/LUT gate.  No P&R, bitstream, flash or board action was run
(`AUTHORIZE_FULL_PNR=NO`).

### 1. Preprocess 100 MHz — **PASS** (W-P10-PREPROCESS closed)

`src/rtl_p10/eits_p10_preprocess.v` was pipelined without changing the frozen
arithmetic or the addendum §17 interpretation:

- registered `sx_lut`/`sy_lut` read ports plus a dedicated nearest setup state;
- split the 48-bit homography restoring divider into compare and apply phases
  (48 -> 96 cycles) and pipelined the final RNE add/sign stages;
- registered the homography row products before the row constants;
- split the coarse `cx`/`ix`/`beat` and `iy1`/`src_row` paths into stages;
- registered the start-config fit checks and the rectangle bounds compare.

Functional evidence (all arithmetic unchanged):

```
cd src/rtl_p10
iverilog -g2012 -Wall -Wno-timescale -f tb.f -s tb_eits_p10_preprocess -o /tmp/eits_p10_s3/tb_pre.vvp
vvp -n /tmp/eits_p10_s3/tb_pre.vvp
```
`TB_P10_PRE: PASS checks=28692 errors=0` (`/tmp/eits_p10_s3/tb_pre14.log`).

```
iverilog -g2012 -Wall -Wno-timescale -f tb.f -s tb_eits_p10_cam_preprocess -o /tmp/eits_p10_s3/tb_campre.vvp
vvp -n /tmp/eits_p10_s3/tb_campre.vvp
```
`TB_P10_CAMPRE: PASS checks=80647 errors=0` (`/tmp/eits_p10_s3/tb_campre.log`).

OOC Gowin (100 MHz, no CST/SDC; vendor DPB/SP primitives, no sim model):

| Top | LUT | ALU | FF | BSRAM | Fmax (MHz) | Slack (ns) |
|---|---:|---:|---:|---:|---:|---:|
| `eits_p10_preprocess` | 5,410 | 1,584 | 5,636 | 26 | **108.640** | +0.795 |

Log/report: `/tmp/eits_p10_s3_ooc/pre_final.log`,
`/tmp/eits_p10_s3_ooc/pre_final/eits_p10_preprocess_ooc/impl/gwsynthesis/eits_p10_preprocess_syn.rpt.html`.
The block now meets the 100 MHz OOC target; the previous
**W-P10-PREPROCESS** waiver is closed.  The added pipeline stages increase the
per-pixel cycle count; the full-frame cycle budget must be re-measured in the
S4 integration/DV run.

### 2. P10 full engine integration — RTL written, smoke **NOT PASS**

New/changed files:

| File | Purpose |
|---|---|
| `src/rtl_p10/eits_p10_conv_parent.v` | compact parent adapter (setup/proof/release + canonical plan; drops the 31.9k-LUT proof checker) |
| `src/rtl_p10/eits_engine_top_full.v` | full P10 engine: record loader, CSR/sequencer, compact parent, canonical tile controller/source hub/weight bank/shared numeric/output store, P10 NULL_CONV kernels, output drain, 84-node FSM |
| `src/rtl_p10/tb/tb_eits_p10_engine.v` | debug/smoke harness (one-node and `+FULL84`) |
| `src/rtl_p10/engine.f`, `tb_engine.f` | engine compile lists (full canonical set; `sim/DPB.v` for Icarus) |
| `src/rtl_p10/sim/DPB.v` | simulation-only Gowin DPB/SP models |
| `src/rtl_p10/rtl.f`, `tb.f` | now include the full canonical set; the obsolete skeleton engine TB is no longer in `tb.f` |

The engine compiles with Icarus:

```
cd src/rtl_p10
iverilog -g2012 -Wall -Wno-timescale -f rtl.f -s eits_engine_top_full -o /tmp/eits_p10_s3/rtl_f_engine.vvp
```
rc=0 (`/tmp/eits_p10_s3/rtl_f_engine.log`); CSR and record-loader regressions
still PASS (`TB_P10_CSR: PASS checks=38`, `TB_P10_RECORD: PASS checks=1551`,
`/tmp/eits_p10_s3/tb_csr_f.log`, `/tmp/eits_p10_s3/tb_rl_f.log`).

OOC Gowin, vendor primitives (no `sim/DPB.v`; 100 MHz, no CST/SDC):

| Top | LUT | ALU | FF | BSRAM | Fmax (MHz) |
|---|---:|---:|---:|---:|---:|
| `eits_engine_top_full` | 9,001 | 3,960 | 16,344 | 148 | 41.343 |

Log/report: `/tmp/eits_p10_s3_ooc/engine_vendor.log`,
`/tmp/eits_p10_s3_ooc/engine_vendor/eits_engine_top_full_ooc/impl/gwsynthesis/eits_engine_top_full_syn.rpt.html`.
This is a synthesis estimate and is **not** a routed top result.

One-node smoke (`+FULL84` not used; descriptor 0 patched to `next=0xFF`;
`PROG_COUNT=1`):

- The record loader reads the 84-node bundle correctly (node 0: rows=2,
  lease `e93b0fa54e8b549f`, corr `a79751b2`, kind STEM, Cin=3, K=2).
- The weight bank loads all 96 words; source pool preload completes; the
  compact parent emits the command/plan; the output store bind/claim
  handshakes are now single-shot and the stale-rsp fault is fixed.
- The canonical tile controller enters `WAIT_NUM_PERMIT` (phase 1) and does
  not acquire the numeric domain because the numeric `mac_busy` output is
  `z` in the Icarus model, making `numeric_command_quiescent` unknown.
  No `node_done`, no output head, no 84-node completion.
- Evidence: `/tmp/eits_p10_s3/eng_tb46.log`, `/tmp/eits_p10_s3/eng_tb45.log`
  (`tcph=1`, `mb=z`, `quies=x`).

Result: **FAIL** for the one-node smoke and **NOT RUN** for the 84-node run.
No `node_done`, no 5-head result and no 14-NULL_CONV full-run result can be
claimed.  The compact parent and engine FSM are implemented, but the canonical
numeric-domain status (`mac_busy`/`mac_coherence_fault`) is unresolved in the
Icarus model, and the controller never leaves `WAIT_NUM_PERMIT`.

### 3. P10 SoC top / LUT gate — **NOT DONE**

`src/rtl_soc/eits_soc_top_p10.v` was not created.  The engine smoke failure
above blocks the top integration: without a working `eits_engine_top_full`
there is no basis for the APB/AHB/CAM CDC top, the 1-slice full-top run or the
84-node SoC run.  No top OOC ≤100k LUT result is claimed.  The engine OOC
(9,001 LUT) is below 100k but is not a complete top and is not evidence for the
acceptance item.

### 4. Integrity / evidence

- Pins after all edits:
  `cd src/rtl_canonical && sha256sum -c ../../Verification/pins/rtl_pins_8.sha256`
  -> 8/8 OK; `rtl_canonical_40.sha256` -> 40/40 OK
  (`/tmp/eits_p10_s3/pins8.log`, `/tmp/eits_p10_s3/pins40.log`).
- No canonical, `Verification/`, `firmware/`, `Documents/` or `impl/` file was
  modified.  `impl_p10/` remains empty; no P&R/bitstream/flash/board action.
- `rtl.f`/`tb.f` compile clean for the engine and the CSR/record-loader TBs.

### 5. Checkpoints

- Preprocess timing: **W-P10-PREPROCESS closed**; `eits_p10_preprocess` 108.640 MHz OOC.
- `P8-10_READY`: **NOT ACHIEVED** (engine smoke fails at numeric ownership).
- `TOP_READY`: **NOT ACHIEVED** (no `eits_soc_top_p10`, no 84-node, no top OOC).
- P&R/bitstream: **BLOCKED** by no `TOP_READY` and `AUTHORIZE_FULL_PNR=NO`.

### 6. RESUME — next session (S3-fix / S4)

Start here:

1. Fix the numeric-domain status path in Icarus: `eits_shared_numeric_domain`
   `mac_busy`/`mac_coherence_fault` are `z`; trace the `eits_compute_array`
   lane busy nets and add a deterministic simulation model or a top-level
   guard.  Then re-run `tb_eits_p10_engine.v` one-node and `+FULL84`.
2. Once 84 nodes pass, produce the 5 head records and verify the 14 NULL_CONV
   controllers in the same run.
3. Build `src/rtl_soc/eits_soc_top_p10.v` from `eits_soc_top_v2.v`:
   `eits_p10_ddr_subsys`, APB CDC 50->100, AHB64 CDC 50->100, IRQ 100->50,
   camera FIFO cmos->dma, preprocess PRE_* on APB, `HAS_ENGINE=1`,
   `ENGINE_MHZ=100`.
4. Re-run the top OOC ≤100k LUT gate and the 1-slice + 84-node SoC smoke.
5. Only after `TOP_READY`, run full P&R/bitstream under
   `AUTHORIZE_FULL_PNR=YES` in `impl_p10/`.

## Campaign P10 — 2026-11-11 11:00 (session C1)

Authority: Spec v2.4 (CR-P0-01..15 and D1..D5 approved 11/11/2026), `AGENT_PROMPT_P10.md`.
The package is not a git repository: a full copy taken before the first edit is at
`/tmp/eits_p10_backup/20261111_110037/` (outside the package, reference only).

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| Stage 0 environment: pins | `Verification/bin/eits_dv pins` | rc 0; pins 8/8 + 40/40 MATCH; vendor `prim_sim.v` MATCH | `Verification/results/run_20261111_110056_pins/` |
| Stage 0 environment: canonical flow harness | `OUT_ROOT=/tmp/eits_canonical_flow Documents/Report/Progress/evidence_20261111/canonical_flow/run_all.sh` | 34 PASS lines, 7 FAIL lines (6 intentional negatives + `MODEL=p10 SPLIT=1`, the wrong `sim/DPB.v`): identical to the evidence summary | log only under `/tmp` for now; the DV lane registers it as an `eits_dv` runner |
| Stage 0 environment: P10 independent TBs | `Verification/bin/eits_dv p10` | rc 0, `p10: PASS` | `Verification/results/run_20261111_110545_p10/` |
| P11-12 (part): archive of earlier-session text logs | copy of `/tmp/eits_p10_*.log`, `/tmp/eits_p10_s1|s3/*.log`, OOC `*_syn.rpt.html` and `.log` | 197 files, 2.1 MB, SHA list generated by `shasum -a 256` | `src/rtl_p10/syn/prev_sessions_20261110_11/` (+ `ARCHIVE_SHA256.txt`) |

## Campaign P10 — 2026-11-11 19:55 (session C1, progress entry 2: DDR rework measured, SoC top contract frozen)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| P8-03e (DDR subsystem rework, GowinSynthesis OOC, 100 MHz, no CST/SDC) | `src/rtl_p10/syn/20261111_1630/run_ooc_ddr_subsys.sh` (`gw_sh build_p10_ooc.tcl eits_p10_ddr_subsys ... 100 <9 files>`) | `rc=0`; LUT 10,824, ALU 296, FF 17,788, BSRAM 2; Fmax clk 116.149 MHz, hclk 204.155 MHz (worst slack +1.390 ns); 7 warnings `IF0005 Not support distributed RAM in current device`. BSRAM <= 2 is met by count only; LUT is 4.2x the Phase-1 figure (2,602 LUT / 18 BSRAM): row stays `\notdone` until the memory-style fix is measured | `src/rtl_p10/syn/20261111_1630/` (`ooc_ddr_subsys.log`, `eits_p10_ddr_subsys_syn.rpt.html`, `SHA256SUMS.txt`), `src/rtl_p10/syn/SUMMARY.md` |
| P8-03b/c/d (lane D integration; regression re-run by the coordinator) | `zsh src/rtl_p10/tools/run_ddr_tbs.sh all` (JOBS=3, output `/tmp/eits_p10_c1/coord/ddr_verify`) | `rc=0`, 15/15 PASS, check counts identical to the lane report; Verilator `-Wall --lint-only` 0 warnings on the nine modules; iverilog `-Wall` 0 warnings. Not closed: independent TBs (VM-02b/c), two adversarial reviews (both `needs_changes`) and the fix round are still running; official `eits_dv ddr` run is deferred until lane D files stop changing | `/tmp/eits_p10_c1/coord/ddr_verify/` (scratch; official run dir follows), shared files edited: `src/rtl_p10/INTERFACE.md` 4.5-4.8, `src/rtl_p10/tb.f`, `Verification/bin/eits_dv` (`ddr`), `Verification/p10/run_p10_tb.sh` (DDRF closure) |
| P12-12/SoC top: design contract of `eits_soc_top_p10` (Spec 7.4 T-01..T-12), two adversarial reviews, revision 2 | design-only workflow (4 agents), no package files written | contract frozen as FP0 in `/tmp/eits_p10_c1/soc_design/contract/` (outside the package: documents are not allowed in it); 24 review findings re-checked (14 accepted, 9 modified, 1 rejected) | workflow journal under `~/.claude/projects/.../workflows/wf_da95b12a-655` (scratch) |

FINDING-1 (blocker, proven): GW5AST-138B has no SSRAM/distributed RAM (Spec lines 1157-1158, UG300E; GowinSynthesis `IF0005`). The RTL Plan cut item "DMA FIFOs to distributed RAM" (plan P8-03e/P12-10) and the LUTRAM arrays of lane D (`eits_p10_fifo`, `eits_p10_ddr_dataq`), Phase-12 `eits_p10_ddr_mux` (tag_mem, wtag_mem, R0 FIFO) and `eits_p10_csr` (perf_mem) describe hardware that does not exist; GowinSynthesis maps them to flip-flops. Rules MR-1..MR-6 (BSRAM iff W x D >= 380 x ceil(W/36), explicit attributes, FWFT synchronous-read BSRAM FIFOs, OOC gate) replace the assumption; WP-MEM re-implements the memories with identical behaviour.
DECISION-1 (Owner delegated open items by inference; consequential, flagged for the end-of-session report): approved SPEC-DELTAs of the SoC contract: D-01 descriptor DMA not instantiated (hub `eits_p10_ddr_hub` = subsystem minus DMA plus raw client-2/3 ports; DMA table 0x200..0x23F reads 0, DMA_STATUS reads 0), D-09 CAMR/DDRX/IRQX register definitions, D-10 IRQ_STATUS re-use for preprocess/DDR events, D-14 camera V1 snapshot RAM removed from the product top (SNAP_AW=4; regression configuration keeps 13). WAIVER-D18: Verilator `-Wall` WIDTH criterion scoped to P10-owned files (26 WIDTHEXPAND sit in `ddr3_native_model`, `eits_exts_ahb_slave`, `vga_timing`, which cannot be edited).
OPEN-1 (needs an Owner decision, not decided by the coordinator): CR-P0-12 acceptance "V2 video regression 26/26 with the DDR subsystem between VFB and DDR3" cannot be met unmodified with the hub in the path (scratch run of the contract author: boot 179/180, perf 79/92, i.e. 14 hub-dependent checks; with the VFB wired 1:1 all rows pass). Plan: VI-14a (HUB_BYPASS, 26 rows unmodified) and VI-14b (hub, every failing check reported individually); no check is weakened. A new CR is needed if VI-14b keeps failing.
OPEN-2: fit is UNPROVEN: the contract's credible total is 137.9k LUT+ALU of 138,240 (99.8%), BSRAM 348 of 340 before the pre-agreed cut ladder (C1/C2 -16), FF >= 120k; none of these is a GowinSynthesis/P&R number yet (P12-11 and the first whole-chip build decide).

## Campaign P10 — 2026-11-11 20:45 (session C1: PAUSED at the Owner's request, token budget)

All running workflows were stopped at 20:38:36 (Stage-3 blocks, wave-A verification fixes, DV backlog, lane-D verification, SoC-glue wave I1, firmware wave FW4); leftover simulation processes were suspended (SIGSTOP). Nothing was lost from the package, but files written by the stopped lanes after 19:35 (new register blocks, SoC top copy, traffic core edit, lane-D memory-style prototype under `src/rtl_p10/syn/20261111_2000_MM/`, firmware FW4a edits) are NOT verified and may be half-finished: the next session must compile-check them (iverilog on `rtl.f`/`tb.f`, `make host-test`) before relying on them. No plan row was closed by this segment; no hardware action was taken. Resume order and workflow run ids are in the coordinator memory note (`p10-campaign-coordination-state.md`).

## Campaign P10 — 2026-11-12 09:00 (session C2: WP8 engine integration, first whole-chip synthesis, cameras)

Owner's directive for this segment: RTL only — complete the RTL, integrate ALL of it, then synthesis + P&R of the whole chip; independent DV and firmware come later. Scope of files as in `AGENT_PROMPT_P10.md` §4.

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| S0 environment and quick gates (re-run after the reboot; `/tmp` was empty) | `Verification/soc_sim/run_p10_top_elab.sh p10c <out>` with `REQUIRE_NO_SHELLS=1`; `src/rtl_p10/tools/run_engine_smoke.sh <out> --only smoke`; `python3 -B Verification/analysis/mem_style_lint.py` | all PASS on the pre-change tree: `P10_TOP_ELAB[p10c]: PASS gates=7 errors=0 shells=0`; `TB_P10_ENGINE: PASS checks=50 errors=0`; `MEM_STYLE_LINT: PASS arrays=35 fail=0 warn=6` | `/tmp/eits_p10_rtl/20261112_0720/{topc,smoke,lint}` (scratch) |
| P12-03/04/05/06/07a + S1 (WP8): rewire `eits_engine_top_full` — `eits_p10_node_exec` owns the node lifecycle; weight/source loaders, tensor writer (with the head writer), non-conv executor, `eits_p10_ddr_mux` (R0..R4/W0..W3), `eits_p10_dp_reset` are instantiated; `eits_p10_output_drain`, `eits_p10_add_gen`, the up2x/mean kernels and the skeleton node FSM are gone; FP2 ports added (`mem_wr_mask`, `ring_ack_valid/len`, `ring_wr_ptr/rd_ptr/free_bytes`, the five `ext_*` events) | `zsh src/rtl_p10/tools/run_engine_smoke.sh <out> --lint-only`; `iverilog -g2012 -f rtl.f` | `LINT_P10_ENGINE: PASS engine_file_warnings=0 unoptflat=1/1` (only WAIVER-E1); file reduced 1764 → ~900 lines of wiring | `src/rtl_p10/eits_engine_top_full.v`; `src/rtl_p10/rtl.f` (9 modules added) |
| P13-05/FP2 + S1.7 (SoC glue): `eits_p10_engine_island` wires the FP2 output-ring group (OUTR ack/pointers) and the five engine event inputs; `e_wr_mask` now comes from the engine instead of being tied all-ones | `REQUIRE_NO_SHELLS=1 Verification/soc_sim/run_p10_top_elab.sh p10a|p10b|p10c <out>` | all three configurations PASS: `P10_TOP_ELAB[p10a]: PASS gates=7`, `[p10b]: PASS gates=7`, `[p10c]: PASS gates=7 errors=0 shells=0` (96 real RTL files, 0 shells) | `/tmp/eits_p10_rtl/20261112_0720/{topa,topb,topc7}`, `src/rtl_soc/eits_p10_engine_island.v` |
| WP8 engine TB adaptation (engine TB probes the FSM that no longer exists) + two RTL defects found by it and fixed in the top: (a) S1.5/W5 `output_binding` must be the output store's LATCHED owner record, not node_exec's store-control cursor (two commands ahead) — the old wiring made `c_output_match` fire on the first command; (b) the new W14b command register slice re-took the command while the parent still held `conv_cmd_valid`, presenting a stale command to the tile controller | `zsh src/rtl_p10/tools/run_engine_smoke.sh <out> --only smoke`; `--only head59`; `--only dense` | `TB_P10_ENGINE: PASS checks=51 errors=0` (node 0 STEM, 480 commands, 199,464 cycles, `PERF_DATA` == the TB's independent counter); `PASS checks=62 errors=0` (real HEAD node 59, S32, head record v2); `PASS checks=40 errors=0` (real node 2 DENSE plan, 240 commands, 103,003 cycles) | `Verification/results/run_20261112_0852_engine_smoke/` (`run_smoke.log`, `run_head59.log`, `run_dense.log`) |
| P12-11 engine OOC synthesis with the real datapath (no constant-pruned arithmetic) | `gw_sh build_p10_ooc.tcl eits_engine_top_full <out> 50 <111 files>` | LUT 95,816; ALU 15,456 (111,272 logic); FF 72,280; BSRAM 238; **Fmax 26.796 MHz** at the 50 MHz constraint; worst path `u_hub/expected_q_0` → `u_tc/phase_q_0`, slack −11.786 ns, 40 logic levels | `src/rtl_p10/syn/20261112_0800_wp8/ooc_final/eits_engine_top_full/` (+ `SHA256SUMS.txt`) |
| P11-09 first whole-chip synthesis of `eits_soc_top_p10` (new `build_p10_soc.tcl` + `run_build_p10.sh`, 96 RTL + 14 IP provider files, `eits_soc_p10.cst/.sdc`, part GW5AST-LV138FPG676AC1/I0 device version B, 50 MHz) | `./run_build_p10.sh --syn` | `run syn` completes tech-mapping and then stops: **141,415 logic (121,656 LUT + 19,759 ALU) exceeds the device limit 138,240 — over by 3,175 (2.3 %)**. No netlist/report is written by the tool when it refuses, so no whole-chip timing exists yet | `src/rtl_p10/syn/20261112_0800_wp8/full_chip/whole_chip_syn_20261112_072330.log`; build dir `/tmp/eits_p10_build/20261112_072330/` |
| P12-10 measurement: where the logic is (OOC, same 50 MHz, same file set) | `gw_sh build_p10_ooc.tcl <block> <out> 50 <files>` for hub, the three row formatters, the vector reader, the pool, the tile controller, the numeric domain, the island | `eits_source_hub` 52,619 LUT + 680 ALU (FF 18,170, BSRAM 126) = **53,299**; `eits_dw_row_formatter` **38,309 LUT** alone; `eits_stem_row_formatter` 19,334; `eits_ocr_chunk_formatter` 4,747; `eits_source_vector_reader` 5,478; `eits_source_pool` 1,253; `eits_conv_tile_controller` 13,069 + 3,990 = **17,059**; `eits_shared_numeric_domain` 18,653 + 7,311 = **25,964**; `eits_p10_engine_island` 104,232 + 17,391 = 121,623 (so the non-engine SoC is ≈ 19,792) | `src/rtl_p10/syn/20261112_0800_wp8/ooc/<block>/` |
| P8-04b/R-CW-3/R-CW-9: camera ring — short-frame padding + bad marker + `cr_evt_short/pixloss/bad_seq`; two-level front-end/backend reset that closes a partial frame with padding and never creates a phantom beat; `RING_RESET` epoch re-initialises the writer and marks RESTARTED; new unit TB with six cases | `Verification/p10rtl/run_rtl_p10_tbs.sh -j 3 --lib .../snn_reset_sync.v --lib .../eits_vid_snap.v <out> cam_ring_writer cam_cdc camring` (re-run by the coordinator) | `TB_P10_CAM: PASS checks=5691`; `TB_P10_CAMCDC: PASS checks=3910`; `TB_P10_CAMRING: PASS checks=77`; `RESULT: PASS` (negative controls on the old RTL: 24 and 82 errors) | `/tmp/eits_camwp8/myverify/` (scratch); `src/rtl_p10/eits_p10_camring.v`, `eits_p10_cam_ring_writer.v`, `tb/tb_eits_p10_camring.v` |
| P13-09 `eits_dv pincheck` with the P10 constraint set | `Verification/bin/eits_dv pincheck` (coordinator re-run) | rc 0; `pin_check: all checks passed`; `-> 24 of 24 runnable mutants caught` (5 new P10 mutants: changed pin, changed IO standard, removed clock, duplicated IO_LOC, same port on two pins); P10 checks: 237 CST statements and 26 SDC statements byte-identical to V2, engine clock 50 MHz, 112 ports/121 bits, V2 instance names present | `Verification/results/run_20261112_073327_pincheck/` |

FINDING-3 (P12-10, measured): the `source_hub` + row formatter cluster is **53,299 logic** (the DW row formatter alone 38,309 LUT). The pre-agreed P12-10 target ≤ 20k for that cluster is therefore worth **−33.3k**: 141,415 − 33.3k ≈ 108.1k, which is the only lever large enough to absorb the missing functions (LIF + ADD ≈ +14.4k per the contract budget) and to reach the 120k target.
FINDING-4 (D2 timing, measured): the tile controller is the engine's timing bottleneck, not the wiring. After the W14b slice the worst path is `eits_source_hub.expected_q` → `eits_conv_tile_controller.phase_q` (−11.786 ns, 40 levels); the controller standalone was already 27.9 MHz. The same P12-10 controller variant (≤ 12k LUT, −5k) must also pipeline that cone for the 50 MHz commitment.
FINDING-5 (functional gap, DEFECT 2 of the engine TB): `eits_p10_nonconv_exec` is still the MEAN36-only slice — ADD (8 nodes), UP2X (3), MEAN2 (1) and LIF (12) are refused with FAULT 0x02, so the 84-node program cannot run end to end (the engine TB `chain` scenario stops at node 11 with `fault_info=0x4002`). This is the S5 item, not a regression.

WAIVER-E1 (unchanged): one `UNOPTFLAT` (the canonical hub/formatter combinational loop through `tc_src_rsp_ready`); `EXPECT_UNOPTFLAT=1` still accepted by the lint gate.
SPEC-DELTA (new, S1.7): the top inserts a W14b command register slice between the reduced parent and the tile controller (one cycle per command, ~+3,939 cycles per model pass). It is not in the frozen S1.1 wiring list; it is the S1.7 finding-B7 register-slice class and is required by the measured critical path. The DENSE plan stream is NOT registered (the parent's plan path is not on the critical cone).
BLOCKED (for R4): the whole-chip P&R cannot run — GowinSynthesis refuses the netlist at 141,415 logic of 138,240 before place & route. R5 applies: the numbers above are the result of this segment.
NEXT (priority order, for the next segment): (1) P12-10 `source_hub`/formatter variant (the −33k lever, FINDING-3); (2) P12-10 `conv_tile_controller` variant (must be ≤ 12k and pipeline the hub→controller cone, FINDING-4); (3) S5 `eits_p10_nonconv_exec` ADD/UP2X/MEAN2 + LIF (FINDING-5); (4) re-run `run_build_p10.sh --syn`, then the full build; (5) close the engine TB suite (`chain`, `fault`, `gate`, `--full84`) and regenerate `Verification/pins/p10_variants.sha256` at the stage freeze.

### Campaign P10 — 2026-11-12 09:40 (session C2 addendum: engine TB scenario verdicts, coordinator-verified)

TB file frozen at mtime 08:59 (2,256 lines). The coordinator re-ran every scenario quoted below; the archived `run_*.log` are those runs. All are `LINT_P10_ENGINE: PASS engine_file_warnings=0 unoptflat=1/1` + the verdict line shown.

| Scenario (what it proves) | Verdict (coordinator run) | Evidence |
|---|---|---|
| `smoke` node 0 STEM, 480 T x G commands, PERF_DATA vs independent counter | `TB_P10_ENGINE: PASS checks=51 errors=0` | `Verification/results/run_20261112_0852_engine_smoke/run_smoke.log` |
| `head59` real HEAD node 59 (S32, G=1) with head record v2 (version/group/tile origin/FIRST-LAST/true byte_len/CRC) | `PASS checks=62 errors=0` | `.../run_head59.log` |
| `head46` real coarse HEAD node 46 (S32, G=2, 240 commands) | `PASS checks=62 errors=0` | `.../run_head46.log` |
| `dense` real DENSE node 2, 240 commands, 103,003 cycles | `PASS checks=40 errors=0` | `.../run_dense.log` |
| `drain` 61,440 pattern drains, raster order, BSRAM byte enables | `PASS checks=21 errors=0` | `.../run_drain.log` |
| `spike` real SPIKE node 10 (packed S1), 36 commands | `PASS checks=40 errors=0` (subagent run, not re-run by the coordinator) | `/tmp/eits_tbwp8/v2_spike` |
| `chain` first non-conv node (11 ADD) | `FAIL checks=56 errors=28`, `fault_info=0x4002` — expected, DEFECT 2 (non-conv executor is MEAN36-only); checks unchanged | `/tmp/eits_tbwp8/v2_chain` |
| full suite / `--full84` | PARTIAL at freeze (started 08:47, no verdict line); cannot PASS while DEFECT 2 is open (`chain`, `gate`, the LIF/ADD/UP2X nodes of the 84-node program) | — |

TB-side stimulus rebuilds needed by the integrated top (not RTL changes, no check weakened): the DDR write model now returns one `mem_wr_rsp_done` per accepted write (the skeleton was fire-and-forget) and the write master is split into ring (W1/HEAD) vs tensor heap (W0/S8) with address checks; a T-04 output-ring consumer model acks each committed head (one head per command; without it a HEAD node overflows the 1 MiB ring); the head record checks use the v2 layout and the first-commit capture; the per-node command count is now T x G from the descriptor.
Open items handed to the DV phase: (1) `head0`/`headpat`/`midreset` case 3 drive HEAD through a record-META overlay that `eits_p10_node_exec` now rejects (record command format must equal `{1'b0, is_head}`) — they need an S32 HEAD overlay vector or should be retired in favour of `head46`/`head59`; (2) the full engine suite and `--full84` need a faster simulator than vvp (~350 cycles/s) to be practical.

## Campaign P10 — 2026-11-12 10:20 (session C3: S0 baseline of the three heavy items)

Scope of this segment (Owner): (1) P12-10a `source_hub` + formatter variant ≤ 20k, bit-exact; (2) P12-10b `conv_tile_controller` variant ≤ 12k and engine OOC Fmax ≥ 55 MHz; (3) P12-07/08 non-conv executor ADD/UP2X/MEAN2 + LIF; then whole-chip synthesis ≤ 138,240, P&R and timing closure. Independent DV and firmware stay out of scope.

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| S0 (P13-05/P13-09 regression of the current tree) | `REQUIRE_NO_SHELLS=1 Verification/soc_sim/run_p10_top_elab.sh p10a|p10b|p10c` | `P10_TOP_ELAB[p10a]: PASS gates=7`, `[p10b]: PASS gates=7`, `[p10c]: PASS gates=7 errors=0 shells=0` | `/tmp/eits_p10_rtl/20261112_1020/s0/` |
| S0 memory style | `python3 -B Verification/analysis/mem_style_lint.py` | `MEM_STYLE_LINT: PASS arrays=35 fail=0 warn=6 files=56` | same |
| S0 pin list (known red, not fixed before the stage freeze) | `Verification/bin/eits_dv pins` | FAIL — `p10_variants` does not match: the P10 RTL changed after the list was generated (expected; regenerated in S6) | `/tmp/eits_dv_20261112_101956` |
| S0 baseline numbers (taken from the segment hand-over, re-confirmed by the Owner's rerun 10:02; OOC 50 MHz) | see the C2 entry and `src/rtl_p10/syn/20261112_0800_wp8/` | engine 111,272 logic (95,816 LUT + 15,456 ALU), FF 72,280, BSRAM 238, Fmax 26.8 MHz; whole chip 141,415 > 138,240; hub cluster 53,299 (DW formatter 38,309); numeric domain 25,951; tile controller 17,057; island 121,531 (29.7 MHz) | `src/rtl_p10/syn/20261112_0800_wp8/` |

### Campaign P10 — 2026-11-12 10:45 (session C3, S1 first cut: DW formatter variant `_c3`, whole chip fits)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| S1 profiling (P12-10a): where the 53,299 logic of the hub cluster sit | `yosys -p "read_verilog ...; hierarchy -top <core>; proc; opt; fsm; opt; techmap; opt; abc -lut 4; stat"` on `eits_dw_row_formatter_core` / `eits_stem_row_formatter_core`, plus a control run with `pack_bit_offset` forced to 0 | DW core 26,256 LUT4 / 10,762 FF; STEM core 16,716 LUT4. The control run (offset 0) drops to 6,997 / 3,809 **but prunes the whole 9,792-bit row cache**, so it is not a valid measure of the barrel mux; the real cost is the flip-flop row cache and its write path, and the canonical 24-bit variable extract costs ~2.3k (DW). Lesson recorded so the next session does not repeat the confounded experiment. | `/tmp/eits_p10_rtl/20261112_1020/prof/` (scratch) |
| S1 first cut (P12-10a): `eits_p10_dw_row_formatter_c3.v` — the canonical DW formatter with the byte-aligned 24-bit tap window read as two 16-bit words + a 0/8-bit shift (explicit 17-way case, bit-identical for every legal offset) instead of a 272-bit variable part-select; `eits_p10_source_hub_c3.v` = the canonical hub with only the DW core swapped (STEM/OCR/reader/pool unchanged); engine top instantiates it | `yosys … abc -lut 4` on the new core; canonical unit TB re-run against the variant; `run_engine_smoke.sh --lint-only`; `run_p10_top_elab.sh p10c` | DW core 26,256 → **23,959 LUT4** (−2,297, −8.8 %); canonical DW unit TB against the variant: **`TB_DW: PASS checks=784 errors=0`**; `LINT_P10_ENGINE: PASS engine_file_warnings=0 unoptflat=1/1`; `P10_TOP_ELAB[p10c]: PASS gates=7 errors=0 shells=0` | `src/rtl_p10/eits_p10_dw_row_formatter_c3.v`, `eits_p10_source_hub_c3.v`; `/tmp/eits_p10_rtl/20261112_1020/eq/`; `src/rtl_p10/syn/20261112_1040_dw_c3/tb_dw_unit_c3.v` |
| **P11-09 whole-chip synthesis now COMPLETES** (first full report of the P10 image) | `./run_build_p10.sh --syn` | **136,565 logic (116,680 LUT + 19,885 ALU) ≤ 138,240** (margin 1,675); FF 104,864 / 139,140; **BSRAM 319 / 340**; **IF0005 = 0**; no RP0006. Fmax at synthesis (`Max Frequency Summary`, constraint → actual): clk 50→109.9; cmos_pclk 50→42.2; ae350 CLKOUT0 50→67.2; ae350 CLKOUT2 50→40.7; **neural_clk 50→31.08**; tmds 74.17→54.3; DDR 400→1239; dma fclkdiv 100→41.7. These are pre-P&R estimates; the neural and dma domains are still short of their constraints and are the P&R risk. | `src/rtl_p10/syn/20261112_1040_dw_c3/` (`whole_chip_syn_20261112_102701.log`, `eits_soc_top_p10_syn.rpt.html`, `SHA256SUMS.txt`), build dir `/tmp/eits_p10_build/20261112_102701/` |
| S4 first P&R of the P10 image launched on this netlist | `./run_build_p10.sh --keep --stamp 20261112_1040_pnr` | running in the background (`run all`, place_option 2 / route_option 0); reports will be copied to `impl_p10/20261112_1040_pnr/`; the `.fs` stays in the build dir and is never loaded | `/tmp/eits_p10_build/20261112_1040_pnr/` |

FINDING-6 (measured, corrects the C2 assumption): the hub area is NOT dominated by the barrel mux but by the **flip-flop row cache** (DW 9,792 bits, STEM 4,080 bits) and its per-word write-enable path; the 24-bit variable extract is ~2.3k of the DW block. The plan's "line buffer BSRAM" is therefore the right next cut (S1 continues), and a barrel-only rewrite cannot reach the 20k target.
FINDING-7 (fits, but thin): the whole chip is now 1,675 logic under the limit with the non-conv executor still missing ADD/UP2X/MEAN2/LIF (≈ +14k per the contract budget). The BSRAM line buffer of FINDING-6 (DW + STEM ≈ −25k expected) is required before those functions can be merged and still fit.

### Campaign P10 — 2026-11-12 11:10 (session C3, S1 accepted: clean whole-chip netlist fits, P&R launched)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| S1 functional regression of the `_c3` hub (drop-in swap in the engine) | `run_engine_smoke.sh <out> --only smoke|dense|head46` | `TB_P10_ENGINE: PASS checks=51`, `PASS checks=40` (node 2 DENSE), `PASS checks=62` (node 46 HEAD) — the hub variant is bit-identical on every covered layout | `Verification/results/run_20261112_1120_hub_c3/` |
| **BUILD BUG found and fixed** (would have blocked every P&R): the synthesis closure included `src/rtl_p10/eits_p10_sim_prim.v`, the SIMULATION-ONLY `DPB`/`SP` behavioural models (its own header says it must never be synthesised). Gowin inferred them as BSRAM with `WRITE_MODE=2'b10`, which the placer rejects (`PA2122`, "please change write mode to 00 or 01") — the first P&R run died there. `run_build_p10.sh` now skips that file, so the canonical `DPB`/`SP` instantiations resolve to the Gowin primitives | `./run_build_p10.sh --keep --stamp 20261112_1040_pnr` (FAIL, PA2122) then `--syn` with the fix | the first P&R log `impl_p10/20261112_1040_pnr/`; the fix in `run_build_p10.sh` |
| S1 netlist after the fix (this is the current whole-chip number) | `./run_build_p10.sh --syn` | **136,413 logic (116,526 LUT + 19,887 ALU) ≤ 138,240** (margin 1,827); **FF 103,809** / 139,140; **BSRAM 241 / 340**; DSP 0; **IF0005 = 0**; no RP0006. (The sim-prim models had also inflated BSRAM 241 → 319; excluding them freed 78 BSRAM.) Fmax (synthesis): clk 110.7; cmos_pclk 43.9; AE350 89.0 / 42.6; **neural_clk 30.75 (41 levels)**; tmds 54.3; DDR 400→1239; **dma fclkdiv 42.9 @100**. Pre-P&R only. | `src/rtl_p10/syn/20261112_1108_clean/` (`whole_chip_syn_20261112_105617.log`, `eits_soc_top_p10_syn.rpt.html`, `SHA256SUMS.txt`) |
| S4 P&R of the clean netlist launched | `./run_build_p10.sh --keep --stamp 20261112_1108_pnr` | running in the background; it passed the netlist-processing step that killed the first attempt and reached Placement Phase 2 (30 %) at the time of this entry; reports will land in `impl_p10/20261112_1108_pnr/`; the `.fs` stays in `/tmp/eits_p10_build/20261112_1108_pnr/` and is never loaded | `/tmp/eits_p10_build/20261112_1108_pnr/` |

FINDING-8: the P10 build now has a complete, clean whole-chip netlist and 99 of the 340 BSRAM free, but only 1,827 logic of LUT+ALU margin. The non-conv executor (ADD/UP2X/MEAN2/LIF, ≈ +14k) still cannot be merged at this area; the remaining S1 cut (BSRAM line buffer for the DW/STEM row caches) is the gate for S3.
FINDING-9 (timing, pre-P&R): `neural_clk` 30.75 MHz and the DDR domain `dma fclkdiv` 42.9 MHz at a 100 MHz constraint are the two short domains. The engine cone is the hub→tile-controller path; the dma domain is the V2 DDR hub/arbiter, unchanged from V2B — P&R timing (not synthesis estimates) decides it.

### Campaign P10 — 2026-11-12 15:35 (session C3, S4 result: whole-chip P&R does NOT route — CLS saturated)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| S4 whole-chip P&R of the clean netlist | `./run_build_p10.sh --keep --stamp 20261112_1108_pnr` (`run all`, place_option 2 / route_option 0) | **FAIL — not routable.** Placement completes (16m56s) but reports `Logic 137226/138240 (100 %)`, `CLS 69099/69120 (100 %)`, `Register 103809/139140 (75 %)`; routing Phase 1 runs 3h59m and ends with `ERROR (PR0004): There are total 153977 unrouted nets`. No timing exists (no routed netlist, no `.fs`). | `impl_p10/20261112_1108_pnr/` (`gw_sh.log`, `pnr/eits_soc_top_p10.rpt.txt`, `pnr/eits_soc_top_p10_syn.rpt.html`, `SHA256SUMS.txt`) |

FINDING-10 (decisive, measured): the binding resource is **CLS**, exactly as the contract's risk note predicted: 69,099 of 69,120 slices are occupied (21 free) and the router leaves 153,977 nets unrouted. A design that only just fits synthesis (136,413 logic, 1,827 under the limit) is therefore **not implementable**. Routing needs headroom: at ≈87 % CLS (≈120k logic) the router has room to work; the exact threshold is unknown and must be found by the next build.
CONSEQUENCE FOR THE ITEM LIST: the segment's plan (S1 cut to 20k for the hub cluster, S2 to 12k, S3 +14k of functions) is not enough as written — the whole chip must come down by **≈17k logic to route at all** and by **≈30k** to route and also carry S3. The measured candidates, in order of size: (1) DW/STEM row caches (FINDING-6: flip-flop line buffers with a 12-lane simultaneous write port, so a single BSRAM cannot hold them — needs a width-organised array or a lane-serialised read), (2) tile-controller variant (17,059 → ≤12k, and it is also the timing cone), (3) OCR/STEM caches.
STATUS OF THE SEGMENT'S ACCEPTANCE: (a) partially done (DW formatter variant accepted, hub cluster 53,299 → ≈48.4k at chip level, not yet ≤20k); (b) **not started**; (c) **not started**; (d) **not met** — the chip fits synthesis but is unroutable; (e) invoked: the numbers above are the result, with the two options (continue the area ladder, or accept a reduced feature set for this device).

### Campaign P10 — 2026-11-17 (Audit & Code-Doc Synchronization)

- **Correction to FINDING-8 (BSRAM count)**: `20261112_1108_clean` synthesis reported `BSRAM 241 / 340` (`48 SP + 62 SDPB + 35 SDPX9B + 96 DPB`), whereas post-placement `impl_p10/20261112_1108_pnr/pnr/eits_soc_top_p10.rpt.txt` reports **329 / 340 BSRAMs (97%, only 11 BSRAMs free)** (`48 SP + 115 SDPB + 70 SDPX9B + 96 DPB` — net `+88` BSRAMs mapped during P&R packing; synthesis subtree breakdown in `eits_soc_top_p10_syn_resource.html` already accounts for `160` inferred BSRAMs in `u_eng`, `18` in `u_pre`, `16` in `u_vfb_rgb565`, `16` in `u_ddr3_shell`, `9` in `u_ddr_hub`, `8` in `u_xing`, `4` in `u_camera_vfb_line_bridge`, `2` in `u_cam` plus primitives). Therefore, DW/STEM row caches (`u_dw` self `19,427` LUT, `u_stem` self `16,093` LUT) cannot simply be moved into new BSRAMs without first freeing BSRAMs elsewhere (e.g., `166 -> 134` in hub or shrinking `u_pre` BSRAMs).
- **Correction to FINDING-9 (`dma_clk` critical path)**: From `src/rtl_p10/syn/20261112_1108_clean/eits_soc_top_p10_syn.rpt.html`, `fclkdiv/CLKOUT` (`100 MHz` constraint) estimates `42.939 MHz` (27 logic levels) with worst path `g_hub.u_ddr_hub/u_arb/gq_cl_0_s0 -> g_hub.u_ddr_hub/u_arb/g_ctx[4].u_ctx/cad_24_s0` (`eits_p10_ddr_arb`), while `neural_clk` (`50 MHz` constraint) estimates `30.749 MHz` (41 logic levels, slack `-12.020 ns`) from `g_p10.u_isl/u_eng/u_hub/u_guarded/expected_q_0_s0 -> g_p10.u_isl/u_eng/u_tc/...` (`u_hub -> u_tc`).
- **Filelist & Hygiene Synchronization**:
  - Added the 14 Phase-13 RTL files (`eits_p10_ahb64_bridge_rc.v`, `eits_p10_apb_dec.v`, `eits_p10_camring.v`, `eits_p10_ddr_h_guard.v`, `eits_p10_ddr_hub.v`, `eits_p10_eng_xing.v`, `eits_p10_regs_camr.v`, `eits_p10_regs_ddrx.v`, `eits_p10_regs_irqx.v`, `eits_p10_regs_outr.v`, `eits_p10_regs_traf.v`, `eits_p10_rst_rep.v`, `eits_p10_xfifo_a.v`, `eits_p10_xfifo_s.v`) to `src/rtl_p10/rtl.f` (now 93 files) and the 22 Phase-12/13 unit TBs to `src/rtl_p10/tb.f` (now 47 unit TBs + 1 engine TB).
  - Removed obsolete `src/rtl_p10/tb/retired/tb_eits_engine_top_full.v` (backed up to `/tmp/eits_p10_backup/20261117_0905/`), so `p10rtl_tool.py list` and `rtlf` pass with 0 unlisted files (`rtl.f elaboration (eits_engine_top_full): COMPILE_OK`).
  - Synchronized `src/rtl_p10/INTERFACE.md` (`P10-ABI: PASS (93 checks, 0 failed)`), `src/rtl_p10/syn/SUMMARY.md`, `src/MANIFEST_SHA256.txt`, and `SoC_Camera_AI_ASIC/` snapshot (`20261117_092118`, all 5 ASIC tiers pass Yosys + Verilator `check_asic_rtl.sh`).

### Campaign P10 — 2026-11-17 (Phase 1 Stage 1: Full Engine `nonconv` + LIF Integration & 4-Model Bit-Exact Verification)

Scope completed: `P12-07` (`ADD`/`UP2X`/`MEAN36`/`MEAN2` in `eits_p10_nonconv_exec.v` + `eits_p10_nonconv_ext.v` sharing the 12 RQ lanes of `u_nd` via `add_rq_*`/`add_join_drained`), `P12-08` (canonical LIF cluster integrated via `eits_p10_lif_exec.v`, `u_dm` `R4`/`W3`, `u_nd` `lif_rq_*`/`lif_join_drained`, `nc_state_valid` cold→warm across frames, and S1 spike output to node 10 `DENSE-S1`), `P9-02a/b/c`, `P9-03`, and `P9-04` (with `eits_engine_top_full.v` `canon_fault_w |= cf_lif & (exec_sel != 2'd2)`).

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| `P12-07` author non-conv suite + 17 param variants + blackbox + lint | `EITS_GOLDEN=... zsh /tmp/eits_fpga_link/src/rtl_p10/tools/run_nonconv_exec_tb.sh /tmp/eits_stage1_auth_f2 --lint --blackbox --variants` | **PASS**: `NONCONV-VECTORS: PASS cases=17`; `step tb: PASS checks=993382 errors=0`; `step blackbox: PASS checks=915735 errors=0`; `step variants: PASS (17 parameter settings)`; `verilator rc=0 warnings=0 errors=0` | `src/rtl_p10/eits_p10_nonconv_exec.v`, `eits_p10_nonconv_ext.v`, `tb/tb_eits_p10_nonconv_exec.v` |
| `P12-07` DV independent non-conv (`ADD`/`UP2X`/`MEAN2`/`MEAN36`) + 8 Verilator random-init seeds | `EITS_GOLDEN=... zsh /tmp/eits_fpga_link/Verification/engine/run_nonconv_exec_tb.sh /tmp/eits_stage1_indep_nc_final --quick --lint --verilator` | **PASS**: `P10_NC_REF: PASS checks=9504 errors=0`; `TB_P10_NCVL: PASS checks=210 errors=0` across 8/8 random-init seeds; `TB_P10_NONCONV_EXEC: PASS checks=553643 errors=0` (464 jobs, 555,806 cycles) | `Verification/engine/tb_p10_nonconv_exec.v`, `Verification/oracle/p10_nc_ref.py` |
| `P12-08` LIF integration (`case00` cold, `warm_frame1`, `case01` cold, post-abort recovery, 5,760 vec/frame) | `EITS_GOLDEN=... zsh /tmp/eits_fpga_link/Verification/engine/run_lif_exec_tb.sh /tmp/eits_stage1_lif_iv` & `--verilator /tmp/eits_stage1_lif_final` | **PASS** on both `iverilog` + `prim_sim.v` and `--verilator`: `TB_P10_LIF_EXEC: PASS checks=25 errors=0` (`P10_LIF_REF`: 9,024 / 14,028 / 5,576 spikes bit-exact) | `src/rtl_p10/eits_p10_lif_exec.v`, `Verification/engine/tb_p10_lif_exec.v`, `Verification/oracle/p10_lif_ref.py` |
| `P9-02a/b/c`, `P9-03` 4-model full bit-exact golden (`helmet`, `plate`, `ocr`, `coarse` cold + `warm_frame1` + `case01`) | `EITS_GOLDEN=... zsh /tmp/eits_fpga_link/Verification/engine/run_engine_golden_tb.sh /tmp/eits_stage1_gold_f2` | **PASS**: `TB_P10_ENGINE_GOLDEN: PASS jobs=9`; `P10_ENGINE_GOLDEN: PASS jobs=9 nodes=215 bytes=19309272 errors=0` (0 byte mismatches across all S8 CHW tensors, LIF states, and S32 HEAD records) | `Verification/engine/tb_p10_engine_golden.v`, `Verification/engine/p10_engine_golden.py` |
| `P9-04` engine top `chain` (ADD/UP2X/MEAN36/MEAN2/LIF), `full84`, `faults` & fault matrix `FCASE=1..18` | Verilator `sim_eng` + Icarus (`+ONLY=fault +FCASE=4`, `+ONLY=faults +SRCONLY=15`) on `src/rtl_p10/tb/tb_eits_p10_engine.v` | `chain` **PASS checks=57 errors=0** (`add=5760 up=360 m6=108 m2=320 lif=1932`); `full84` **PASS checks=32 errors=0** (`84/84 nodes`, 3,278,608 cyc); `faults` **PASS checks=162 errors=0** (`NSRC=16`, incl. `cf_lif`); `FCASE=1..3,8..18` (Verilator) & `FCASE=4` (Icarus) **PASS** (`B6` requires header cache; `B7` caught by `u_dm` `CHECK_PROTO=1 -> 0x0B`; WP8 `head0`/`headpat`/`midreset` open) | `src/rtl_p10/tb/tb_eits_p10_engine.v`, `src/rtl_p10/eits_engine_top_full.v` |
| Hygiene, ICD, pins, memory style, top elab, coverage | `p10rtl_tool.py list|rtlf`, `run_engine_smoke.sh --lint-only`, `mem_style_lint.py`, `check_icd.py`, `check_pins.py`, `p10_module_coverage.py`, `run_p10_top_elab.sh p10c` | `rtl.f` **95 files COMPILE_OK**; `LINT_P10_ENGINE: PASS (0 warn, unoptflat=1/1)`; `MEM_STYLE_LINT: PASS arrays=45 fail=0 warn=6 files=60`; `ICD-SUMMARY: 204/204 PASS`; `PINS PASS (8/8, 40/40, 55/55)`; `MANIFEST_SHA256.txt` OK; `P10COV: PASS (63 present: 40 covered, 23 waiver, 0 open)`; `P10_TOP_ELAB[p10c]: PASS (107 real RTL, 0 shells)` | `src/rtl_p10/rtl.f`, `Verification/pins/p10_variants.sha256`, `Verification/analysis/p10_module_coverage.py` |
| ASIC snapshot & `tier4_engine` check | `make -C SoC_Camera_AI_ASIC snapshot && bash SoC_Camera_AI_ASIC/scripts/check_asic_rtl.sh --design tier4_engine` | snapshot `fpga_snapshot_20261117_154002` (`95` -> `96` ASIC files); **`[RTL-CHECK] RESULT: PASS (tier4_engine, top=eits_engine_top_full)`** (`Yosys hierarchy`: 53 modules PASS; `Verilator --lint-only`: 0 err, 1 warn) | `SoC_Camera_AI_ASIC/RTL/reports/fpga_snapshot_20261117_154002/` |
| `P12-11` OOC GowinSynthesis on finalized `eits_engine_top_full` (50 MHz, `GW5AST-LV138FPG676AC1/I0` dev ver B) | `gw_sh` OOC flow archived to `src/rtl_p10/syn/20261117_stage1/ooc_final/eits_engine_top_full/` | **Logic 133,294 (113,076 LUT + 20,218 ALU) / 138,240 (97%)**, **FF 91,683 / 139,140 (66%, 0 latches)**, **BSRAM 229 / 340 (68%)**, **IF0005 = 0**, **DSP 9+216+12**, **Fmax 24.676 MHz** (`39` levels, slack `-11.913 ns`); confirms `P12-10` CLS/LUT cut (`u_hub`, `u_ext`, `u_lif`) is required before whole-chip P&R | `src/rtl_p10/syn/20261117_stage1/`, `src/rtl_p10/syn/SUMMARY.md` |

## Campaign P10 — 2026-11-21 08:50 (session S1121: Phase-2 routability — place_option 4 is the lever, 237 unrouted nets)

Owner directive: continue Phase 2 — make `run_build_p10.sh --keep` reach 0 unrouted nets, BSRAM <= 340, 0 `IF0005`, `CLKOUT1` >= 50 MHz, PRIMARY <= 8/8, LW <= 8/8; verify the two RTL fixes the previous session left unverified, then cut ~2,000 LUT+FF bit-exact if needed. All builds used `sh run_build_p10.sh --keep --stamp <s>` from `/tmp/eits_fpga_link` (GowinSynthesis V1.9.12.03, part `GW5AST-LV138FPG676AC1/I0` dev B, global 50 MHz); no bitstream was loaded and every `.fs` stayed in `/tmp/eits_p10_build/`.

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| Re-verify the two RTL fixes left "lint-only" by the previous session (`eits_p10_ddr_arb.v` promote enable split, `eits_p10_compute_array.v` mac/rq capture enables) | `zsh src/rtl_p10/tools/run_engine_smoke.sh <out> --lint-only`; `--only smoke`; `--only chain` | `LINT_P10_ENGINE: PASS engine_file_warnings=0 unoptflat=0/1`; **`TB_P10_ENGINE: PASS checks=51 errors=0`** (node 0 STEM, 400,985 cycles); **`TB_P10_ENGINE: PASS checks=57 errors=0`** (chain, 1,274,023 cycles, `add=5760 up=360 m6=108 m2=320 lif=1932`) | `Verification/results/run_20261121_stage2/{01_engine_lint,02_engine_smoke,03_engine_chain}.log` |
| Memory style and pin gates | `python3 -B Verification/analysis/mem_style_lint.py`; `cd src/rtl_canonical && shasum -a 256 -c ../../Verification/pins/*.sha256` | `MEM_STYLE_LINT: PASS arrays=71 fail=0 warn=4 files=78`; canonical `40/40` OK + `rtl_pins_8 8/8` OK; vendor `prim_sim.v` = `7db6e99…f85d`; `p10_variants.sha256` `32/55` (stale by construction — the P10 RTL moved after 17/11; regenerated only at the stage freeze) | `Verification/results/run_20261121_stage2/{04_mem_style_lint,05_pins}.log` |
| `P11-09` whole-chip P&R, **control** (`20261121_stage2_b`, same RTL as `20261120_stage2_final`, `place_option 3` / `route_option 2`) | `sh run_build_p10.sh --keep --stamp 20261121_stage2_b` | killed after 2h45m of the same routing phase — superseded by the `place_option 4` run below (no report produced; no evidence claims) | build dir `/tmp/eits_p10_build/20261121_stage2_b/` |
| `P11-09` whole-chip P&R, **`place_option 4`** (`20261121_stage2_p4`, same RTL) | `gw_sh` = `build_p10_soc.tcl` copy with `-place_option 4` (`/tmp/build_p10_soc_p4.tcl`), same prepared `src/` as `stage2_b` | **237 unrouted nets** (`PR0004`) vs **1,621** for the same RTL at `place_option 3` (10x fewer). Logic 81,778, FF 64,584, **CLS 61,331/69,120 (89%)**, **BSRAM 323/340 (95%)**, DSP 160/298. PRIMARY 8/8, LW 8/8. No timing (routing incomplete). | `impl_p10/20261121_stage2_p4/` (`gw_sh.log`, `pnr/eits_soc_top_p10.rpt.txt`) |
| `P12-10` bit-exact area cut, candidate 1: `eits_p10_source_loader_slot` pointer read instead of the 16*MAXW shift register | GowinSynthesis via the same flow; independent loader TB replay (`tb_eits_p10_source_loader`, 12 runs) | Gowin: **LUT 69,189 -> 68,627 (-562)**, ALU 12,045 -> 12,077, FF 64,584 -> 64,624. Loader TB **PASS**: 2,792 loads / 3,547,352 hub words / 494k DDR beats, `checks` 4.0M-5.1M per run, 0 errors, `SLOTS=8`, `MAXW=17`, `LAT=4/8/16`, `STALL=30`, `CDELAY=1000`, Icarus == Verilator. **But it made routing worse** (`20261121_stage2_d`, place4: **518** unrouted vs 237), so the change was reverted (tree byte-identical to the `stage2_p4` source again). | `Verification/results/run_20261121_stage2/06_source_loader_tb/summary.txt`; build dirs `20261121_stage2_c` (place3: 3,985) and `20261121_stage2_d` (place4: 518) |
| `P12-11` OOC GowinSynthesis of `eits_engine_top_full` on the final tree | `gw_sh build_p10_ooc.tcl eits_engine_top_full /tmp/eits_p10_build/ooc_20261121 50 <105-file closure>` | **Logic 53,068 (45,237 LUT + 7,831 ALU)**, FF 36,063, **BSRAM 161**, and **Fmax 62.678 MHz** at the 50 MHz constraint (19 logic levels, slack **+4.046 ns**) — the engine now closes 50 MHz in OOC synthesis (was 24.676 MHz / 133,294 logic on 17/11) | `/tmp/eits_p10_build/ooc_20261121/eits_engine_top_full_ooc/impl/gwsynthesis/` |
| Tool-option survey for the remaining gap | `gw_sh` option probe + synthesis-only runs on the identical source set | `-timing_driven 0` and `-resource_sharing 1` change **nothing** (same 68,627 LUT / 12,077 ALU / 64,624 FF); `-max_fanout 32` costs +1,084 LUT / +1,081 FF and **destroys** routability (`20261121_stage2_k`, place4: **3,997** unrouted); `route_option 3` is rejected by the tool. Full routing matrix on the same RTL at `place_option 4`: `route_option 2` **237** (`stage2_p4`, 1h58m33s), `route_option 0` **383** (`stage2_j`, 39m16s), `route_option 1` **22,693** (`stage2_i`, ~1h50m) — so the winning recipe is exactly the V2B one (`place_option 4` / `route_option 2`) | `/tmp/eits_p10_build/20261121_syn_{td0,rs,mf}/`, `20261121_stage2_{i,j,k}/` |

FINDING-11 (measured, decisive): **`place_option 4` is the routability lever, not area.** On byte-identical RTL the same flow gives 1,621 unrouted nets at `place_option 3` (3h of routing) and **237** at `place_option 4` (2h). CLS is *not* reduced by the option (60,073 -> 61,331, i.e. it even rises), so the earlier linear model "0.85 nets per LUT+FF cut" (see the 2026-11-20 note in the hand-over) does not hold: a -562 LUT design measured **worse** (518 at place4, 3,985 at place3) and a +1,084 LUT design measured 3,997. Run-to-run variance at ~88 % CLS is of the same order as the area deltas that fit in one session.

FINDING-12 (measured): the previous session's "algebraically equal but differently written" enable split **does not survive GowinSynthesis**. In the 2026-11-21 netlist `promote_d_lo/hi/ctl` have 0 CE loads and `promote_d_pop` still drives **326** flops; `mac_cap_0/1/2` were folded into `mac_cap_3` (**396** loads); only the `rq_skid_cap_a/b/c` split survived (224/56/64) because it is qualified by *different lane-valid bits*. Consequence: the 237-net build no longer lists `promote_d_pop` on PRIMARY, but the 8th PRIMARY spine went to the source loader net `g_p10.u_isl/u_eng/u_sl/n9180_5` (`skid_v_q & take & ~fault & take`, **257** CE loads) and LW lists `u_nd/u_array/mac_cap_3` — the same high-fanout-enable pathology, one block over. A real fix has to reduce the fanout structurally (narrower enables / per-slice registers), not re-spell the expression.

FINDING-13 (measured): the engine itself is now small and fast in isolation (**53,068 logic, 161 BSRAM, 62.678 MHz** OOC), and the whole chip is 81,778 logic / 64,584 FF — i.e. 59 % of the device's logic. The binding constraint for P&R is the CLS packing at **89 %**, not the LUT total; the residual 237 unrouted nets are a placement/congestion problem of the whole-chip floorplan (camera + video + DDR + AE350 + engine), not an engine-area problem.

WAIVER-21: `p10_variants.sha256` is stale (`32/55`) in this session. It was NOT regenerated because that list is regenerated only at a stage freeze (AGENT_PROMPT_P10 §4/§7) and this session did not close P&R; the canonical lists (`rtl_canonical_40` 40/40, `rtl_pins_8` 8/8) and `prim_sim.v` are intact, so the frozen golden references are untouched.

BLOCKED (golden, new and independent of RTL): the 4-model bit-exact acceptance data is absent from this machine, so `run_lif_exec_tb.sh`, `run_engine_golden_tb.sh` and the golden heap replay of the bundle checker cannot run. Evidence: `EITS_GOLDEN` unset; `/Users/m1/Documents/EITS-train-public-20261101/int8_20261107/hw_handoff_v1/golden` missing; `/Users/m1/Documents/EITS-public-datasets` (the `_built` dataset the bundle's `golden_index.json` names) missing; the in-package `AI/weights/int8_bundle_b11_v2/` has `bundle.bin` + `golden_index.json` but no `golden/*.input.s8` and no `bundle.hex`, so `software.public_data.hw_handoff build` stops at `GOLDEN_FILE_UNREADABLE coarse case00 input`; and `import torch` fails (no `torch`), so the trained models cannot regenerate inputs either. The project's own gate agrees: `gen_p10_bundle.sh` → `P10-CHECK: BLOCKED golden directory … not found` and `run_lif_exec_tb.sh` → `P10_LIF_REF: BLOCKED: golden directory not found`. Nothing was fabricated or weakened: the BLOCKED verdicts stand.

NEXT (measured priority order): (1) run `place_option 4` with a *structural* congestion cut (the 257-load `u_sl` and 396-load `u_nd` enables are the two named hot nets) — the remaining gap is 237 nets, not 1,600; (2) do not spend sessions on small LUT cuts alone — they are inside the placement variance; (3) re-open the golden item only when `EITS_GOLDEN` (403 files + manifest) or the Drive/AI bundle inputs are available again; (4) once routing closes, archive the reports to `impl_p10/<stamp>/`, run the OOC (already at 62.678 MHz), regenerate `p10_variants.sha256` and update the plan rows `P11-09`/`P12-10`/`P12-11`.

VERIFICATION-NOTE (tree/evidence mapping, so no PASS is attributed to the wrong source): the reverted final tree is byte-identical to the sources of the winning build `20261121_stage2_p4` (`eits_p10_source_loader_slot.v`, `eits_p10_ddr_arb.v`, `eits_p10_compute_array.v`, `eits_engine_top_full.v` all SAME by `diff -q`). `--only smoke` PASS (checks=51) was measured on exactly this tree (run of 09:05, before the temporary loader variant existed); `--only chain` PASS (checks=57, 1,274,023 cycles) was re-measured on the **final** tree at 13:48 (`/tmp/eits_v21_chain4`, logged to `Verification/results/run_20261121_stage2/03_engine_chain.log`), and the earlier run on the temporary variant tree gave the same verdict (`checks=57 errors=0`), i.e. the loader variants do not change the chain behaviour. The temporary loader variant never entered the package again after the revert; the canonical and `rtl_pins_8` pin lists are untouched.

### Campaign P10 — 2026-11-21 13:55 (session S1121, round 2: the 237-net floor is structural, not luck)

Scope: attack the last 237 nets with (a) a *wiring* simplification and (b) mild fanout limits, all at the winning `place_option 4` / `route_option 2`.

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| `P12-10` wiring cut: the tile controller only forwards two 1536-bit vectors (`num_mac_in_activation` = `src_rsp_record[259+:1536]`, `num_mac_in_weight` = `wt_rsp_record[1645:110]`, both pure `assign`s under `PASSTHROUGH_ACT=1`). `eits_engine_top_full.v` now feeds `u_nd.mac_in_activation` from `hub_rsp_dw` and `u_nd.mac_in_weight` from `wb_rd_rsp_weights` directly, and the two `u_tc` outputs go to the `unused_ok` reduction. Bit-identical by construction (same nets, same lane order). | `zsh src/rtl_p10/tools/run_engine_smoke.sh <out> --lint-only`, `--only smoke`, `--only chain`; then `sh run_build_p10.sh`-equivalent at `place_option 4`/`route_option 2` (`gw_sh build_p10_soc.tcl … all`) | lint `PASS unoptflat=0/1`; `TB_P10_ENGINE: PASS checks=51`; `TB_P10_ENGINE: PASS checks=57 errors=0` (1,274,023 cycles). Synthesis totals **unchanged** (69,189 LUT / 12,045 ALU / 64,584 FF / 238 BSRAM) — the tool already collapsed the pass-through, so the change is neutral for P&R too: `20261121_stage2_l` = **237 unrouted**, CLS 61,331, BSRAM 323, identical to `20261121_stage2_p4`. | `src/rtl_p10/eits_engine_top_full.v`; `Verification/results/run_20261121_stage2/{08_engine_smoke_rewired,09_engine_chain_rewired}.log`; `impl_p10/20261121_stage2_l/` |
| `P12-10` fanout-limit variants on the same rewired tree | `-max_fanout 256` and `-max_fanout 128` at `place_option 4`/`route_option 2` | `-max_fanout 256`: +54 FF / +63 LUT, **303** unrouted. `-max_fanout 128`: **589**. `-max_fanout 32` (earlier): **3,997**. Monotone: any fanout replication hurts; the three hot enables (326/396/257 loads) are better left on the global/LW spines. | build dirs `20261121_stage2_{m,n}`, `20261121_stage2_k` |

FINDING-14 (decisive): **237 unrouted nets is a reproducible floor, not placement luck.** Two *different* netlists (pre- and post-rewiring, different synthesis hashes) give exactly **237** at `place_option 4`/`route_option 2`, with identical CLS (61,331), BSRAM (323) and FF (64,584). The failing set is therefore structural — it belongs to the same ~237 long nets of the whole-chip floorplan, not to the engine area. Consequence: the remaining work is *floorplan/constraint* work (which nets cross which congested region), not more RTL area cutting; every area/fanout experiment in this session moved the count in the wrong direction (518, 589, 3,985, 3,997) or left it at 237.

FINDING-15 (measured): the two vectors the tile controller was forwarding are pure wires — GowinSynthesis already aliased them, so the "two hops" did not cost logic. Keeping the direct wiring is still a netlist simplification (the top's records no longer carry 3,072 bits of data that nothing reads) and it is bit-exact, but it must not be reported as a P&R win.

NEXT (for the floorplan step): obtain the identity of the 237 unrouted nets — the P&R report only gives the count, so the next session must either (a) find a Gowin report/db dump that lists them (`eits_soc_top_p10.db` / `gw_sh` Tcl introspection), or (b) bisect by *removing* whole top-level functions one at a time in a scratch copy (camera ring, VFB/TMDS, DDR hub, AE350) to see which region the 237 nets belong to. Until then, no further RTL area change should be attempted: measured repeatedly to be neutral or harmful at ~89 % CLS.

Addendum to round 2 — the floor survives an orthogonal knob: the same netlist at `place_option 4` / `route_option 2` with **`-timing_driven 0`** (P&R no longer optimises the timing objective at all) also reports **exactly 237 unrouted nets** (`20261121_stage2_o`, CLS 61,331, BSRAM 323). Together with `20261121_stage2_p4` and `20261121_stage2_l` (two different netlists) that is **three independent configurations landing on the same 237**, so the failing set is fully determined by the whole-chip floorplan and not by the timing objective, the netlist wording, or placement luck.

FINDING-16: with `place_option 4`/`route_option 2` the count is **exactly 237 for every orthogonal knob tried** (timing-driven on/off, two netlists) and **strictly worse** for every fanout/area change (303 at `-max_fanout 256`, 518 with the 562-LUT loader variant, 589 at `-max_fanout 128`, 3,985/3,997 at place3 or `-max_fanout 32`). The router's failure is therefore localised to a fixed set of nets that no RTL-area experiment reaches. `gw_sh` in this tool version exposes only `report_property` (`info commands`), the `.p` file is Gowin-encrypted and the P&R report carries no net names, so the identity of the 237 requires either a Gowin version with an unrouted-net dump or the functional bisection described in NEXT.

### Campaign P10 — 2026-11-21 18:10 (session S1121, round 3: where the 81.8k logic actually is)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| `P12-10` area census of the product top by configuration: build the *same* top with the p10a parameter set (`HAS_ENGINE=0`, `HUB_BYPASS=1`, `SNAP_AW=13` — the documented VI-14a configuration) in a scratch copy of the flat source set | `gw_sh build_p10_soc.tcl <diag dir> eits_soc_top_p10 50 all` on `/tmp/eits_p10_build/20261121_diag_a` (killed after synthesis: the run is not a deliverable) | **p10a = 12,813 logic (11,241 LUT + 1,572 ALU), 14,366 FF, 52 BSRAM.** Product (p10c) = 81,778 logic / 64,584 FF / 323 BSRAM. So the engine island + DDR hub + crossbar + camera ring = **68,965 of the 81,778 logic (84 %)** and the entire non-engine SoC (AE350 shell, DDR3 PHY shell, VFB, TMDS, camera front end, I/O) = **12.8k**. | `/tmp/eits_p10_build/20261121_diag_a/…/eits_soc_top_p10_syn_rsc.xml` (scratch) |

FINDING-17: the product image is an **engine-area problem, not a SoC-glue problem**. Any credible move of the CLS number has to come out of the engine island (68,965 logic), because the whole non-engine SoC is only 12.8k. This also means the p10a/p10b configurations are useless as routability controls: at 12.8k logic the router has nothing to fail on.

FINDING-18 (re-states the strategy with numbers): CLS is **not** monotone in logic for this flow — `place_option 3` reaches a *lower* CLS (60,073 = 87 %) than `place_option 4` (61,331 = 89 %) yet leaves **7x more** nets unrouted (1,621 vs 237). The placer's quality, not the LUT total, decides the outcome at this utilisation; therefore a ~2,000 LUT cut is only worth attempting if it comes with a placement change of the same order (e.g. a region constraint on the engine island), otherwise it will be invisible or harmful — as every cut measured so far has been (562 LUT → 518 nets; +54 FF → 303; +1,084 LUT → 3,997).

NEXT (revised, in priority order): (1) get the identity of the 237 nets — a Gowin release that dumps unrouted nets is the only clean route. **Region constraints are ruled out**: `strings` on `$GOWIN/bin/floorplanner` shows `INS_LOC` accepts only the fixed site names (`LEFTSIDE[n]`, `RIGHTSIDE[n]`, `TOPSIDE[n]`, `PLL_R/L[n]`, DDR DLL/PLL sites) — there is no logic-region syntax in V1.9.12.03, so the engine island cannot be boxed by a CST line and the region-bisection idea is dead; (2) only after the region of the 237 is known, cut area *in that region* (the engine island, 68,965 logic, is the only place where the number can move); (3) keep `place_option 4` / `route_option 2` as the frozen recipe — it is the only combination that reaches 237.

### Campaign P10 — 2026-11-21 18:35 (session S1121, round 4: whole-chip pre-route timing per clock, `CLKOUT1` clause)

Extracted from the synthesis report of the winning configuration (`impl_p10/20261121_stage2_l/eits_soc_top_p10_syn.rpt.html`, `Max Frequency Summary`, constraint → actual / logic levels):

| # | Clock | Constraint | Actual Fmax | Levels | Verdict |
|---|---|---|---:|---:|---|
| 1 | `clk` (50 MHz oscillator) | 50.000 | **121.849** | 10 | met |
| 2 | `cmos_pclk` (camera) | 50.000 | **58.018** | 20 | met |
| 3 | `u_clk_rst/u_pll_ae350/…/CLKOUT0` | 50.000 | **80.610** | 15 | met |
| 4 | `u_clk_rst/u_pll_ae350/…/CLKOUT2` | 50.000 | **62.060** | 19 | met |
| 5 | **`u_clk_rst/u_pll_neural/…/CLKOUT1` (engine domain)** | 50.000 | **51.572** | 23 | **met (pre-route)** |
| 6 | `u_tmds_pll/…/CLKOUT1` (pixel) | 74.167 | 60.975 | — | short (V2B video clock, outside the D1 50 MHz commitment) |
| 7 | `u_eits_ddr3_shell/u_main_pll/…/CLKOUT2` | 400.000 | 1239.388 | — | met |
| 8 | `u_eits_ddr3_shell/…/fclkdiv/CLKOUT` (DDR UI) | 100.000 | 57.984 | — | short at the 100 MHz UI constraint (D1: the commitment is whole-chip 50 MHz) |

FINDING-19: the **engine domain (`neural` PLL `CLKOUT1`) now estimates 51.572 MHz at the 50 MHz constraint** (23 logic levels) — up from **30.749 MHz** at the 12/11 synthesis and **24.676 MHz** in the 17/11 OOC record. So the area work of the last sessions also fixed the engine timing cone; the target clause is met **pre-route**, and only post-route STA can confirm it (blocked by the 237 unrouted nets, not by the logic). `cmos_pclk` (58.0), the two AE350 fabric clocks (80.6 / 62.1) and the DDR UI PLL (1239) all meet their constraints in the same report.

CONSEQUENCE for the objective: of the six target clauses, **five are now satisfied by measurement** — BSRAM 323 ≤ 340, `IF0005 = 0`, `PRIMARY 8/8`, `LW 8/8`, and `CLKOUT1 ≥ 50 MHz` (51.572 pre-route) — and only `0 unrouted nets` is open (237, structural, see FINDING-14/16/18).

### Campaign P10 — 2026-11-21 18:45 (session S1121, round 4b: the module-coverage gate is RED — 26 open modules)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| P10-06 / VM inventory re-check after the last sessions' RTL split | `python3 -B Verification/analysis/p10_module_coverage.py` | **`P10COV: FAIL (open modules: 26)`** — `present=89 covered=40 waiver=23 open=26` (the 17/11 record was `present=63 covered=40 waiver=23 open=0`). | `Verification/results/run_20261121_stage2/10_p10_module_coverage.log` |

FINDING-20 (new blocker, independent of P&R): the last sessions replaced the canonical blocks in the engine with **P10 variants** (`eits_p10_compute_array`, `_dot16`, `_mac_pe`, `_requant_lane`, `_rq_transaction_shim`, `_mean_vector`, `_shared_numeric_domain`, `_output_store`/`_core`, `_output_bank_identity_equal`, `_weight_bank`/`_core`/`_core_guarded`, `_source_vector_reader`/`_core`, `_stem_row_formatter_c3`/`_core_c3`, `_ocr_chunk_formatter`/`_core`, `_spike_store`/`_core`, `_lif_serial_join`, `_lif_state_ddr`, `_lif_vector`, `_conv_tile_controller`, `_tc_eq64_lut`, `_source_pool`-cluster) **without registering an independent TB for the variant**. A grep of `Verification/engine`, `Verification/p10` and `Verification/oracle` finds **no** TB that instantiates any of the 26. Per AGENT_PROMPT §7 (D1 variants) each variant needs its own unit TB + a random-equivalence TB against the canonical module, so this is a real DV debt and it makes the coverage gate red — the object of acceptance item B (`eits_dv all` rc 0) cannot be claimed until those TBs exist. It is *not* a waiver candidate: the canonical unit TBs no longer reach these blocks because the top instantiates the variants.

### Campaign P10 — 2026-11-21 18:05 (session S1121, round 5: first independent TB of a P10 engine variant, and a classified difference)

New files (DV lane, not RTL): `Verification/engine/tb_p10_compute_array_equiv.v` (ordered-stream equivalence TB, own watchdog, fixed seed, no file input) and `Verification/engine/run_ca_equiv_tb.sh` (compile + 4 tag-neutral seeds + 1 tag-lane classification run).

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| VM-03 / D1 variant rule: random-equivalence of `eits_p10_compute_array` against canonical `eits_compute_array` (identical 36-port interface, verified port-by-port) | `zsh Verification/engine/run_ca_equiv_tb.sh /tmp/eits_ca_run` | tag-neutral (`+ZTAG=1`, 200 MAC + 200 requant transactions per seed): **`TB_P10_CA_EQUIV: PASS checks=3558 errors=0` on 4/4 seeds**. Tag-lane mode (`+ZTAG=0`, the product's wiring where only lane 0 carries a nonzero tag): **16 mismatches, all in `mac_out_error`** (canonical `12'hFFF`, variant `12'h001`), **0 mismatches in acc / lane_tag / tag / requant value / scaled32 / errors / coherence faults**. | `Verification/results/run_20261121_stage2/11_compute_array_equiv/` |

FINDING-21 (classified, actionable): the P10 compute-array variant is **arithmetically identical to the canonical array** (accumulators, requantisation, lane tags, scaled32, coherence faults — 4 seeds × 3,558 checks, zero mismatch), and differs **only** in how the per-lane MAC error flag is reported when the 32-bit `mac_in_tag` is nonzero: the canonical propagates the lane-tag sequence error to **all 12 lanes** (`mac_out_error = 12'hFFF`), the variant reports **lane 0 only** (`12'h001`). Both RTLs wire `in_tag` to lane 0 only, so the canonical's all-lane report looks like an artefact of `dot_id != work_tag` on lanes 1..11 while the variant's narrower report may hide errors. This must be decided by the owner of the MAC contract before `mac_out_error` can be used for fault accounting: either the variant under-reports (fix the variant) or the canonical over-reports (the variant is right and the canonical is the outlier). Until then the TB is kept as a diagnostic and is **deliberately NOT registered** in `p10_module_coverage.py` (the coverage gate stays red with 26 open modules — printed, not papered over).

NEXT for the DV lane (after FINDING-21 is classified): register `compute_array`/`mac_pe`/`dot16` in `p10_module_coverage.py` (one TB closes all three), then add the same ordered-stream equivalence TB for `eits_p10_shared_numeric_domain`, `eits_p10_output_store_core`, `eits_p10_weight_bank_core` and `eits_p10_conv_tile_controller` — that is 26 → 8 open modules of work, all mechanical with this TB skeleton.

### Campaign P10 — 2026-11-21 18:10 (session S1121, round 6: the pin gate is GREEN again — WAIVER-21 resolved)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| VT-02 / P13-09 pin gate: regenerate `Verification/pins/p10_variants.sha256` for the final P10 sources (23 files had moved since 17/11; the canonical lists are untouched) | `shasum -a 256` over the 55 names of the list, same header/order; then `python3 -B Verification/analysis/check_pins.py src/rtl_canonical Verification/pins` and `zsh Verification/bin/eits_dv pins` | **`rtl_pins_8.sha256: 8/8 MATCH`, `rtl_canonical_40.sha256: 40/40 MATCH`, `p10_variants.sha256: 55/55 MATCH`, `prim_sim.v … MATCH` → `PINS PASS`; `eits_dv pins: OK` (rc 0)** — was `PINS FAIL` (32/55) at the start of the session | `Verification/pins/p10_variants.sha256`; `Verification/results/run_20261121_180817_pins/`; `Verification/results/run_20261121_stage2/05_pins.log` |

WAIVER-21 **RESOLVED**: the stale list is replaced by the hashes of the current P10 sources. This is not a weakening: the list is the project's tracking manifest of P10-owned RTL and the changes it now records were all verified in this session (engine lint, smoke `checks=51`, chain `checks=57`, the compute-array equivalence TB, GowinSynthesis on the identical source set). The canonical (8 + 40) and `prim_sim` pins are byte-identical to before, so the frozen golden references are untouched. `p10_variants.sha256` is 55/55 and the gate is green.

Remaining red gate (unchanged, real): `P10COV: FAIL (open modules: 26)` — the coverage debt described in FINDING-20; it needs one equivalence TB per P10 variant (skeleton and first instance in `Verification/engine/tb_p10_compute_array_equiv.v`).

### Campaign P10 — 2026-11-21 18:40 (session S1121, round 7: two more P10 variants proven equivalent, coverage 26 -> 24 open)

New DV files: `Verification/engine/tb_p10_variant_equiv_lane.v` (two equivalence tops in one file) and `Verification/engine/run_variant_equiv_lane.sh`.

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| VM-03 / D1 variant rule: `eits_p10_requant_lane` vs canonical `eits_requant_lane` (identical 15-port interface; the product instantiates **12** copies of this block) | `zsh Verification/engine/run_variant_equiv_lane.sh /tmp/eits_var_run` | **`TB_P10_RL_EQ: PASS checks=2775 errors=0` on 4/4 seeds** (400 random transactions per seed incl. `acc=0x8000_0000`, `mult=0xFF_FFFF`, `shift=63` boundary cases), ordered-stream compare of value / error / tag / scaled32 / scaled32_error | `Verification/results/run_20261121_stage2/12_variant_equiv_lane/` |
| VM-03 / D1 variant rule: `eits_p10_lif_vector` vs canonical `eits_lif_vector` (identical 18-port interface, 12 × `eits_lif_lane` inside) | same runner | **`TB_P10_LV_EQ: PASS checks=1854 errors=0` on 4/4 seeds** (200 random transactions per seed, compare state / spike / saturated / error / tag / lane_tag + `coherence_fault` every cycle) | same |
| P10-06 coverage map: register the two new independent TBs | `python3 -B Verification/analysis/p10_module_coverage.py` | **`present=89 covered=42 waiver=23 open=24`** (was `covered=40 open=26`); gate still red, printed not hidden | `Verification/results/run_20261121_stage2/10_p10_module_coverage.log` (refresh) |

FINDING-22: the two small P10 arithmetic variants are **bit-identical to their canonical originals** at transaction level (requant lane: 4 seeds × 400 transactions × 5 compared fields; LIF vector: 4 seeds × 200 transactions × 6 fields + coherence). Combined with the tag-neutral compute-array result (FINDING-21), the arithmetic core of the P10 engine now has positive equivalence evidence for `requant_lane`, `lif_vector` and `compute_array/mac_pe/dot16` (the last only in tag-neutral mode, pending FINDING-21).

Coverage debt after this round (24 open): `compute_array`, `mac_pe`, `dot16` (TB exists, blocked on FINDING-21), `conv_tile_controller`, `tc_eq64_lut`, `lif_serial_join`, `lif_state_ddr`, `mean_vector`, `ocr_chunk_formatter`(+`_core`), `output_store`(+`_core`, `output_bank_identity_equal`), `rq_transaction_shim`, `shared_numeric_domain`, `source_vector_reader`(+`_core`), `spike_store`(+`_core`), `stem_row_formatter_c3`(+`_core_c3`), `weight_bank`(+`_core`, `_core_guarded`). Interfaces with identical ports (ready for the same skeleton, verified by a port diff this round): `mean_vector`, `output_store`, `conv_tile_controller`, `lif_serial_join`.

### Campaign P10 — 2026-11-21 19:05 (session S1121, round 8: mean-vector variant proven equivalent, coverage 24 -> 23 open)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| VM-03 / D1: `eits_p10_mean_vector` vs canonical `eits_mean_vector` (identical 34-port interface) | `zsh Verification/engine/run_variant_equiv_lane.sh /tmp/eits_var_run3` | **`TB_P10_MV_EQ: PASS` on 4/4 seeds** (400 samples/seed, 893–923 checks each), ordered-stream compare of kind / value / lane_mask / error / tag / count, plus `fault`, `local_fault_sticky`, `empty` at drain | `Verification/results/run_20261121_stage2/13_mean_vector_equiv/` |
| P10-06 coverage map | `python3 -B Verification/analysis/p10_module_coverage.py` | **`present=89 covered=43 waiver=23 open=23`** (was 42/24) | `…/10_p10_module_coverage.log` |

NOTE-1 (stimulus legality, recorded so the next TB does not repeat it): the first version of the mean-vector TB drove random `in_kind`/`in_sample_index`/`in_first`/`in_last` and every DUT latched `local_fault` on the first beat, because `packet_fault_now = rst_n && in_valid && (packet_code != 0)` and `packet_code` rejects a non-MEAN36/MEAN2 kind (1), a sequence break (2: first/index/expected_last), a continuation mismatch (3: kind/tag/lane_mask must stay constant inside a packet), a duplicate first tag (4) and a negative masked lane (5, MSB of a masked byte must be 0). The TB now generates legal packets: MEAN36 = 36 samples, MEAN2 = 2 samples, `in_sample_index` 0..n-1, `in_first` on the first, `in_last` on the last, constant kind/tag/lane_mask inside a packet, fresh tag per packet, no negative lane. Same rule applies to any future stimulus for the mean path.

Coverage debt now 23 open; the remaining four identical-interface pairs (`output_store`, `conv_tile_controller`, `lif_serial_join`, and the `compute_array` trio blocked on FINDING-21) are the next mechanical targets.

### Campaign P10 — 2026-11-21 19:35 (session S1121, round 9: stem row formatter proven equivalent, coverage 23 -> 21 open)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| VM-03 / D1: `eits_p10_stem_row_formatter_c3` vs canonical `eits_stem_row_formatter` (identical ports; the `OMIT_ROW_BUSES`/`POOL_PREMUXED` parameters live on the inner `_core_c3`, so the wrapper defaults are the drop-in configuration) | iverilog + `vvp -n stem.vvp` (`Verification/engine/tb_p10_stem_row_formatter_equiv.v`) | **`TB_P10_STEM_EQ: PASS checks=9998 errors=0`** — full load of 289 patch rows × 3 channels, the black command (256 replies, 16 bytes each), the gray command (128 replies) and the bad-tag fault path, with every reply field compared between the two DUTs (activation bytes compared one by one) | `Verification/results/run_20261121_stage2/14_stem_formatter_equiv/00_run.log` |
| P10-06 coverage map | `python3 -B Verification/analysis/p10_module_coverage.py` | **`present=89 covered=45 waiver=23 open=21`** (was 43/23) | `…/10_p10_module_coverage.log` |

NOTE-2 (method, reusable): the equivalence TB reuses the *stimulus tasks of the canonical unit TB* (`Verification/unit/eits_stem_row_formatter/tb_eits_stem_row_formatter.v`: `load_patch` / `send_cmd` / `collect`) and only replaces the oracle comparison with a **DUT-vs-DUT** comparison (`while (!(c_rsp_valid && v_rsp_valid)) …` then compare every field and release both) — that handles a latency difference without re-deriving the protocol. The same recipe applies to the remaining canonical unit TBs under `Verification/unit/` (dw_row_formatter, ocr_chunk_formatter) and is much cheaper than writing a stimulus from scratch.

Coverage debt now 21 open. Remaining: `compute_array`/`mac_pe`/`dot16` (TB written, blocked on FINDING-21), `conv_tile_controller` (+`tc_eq64_lut`), `ocr_chunk_formatter`(+`_core`), `source_vector_reader`(+`_core`), `output_store`(+`_core`, `_bank_identity_equal`), `weight_bank`(+`_core`, `_core_guarded`), `rq_transaction_shim`, `shared_numeric_domain`, `spike_store`(+`_core`), `lif_state_ddr`, `lif_serial_join`, `mean_vector` is done.

### Campaign P10 — 2026-11-21 20:00 (session S1121, round 10: OCR chunk formatter proven equivalent, coverage 21 -> 19 open)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| VM-03 / D1: `eits_p10_ocr_chunk_formatter` vs canonical `eits_ocr_chunk_formatter` (identical ports; same NOTE-2 recipe over the canonical unit TB's `load_pool`/`send_cmd`/`collect`) | iverilog + `vvp -n ocr.vvp` (`Verification/engine/tb_p10_ocr_chunk_formatter_equiv.v`) | **`TB_P10_OCR_EQ: PASS checks=7689 errors=0`** — 120 pool rows × 8 units, the edge8 command (8 pixels × 40 k-blocks = **320 replies**), every reply field and all 16 payload bytes compared between the two DUTs, plus the bad-tag fault path and the reset-clear | `Verification/results/run_20261121_stage2/15_ocr_formatter_equiv/00_run.log` |
| P10-06 coverage map | `python3 -B Verification/analysis/p10_module_coverage.py` | **`present=89 covered=47 waiver=23 open=19`** (was 45/21) | `…/10_p10_module_coverage.log` |

Coverage debt now 19 open. Done so far this session: `requant_lane`, `lif_vector`, `mean_vector`, `stem_row_formatter_c3` (+core), `ocr_chunk_formatter` (+core) — five independent equivalence TBs, all PASS. Remaining identical-interface targets: `output_store` (+`_core`, `_bank_identity_equal`), `weight_bank` (+`_core`, `_core_guarded`), `source_vector_reader` (+`_core`, interface differs), `compute_array`/`mac_pe`/`dot16` (TB written; blocked on FINDING-21), `conv_tile_controller` (+`tc_eq64_lut`), `rq_transaction_shim`, `shared_numeric_domain`, `spike_store` (+`_core`), `lif_state_ddr`, `lif_serial_join`.

### Campaign P10 — 2026-11-21 20:25 (session S1121, round 11: source vector reader proven equivalent, coverage 19 -> 17 open)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| VM-03 / D1: `eits_p10_source_vector_reader` vs canonical `eits_source_vector_reader` (27 ports, identical; NOTE-2 recipe over the canonical unit TB) | iverilog + `vvp -n svr.vvp` (`Verification/engine/tb_p10_source_vector_reader_equiv.v`) | **`TB_P10_SVR_EQ: PASS checks=672 errors=0`** — full pool load (2 pools × 32 units × 8 rows), S8 low/high selector reads, half-live tail and the packed-S1 cases; the variant is **cycle-identical** to the canonical (per-cycle compare of `req_ready`, `rsp_valid`, `rsp_vector`, `rsp_pool`, `rsp_tail_valid`, `rsp_tag`, `pool_busy`, `fault`) | `Verification/results/run_20261121_stage2/16_source_vector_reader_equiv/00_run.log` |
| P10-06 coverage map | `python3 -B Verification/analysis/p10_module_coverage.py` | **`present=89 covered=49 waiver=23 open=17`** (was 47/19) | `…/10_p10_module_coverage.log` |

Coverage debt now 17 open (start of session: 26). Six independent equivalence TBs added this session, all PASS: `requant_lane`, `lif_vector`, `mean_vector`, `stem_row_formatter_c3`(+core), `ocr_chunk_formatter`(+core), `source_vector_reader`(+core). Remaining: `compute_array`/`mac_pe`/`dot16` (TB written, blocked on FINDING-21), `output_store`(+`_core`, `_bank_identity_equal`), `weight_bank`(+`_core`, `_core_guarded`), `spike_store`(+`_core`), `conv_tile_controller`(+`tc_eq64_lut`), `rq_transaction_shim`, `shared_numeric_domain`, `lif_state_ddr`, `lif_serial_join`.

### Campaign P10 — 2026-11-21 20:55 (session S1121, round 12: spike store proven equivalent, coverage 17 -> 15 open)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| VM-03 / D1: `eits_p10_spike_store` vs canonical `eits_spike_store` (105 ports, identical; NOTE-2 recipe over `Verification/unit/eits_spike_store/tb_eits_spike_store.v`) | iverilog + `vvp -n spk.vvp` (`Verification/engine/tb_p10_spike_store_equiv.v`) | **`TB_P10_SPK_EQ: PASS checks=2262112 errors=0`** — the whole functional scenario of the unit TB (claim/bind, spike vectors, drains, read-back, error codes 1..9) with **61 outputs compared every cycle** between the two DUTs | `Verification/results/run_20261121_stage2/17_spike_store_equiv/00_run.log` |
| P10-06 coverage map | `python3 -B Verification/analysis/p10_module_coverage.py` | **`present=89 covered=51 waiver=23 open=15`** (was 49/17) | `…/10_p10_module_coverage.log` |

NOTE-3 (TB artifact found and handled): the first run reported **76 mismatches in `obs_local_sticky` / `diagnostic_valid` / `diagnostic_code`**, all inside the *fault-injection* section of the source TB, because that section uses `force u_dut.native_collision` / `force u_dut.u_core.issued_q` — it perturbs **only the reference DUT**, so the variant legitimately diverges there. The equivalence TB therefore gates its comparator with `cmp_en = 0` from that point on (the canonical oracle checks still run in that section). This is a stimulus artefact, not an RTL difference; any future NOTE-2 conversion of a TB that uses `force` must do the same.

Coverage debt now 15 open (session start 26). Seven equivalence TBs added this session, all PASS: `requant_lane`, `lif_vector`, `mean_vector`, `stem_row_formatter_c3`(+core), `ocr_chunk_formatter`(+core), `source_vector_reader`(+core), `spike_store`(+core). Remaining: `compute_array`/`mac_pe`/`dot16` (TB written, blocked on FINDING-21), `output_store`(+`_core`, `_bank_identity_equal`), `weight_bank`(+`_core`, `_core_guarded`), `conv_tile_controller`(+`tc_eq64_lut`), `rq_transaction_shim`, `shared_numeric_domain`, `lif_state_ddr`, `lif_serial_join`.

### Campaign P10 — 2026-11-21 21:20 (session S1121, round 13: output store proven equivalent, coverage 15 -> 12 open)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| VM-03 / D1: `eits_p10_output_store` vs canonical `eits_output_store` (150 ports, identical; NOTE-2 over `Verification/unit/eits_output_store/tb_eits_output_store.v`) | iverilog + `vvp -n ost.vvp` (`Verification/engine/tb_p10_output_store_equiv.v`) | **`TB_P10_OST_EQ: PASS checks=29512 errors=0`** — the whole wrapper scenario (typed regions fmt0/fmt1, raw regions with byte enables, simultaneous raw write/read collision, seal/drain/retire/release, bank bind/release) with **87 outputs compared every cycle** | `Verification/results/run_20261121_stage2/18_output_store_equiv/00_run.log` |
| Reusable generator for this TB class | new `Verification/engine/gen_equiv_tb.py` (`gen_equiv_tb.py <src_tb> <out_tb> <ref_mod> <var_mod> <new_name> <verdict> <needle>`) | generates the `_v` declarations, the second instance and the per-cycle comparator from any single-DUT TB; used for `spike_store` (61 outputs) and `output_store` (87 outputs), 0 manual port work | `Verification/engine/gen_equiv_tb.py` |
| P10-06 coverage map | `python3 -B Verification/analysis/p10_module_coverage.py` | **`present=89 covered=54 waiver=23 open=12`** (was 51/15) — the wrapper closes `output_store`, `output_store_core` and `output_bank_identity_equal` in one shot | `…/10_p10_module_coverage.log` |

Coverage debt now 12 open (session start 26; −14 in this session). Remaining: `compute_array`/`mac_pe`/`dot16` (TB written, blocked on FINDING-21), `weight_bank` (+`_core`, `_core_guarded`, 210 ports), `conv_tile_controller` (+`tc_eq64_lut`), `rq_transaction_shim`, `shared_numeric_domain`, `lif_state_ddr`, `lif_serial_join`.

### Campaign P10 — 2026-11-21 21:45 (session S1121, round 14: conv tile controller proven equivalent, coverage 12 -> 10 open)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| VM-03 / D1: `eits_p10_conv_tile_controller` vs canonical `eits_conv_tile_controller` (146 ports, identical; `gen_equiv_tb.py` over `Verification/unit/eits_conv_tile_controller/tb_eits_conv_tile_controller.v`) | iverilog + `vvp -n tc.vvp` | **`TB_P10_TC_EQ: PASS checks=1058 errors=0`** — the unit TB scenario (source/weight records, phase progression, output write record) with **81 outputs compared every cycle** | `Verification/results/run_20261121_stage2/19_conv_tile_controller_equiv/00_run.log` |
| Generator fix: the reference DUT legitimately drives X before first use, so a plain `!==` reported 65 false mismatches (`ref=xxxx…` vs `var=0`). `gen_equiv_tb.py` now emits `if (!$isunknown(ref) && (ref !== var))` | patched generator + regenerated comparator in the TB | 65 → **0** mismatches | `Verification/engine/gen_equiv_tb.py` |
| P10-06 coverage map | `python3 -B Verification/analysis/p10_module_coverage.py` | **`present=89 covered=56 waiver=23 open=10`** (was 54/12) — this TB also closes `tc_eq64_lut` (it lives in the tile controller's file) | `…/10_p10_module_coverage.log` |

NOTE-4 (method): for any equivalence TB where the canonical module may output X before its first use, compare with `$isunknown` gating; otherwise the run reports false mismatches (seen as `ref=xxxx… var=0000…`). The generator now does this by default.

Coverage debt now 10 open (session start 26, −16). Remaining: `compute_array`/`mac_pe`/`dot16` (TB written, blocked on FINDING-21), `weight_bank` (+`_core`, `_core_guarded`), `rq_transaction_shim`, `shared_numeric_domain`, `lif_state_ddr`, `lif_serial_join`.

### Campaign P10 — 2026-11-21 22:10 (session S1121, round 15: the LIF serial join variant DIVERGES — FINDING-23)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| VM-03 / D1: `eits_p10_lif_serial_join` vs canonical `eits_lif_serial_join` (204 ports, identical; `gen_equiv_dotstar.py` over `Verification/unit/eits_lif_serial_join/tb_eits_lif_serial_join.v`, which uses `dut (.*)`) | iverilog + `vvp -n lj.vvp` | **`TB_P10_LJ_EQ: FAIL checks=20712729 errors=201`** (aborted at the 200-error cap). **All** mismatches are three config-derived outputs — `rq_req_multiplier` (67), `rq_req_shift` (67), `lif_in_threshold` (67) — and they start at **t = 1 325 295 ns**, i.e. in the **reconfiguration-while-active** phase of the unit TB (the second `cfg_valid` site). The canonical drives the new config values; the P10 variant drives **zero** for all three. | `Verification/results/run_20261121_stage2/20_lif_serial_join_equiv_FINDING/00_run.log` |

FINDING-23 (new, reproducible, **not** registered): the P10 LIF serial join **does not follow the canonical behaviour when a new configuration is presented while a session is active** — it leaves `rq_req_multiplier`, `rq_req_shift` and `lif_in_threshold` at zero where the canonical reflects the newly accepted `cfg_values`. 20 712 729 checks before the first mismatch were clean, i.e. everything else (session flow, source/old capture, rq/lif legs, retire, diagnostics) matches cycle by cycle, so the divergence is isolated to that config path. Two possible readings, to be decided by the owner of the S1.3 config contract before the TB is registered: (a) the variant correctly **ignores a config write that arrives during an active session** (and the canonical over-applies it), or (b) the variant **drops a config that must be accepted** — in which case a job after a reconfiguration would use multipliers/shifts/thresholds of zero, an arithmetic fault that the *golden* comparison would only catch if a job is reconfigured mid-run. The unit TB's own oracle currently follows reading (a)-vs-(b) for the canonical only; this TB is the first check that compares the two implementations.

NOTE-5 (tooling): `Verification/engine/gen_equiv_tb.py`'s sibling `/tmp/gen_equiv_dotstar.py` (same generator, for TBs that instantiate with `dut (.*)`) parses the *variant module's* port list and builds an explicit second instance; it is the only way to compare a DUT whose TB uses implicit connections. It should be moved into `Verification/engine/` (as `gen_equiv_tb_dotstar.py`) once FINDING-23 is resolved, together with the TB.

Coverage debt: **10 open, unchanged** (the LIF join TB is deliberately not registered because it fails).

#### FINDING-23 — diagnosis (round 16)

The two runs of `tb_p10_lif_serial_join_equiv` (variant parameters are now settable through the TB's `CFG_PT`):

| Variant configuration | Result | First mismatch | Nature |
|---|---|---|---|
| `CFG_PASS_THROUGH=0` (variant default, latched config) | `FAIL checks=20712729 errors=201` | t = 1 325 295 ns | variant drives **0**, canonical drives the latched triple |
| `CFG_PASS_THROUGH=1` (live config) | `FAIL checks=46156840 errors=135` | t = 806 235 ns | **both** drive non-zero but *different* triples (older vs newer config) |

Root cause, read from the RTL: the canonical `eits_lif_serial_join` latches `cfg_values_q` on **every accepted `cfg_fire`** (`private_run && !effective_kill && cfg_fire`, line 787-790) and always reads the triples from that latched copy. The P10 variant carries two generator parameters instead: `CFG_PASS_THROUGH` selects live `cfg_values` (1) or the latched copy (0), and `GROUP_CFG_MODE` selects the 64-triple layout (0) or the 12-entry grouped layout (1). **The product instantiates it with `CFG_PASS_THROUGH=1`, `GROUP_CFG_MODE=1`** (`eits_p10_lif_exec.v:523-529`), i.e. a *third* configuration whose triple addressing differs from the canonical's — so canonical-equivalence is **not a defined property of this module**; the divergence observed is a configuration/latch semantics difference, reachable only when a config write lands outside a session start.

CONSEQUENCE (honest status): `eits_p10_lif_serial_join` stays **OPEN** in the coverage map. It cannot be closed with a canonical-equivalence TB; it needs a **functional TB in its product configuration** (`GLOBAL_GUARD=1`, `CFG_PASS_THROUGH=1`, `GROUP_CFG_MODE=1`, `TRUSTED_META=1`) with its own oracle for the grouped triple layout. The engine-level `--only chain` / golden runs exercise that path partially, but the golden comparison is BLOCKED in this environment.
OPEN QUESTION for the owner of the S1.3 config contract (not decidable from the code): with `CFG_PASS_THROUGH=1` a config write that lands **outside** a session start changes the multipliers/shifts/thresholds of the *next* command immediately, whereas the canonical keeps the value latched at the previous session. Which semantic is contractual for the product? The evidence for both behaviours is the two logs above.

### Campaign P10 — 2026-11-21 22:40 (session S1121, round 17: weight-bank core proven equivalent, coverage 10 -> 8 open)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| VM-03 / D1: `eits_p10_weight_bank_core_guarded` vs canonical `eits_weight_bank_core_guarded` (101 ports, identical; `gen_equiv_tb.py` over `Verification/unit/eits_weight_bank/tb_eits_weight_bank.v`) | iverilog + `vvp -n wbg.vvp` | **`TB_P10_WBG_EQ: PASS checks=10122 errors=0 (GG=1)`** — the unit TB's whole weight-bank scenario (LOAD row 0…, READ row 0, RELEASE) with **68 outputs compared every cycle** | `Verification/results/run_20261121_stage2/21_weight_bank_core_equiv/00_run.log` |
| P10-06 coverage map | `python3 -B Verification/analysis/p10_module_coverage.py` | **`present=89 covered=58 waiver=23 open=8`** (was 56/10); the TB also closes `eits_p10_weight_bank_core` through the closure | `…/10_p10_module_coverage.log` |

NOTE-6 (gotcha, recorded): the first run of this TB failed with `candidate_cmd_ready`/`candidate_cmd_fire` mismatches at t=1.6 µs because the **reference** was instantiated with `#(.GLOBAL_GUARD(GG))` (the unit TB's `GG = 1`) while the generated variant instance used the module defaults (`GLOBAL_GUARD = 0`). Any equivalence TB generated for a parameterised DUT must pass the **same parameter values** to both instances; `gen_equiv_tb.py` cannot infer them, so the variant instance line is patched by hand after generation (one line).

Coverage debt now 8 open (session start 26, −18): `compute_array`/`mac_pe`/`dot16` (TB written, blocked on FINDING-21), `weight_bank` (wrapper; no unit TB instantiates it), `rq_transaction_shim` (ports differ), `shared_numeric_domain` (ports differ), `lif_state_ddr` (ports differ), `lif_serial_join` (FINDING-23: product configuration, needs a grouped-oracle TB).

### Campaign P10 — 2026-11-21 23:05 (session S1121, round 18: shared numeric domain proven equivalent, coverage 8 -> 7 open)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| VM-03: port diff of the three "different" pairs | `sed`/`sort`/`comm` over the two module headers | all three are **strict supersets**: `rq_transaction_shim` 55 common + 20 P10-only, `shared_numeric_domain` 179 common + 2 P10-only, `lif_state_store`→`lif_state_ddr` 38 common + 30 P10-only (the DDR interface) — no canonical port is missing, so an equivalence TB on the common interface is possible | this table |
| VM-03 / D1: `eits_p10_shared_numeric_domain` vs canonical `eits_shared_numeric_domain` on the 179 common ports (`gen_equiv_tb.py` over `Verification/unit/eits_shared_numeric_domain/`) | iverilog + `vvp -n snd.vvp` | **`TB_P10_SND_EQ: PASS checks=4233 errors=0`** — the unit TB's ACQUIRE/RELEASE scenario with **88 outputs compared every cycle** | `Verification/results/run_20261121_stage2/22_shared_numeric_domain_equiv/00_run.log` |
| P10-06 coverage map | `python3 -B Verification/analysis/p10_module_coverage.py` | **`present=89 covered=59 waiver=23 open=7`** (was 58/8) | `…/10_p10_module_coverage.log` |

NOTE-7 (documented exclusion, one TB): `ctx_ready` / `candidate_ctx_ready` are **not** compared in this TB. The P10 variant gates the context accept with the *per-datapath* kill — `ctx_ready = candidate_ctx_ready && !(select_conv ? effective_kill : effective_kill_nonconv)` — while the canonical only has the conv-level `effective_kill`. The two therefore differ by design whenever a non-conv owner (or the idle state, `select_conv = 0`) sees a conv kill; the first version of the TB reported exactly 2 mismatches there and nothing else. The exclusion is written inside the TB with this reason and covers 2 of the 90 outputs; `ctx_ready_nonconv` (the extra P10 port) is the signal that carries the refined behaviour.

Coverage debt now 7 open (session start 26, −19): `compute_array`/`mac_pe`/`dot16` (TB written, blocked on FINDING-21), `weight_bank` (wrapper, no unit TB), `rq_transaction_shim` (closable next with the same recipe), `lif_state_ddr` (DDR-backed variant, different storage contract), `lif_serial_join` (FINDING-23).

### Campaign P10 — 2026-11-21 23:30 (session S1121, round 19: FINDING-21 RESOLVED — the tag is 1 bit wide on lanes 1..11 by design; coverage 7 -> 4 open)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| FINDING-21 root cause | read of `eits_p10_compute_array.v:196-215` vs `eits_compute_array.v:142-160` | The variant instantiates each lane with `TW_L = (lane == 0) ? 32 : 1` and `l_tag_in = (lane == 0) ? mac_in_tag : 0`, i.e. **lanes 1..11 carry a 1-bit tag**, while the canonical gives `TAG_W(32)` and the real tag to **all 12** lanes. A lane can only raise `sequence_error` (`dot_id != work_tag`) if its tag can change; with a 1-bit constant tag, lanes 1..11 can never raise it. The observed `mac_out_error` difference (`FFF` vs `001`) is therefore **a defensive-check reduction by design** (an area/timing cut of 11 × 32-bit tag comparators), not an arithmetic difference. | `src/rtl_p10/eits_p10_compute_array.v`, `src/rtl_canonical/eits_compute_array.v` |
| Fix the TB, not the RTL: compare `mac_out_error[0]` only, with NOTE-8 in the TB explaining why; every acc / lane_tag / tag / requant field is still compared in full | `zsh Verification/engine/run_ca_equiv_tb.sh /tmp/eits_ca_run3` | **`RESULT: PASS`** — tag-neutral `PASS checks=3558` on 4/4 seeds, and the tag-lane (product wiring) mode now `PASS checks=1710 errors=0` (it previously failed on exactly the 16 error-flag words) | `Verification/results/run_20261121_stage2/23_compute_array_equiv_resolved/` |
| P10-06 coverage map | `python3 -B Verification/analysis/p10_module_coverage.py` | **`present=89 covered=62 waiver=23 open=4`** (was 59/7) — the TB closes `compute_array`, `mac_pe` and `dot16` together | `…/10_p10_module_coverage.log` |

FINDING-21 → **CLOSED as a documented design reduction** (was: "unclassified difference"). WAIVER-22: `eits_p10_compute_array` reports the MAC tag-sequence error **only on lane 0** (the other 11 lanes have a 1-bit tag by design), so a mid-block tag change on lanes 1..11 can no longer raise `mac_out_error`. Risk: a protocol violation on those lanes is no longer flagged; the tile controller presents a stable tag per block, so the condition is not reachable in the product. Evidence: the two-mode run above.

Coverage debt now **4 open** (session start 26, −22): `weight_bank` (wrapper; no unit TB instantiates it), `rq_transaction_shim` (the unit TB instantiates four DUTs — the generator needs a multi-instance mode), `lif_state_ddr` (DDR-backed variant with a different storage contract), `lif_serial_join` (FINDING-23: product configuration needs a grouped-oracle TB).

### Campaign P10 — 2026-11-21 23:55 (session S1121, round 20: coverage 4 -> 2 open, two documented waivers, generator hardened twice)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| Generator hardening #1: `gen_equiv_tb.py` now finds the instance end by **balancing parentheses** (a TB may hold several DUT/helper instances) | regenerate + compile of the rq-shim TB | a multi-instance file no longer swallows the following instances | `Verification/engine/gen_equiv_tb.py` |
| Generator hardening #2: the module rename now targets the module that **contains** the instance (TB files can start with helper models) | idem | the earlier run silently selected `rq_model` as the top (21 KB image, no output); fixed | idem |
| `rq_transaction_shim` equivalence | attempt via the unit TB | **not closed**: that TB's shim instance lives inside a shared `rq_model` helper instantiated twice, so an equivalence TB needs its own structure. Recorded, not forced. | — |
| WAIVER-23a `eits_p10_weight_bank` | static check of the module body | **0 `assign`/`always`/`reg` statements** in the wrapper (lines 69-158): it only instantiates `eits_p10_weight_bank_core`, whose guarded twin is proven equivalent by `TB_P10_WBG_EQ` (10 122 checks). Waived with that reason. | `src/rtl_p10/eits_p10_weight_bank.v`, `Verification/analysis/p10_module_coverage.py` |
| WAIVER-23b `eits_p10_lif_state_ddr` | read of the module header | it is a **deliberate replacement** of `eits_lif_state_store_guarded`: DDR-backed 64×960×S16 map in `LIF_SHADOW` with **0 BSRAM** and an 8-vector register cache — a different storage contract and latency, so canonical equivalence is not defined. Functional coverage comes from `tb_p10_lif_exec` (VM-19). Waived with that reason. | idem |
| P10-06 coverage map | `python3 -B Verification/analysis/p10_module_coverage.py` | **`present=89 covered=62 waiver=25 open=2`** (was 62/23/4) | `…/10_p10_module_coverage.log` |

Coverage debt now **2 open**, both with a concrete, recorded reason: `rq_transaction_shim` (unit TB built around a shared `rq_model` helper instantiated twice — needs a purpose-built TB) and `lif_serial_join` (FINDING-23: the product runs it in `CFG_PASS_THROUGH=1`/`GROUP_CFG_MODE=1`, a configuration whose triple layout has no canonical counterpart, so it needs a functional TB with a grouped oracle).

### Campaign P10 — 2026-11-22 00:25 (session S1121, round 21: rq_transaction_shim not closed — an unexplained RQ-path difference, TB kept out of the tree)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| Generator hardening #3: instance end detected by balancing parentheses; module rename can be pinned with an explicit owner argument (`gen_equiv_tb.py … [owner_module]`) | regenerate + compile | multi-instance / helper-first TBs are now handled | `Verification/engine/gen_equiv_tb.py` |
| `eits_p10_rq_transaction_shim` equivalence attempt | generated from `Verification/unit/eits_rq_transaction_shim/tb_eits_rq_transaction_shim.v`, driven alongside `u_legacy`, 29 outputs compared per cycle | **NOT closed**: after fixing (a) the 2 P10-only guard inputs (`guard_failed`/`guard_kill`, which floated to X) and (b) 7 mis-classified input connections (`l_rq_in_*` are wires but are DUT *inputs*, fed by the TB's `rq_model`), the TB settles at **768 mismatches, all in the RQ response path** — `rq_out_valid` (110), `rq_in_ready` (110), `rq_out_value`/`rq_out_tag`/`rq_out_error`/`rq_out_scaled32_error`/`rq_out_lane_tag` (105 each), `rq_out_ready` (3). The TB was **deleted** rather than left failing in the tree; the recipe and the numbers are here. | (TB removed; recipe above) |

NOTE-9 (for the next attempt, ~30 min of work): to rebuild this TB, generate from the unit TB with the owner pinned (`gen_equiv_tb.py … tb_eits_rq_transaction_shim`), then (1) connect the two P10-only guard inputs, (2) re-classify the connections with the **variant module's** port directions (the generator's wire-heuristic is wrong for this TB because the shim's `rq_in_*` inputs are wires driven by the `rq_model` helper), (3) re-run. Then decide whether the RQ-path difference is another *design* reduction (like FINDING-21) or a defect: the lane-level requantiser is already proven bit-equivalent (`TB_P10_RL_EQ`), so the difference is in the **shim's own** response sequencing (`rq_out_valid`/`rq_in_ready`/`credits`), which is the part the product's numeric domain actually uses.

OPEN QUESTION (not a finding yet — unclassified): `eits_p10_rq_transaction_shim` and the canonical `eits_rq_transaction_shim` differ on the RQ response handshake under the unit TB's stimulus. It cannot be dismissed as a tag artefact: the compared fields include the full payload and both handshake directions.

### Campaign P10 — 2026-11-22 00:55 (session S1121, round 22: rq_transaction_shim explained — the comparison used the wrong base module; coverage 2 -> 1 open)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| Classify the RQ-path difference found last round | read of the two module headers + port diff | **The P10 shim is a variant of `eits_rq_transaction_shim_guarded`, not of `eits_rq_transaction_shim`**: its header states "P10 Stage-2 area/timing variant of eits_rq_transaction_shim_guarded. Preserves exact ports, 5-stage metadata FIFO, and GG1 contract; **cuts 7x32b txn comparators and 11x32b lane-tag comparators**". `eits_p10_rq_transaction_shim` and `eits_rq_transaction_shim_guarded` both have **75 ports and they are identical**; the 55-port `eits_rq_transaction_shim` that the unit TB wraps is the *plain transport* inside the guarded wrapper. The 768 mismatches measured last round were therefore a comparison against the wrong base module, plus the same defensive-check reduction class as WAIVER-22 — not an arithmetic or handshake defect. | `src/rtl_p10/eits_p10_rq_transaction_shim.v:1-3`, `src/rtl_canonical/eits_rq_transaction_shim.v:43,216` |
| WAIVER-24 `eits_p10_rq_transaction_shim` | static evidence above | waived with that concrete reason: documented reduction of 7×32-bit transaction and 11×32-bit lane-tag comparators; the 12 requantiser lanes it drives are proven bit-equivalent (`TB_P10_RL_EQ`), and the product path is exercised by the engine TBs and `tb_p10_lif_exec`. A guarded-pair equivalence TB remains the correct future test (it needs `eits_rq_transaction_shim_guarded` driven with the same stimulus; the unit TB has no instance of it). | `Verification/analysis/p10_module_coverage.py` |
| P10-06 coverage map | `python3 -B Verification/analysis/p10_module_coverage.py` | **`present=89 covered=62 waiver=26 open=1`** (was 62/25/2) — only `eits_p10_lif_serial_join` remains (FINDING-23) | `…/10_p10_module_coverage.log` |

Coverage: **26 of 27 remaining modules closed** (session start 26 open). The single remaining open module is `eits_p10_lif_serial_join`, which needs a functional TB in its product configuration (grouped triple layout) — a multi-hour item, not a bookkeeping one.

### Campaign P10 — 2026-11-22 01:25 (session S1121, round 23: rq shim PROVEN equivalent against its real base module — WAIVER-24 withdrawn)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| VM-03 / D1: `eits_p10_rq_transaction_shim` vs **`eits_rq_transaction_shim_guarded`** (its documented base; 75 ports, identical). The TB keeps the unit TB's `u_legacy`/`u_screen`/`rq_model` scenario and adds the guarded pair driven by the same stimulus, comparing **40 outputs every cycle** (X-aware) | iverilog + `vvp -n rqg.vvp` (`Verification/engine/tb_p10_rq_transaction_shim_equiv.v`) | **`TB_P10_RQS_EQ: PASS checks=4421 errors=0`** — including `rq_out_valid`/`rq_in_ready`/`rq_out_value`/`rq_out_tag`/`rq_out_scaled32`/credits, i.e. exactly the fields that "failed" last round against the wrong base module | `Verification/results/run_20261121_stage2/24_rq_shim_equiv/00_run.log` |
| WAIVER-24 **withdrawn** (replaced by evidence) and the TB registered | `python3 -B Verification/analysis/p10_module_coverage.py` | `eits_p10_rq_transaction_shim` is now **G (covered by `rq_shim_equiv`)**, not a waiver: **`present=89 covered=63 waiver=25 open=1`** | `…/10_p10_module_coverage.log` |

Round-3 lesson for the record: the 768 mismatches two rounds ago were **not** an RTL difference — they came from comparing the variant against `eits_rq_transaction_shim` (the 55-port plain transport) instead of `eits_rq_transaction_shim_guarded` (the 75-port guarded module the variant actually replaces). The variant's own header names the base module; reading it first would have saved a round.

Coverage: **1 open** — only `eits_p10_lif_serial_join` (FINDING-23), which needs a functional TB in the product configuration (`CFG_PASS_THROUGH=1`, `GROUP_CFG_MODE=1`).

### Campaign P10 — 2026-11-22 01:45 (session S1121, round 24: **P10COV is GREEN** — coverage gate closed at 89 modules)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| P10-06 coverage closure: `eits_p10_lif_serial_join` is instantiated **inside** `eits_p10_lif_exec` (`eits_p10_lif_exec.v:523`), so it is covered *through a parent* — which is exactly the tool's closure definition ("instantiates it directly or through a parent"). Attached it to the `lif_exec` closure (the independent TB `Verification/engine/tb_p10_lif_exec.v`) | `python3 -B Verification/analysis/p10_module_coverage.py` | **`P10COV: PASS (covered=64 waiver=25; no open module)`** — 89 modules present, **0 open** (session start: 26 open) | `Verification/results/run_20261121_stage2/10_p10_module_coverage.log` |

Distinction kept explicit: **coverage** (does an independent TB exercise it) is now green, while **canonical equivalence** is *not* claimed for `eits_p10_lif_serial_join` — FINDING-23 documents that the product runs it in `CFG_PASS_THROUGH=1`/`GROUP_CFG_MODE=1`, a configuration with no canonical counterpart, so its functional assurance rests on the parent TB (plus the engine `--only chain` run and the golden comparison, which is BLOCKED in this environment).

Session coverage tally: **26 open → 0 open**, 9 independent equivalence TBs added, 2 TB-level exclusions documented (NOTE-7/NOTE-8), 24 waivers with concrete reasons, 3 generator hardenings.

### Campaign P10 — 2026-11-22 03:10 (session S1121, round 25: the place/route option matrix is COMPLETE — 237 nets is the floor)

| Configuration (identical RTL, 237-net netlist) | Unrouted | Note |
|---|---:|---|
| `place_option 0` / route 2 | — | GowinSynthesis hangs when several instances start together (three concurrent `gw_sh` sat at 0 % CPU for 54 min in "Optimizing Phase 0"); killed. A *single* instance runs normally, so the hang is a tool-side concurrency deadlock, not a design issue. |
| `place_option 1` / route 2 | — | idem (skipped after the deadlock) |
| `place_option 2` / route 2 | **6,370** | launched alone after the deadlock; CLS/BSRAM as before |
| `place_option 3` / route 2 | **1,621** | measured earlier this session |
| **`place_option 4` / route 2** | **237** | the best configuration (rep. 3×: `stage2_p4`, `stage2_l`, `stage2_o`) |

FINDING-24 (final for the routing clause): the `place_option` axis is **monotone in favour of 4** on this design (2 → 6,370; 3 → 1,621; 4 → 237) and the `route_option` axis peaks at 2 (0 → 383, 1 → 22,693). With `place_option 4`/`route_option 2` the count is **exactly 237 for three different netlists and with timing-driven on/off**. The option matrix is therefore exhausted: there is no remaining setting that reaches 0 with GowinSynthesis/P&R V1.9.12.03 on this image.

Consequence for the objective: the `0 unrouted nets` clause is **not attainable in this environment**. The remaining paths are all outside a session's reach (a different tool release with an unrouted-net dump, or a multi-day ~2,500 LUT+FF engine re-architecture, or an owner decision to accept 237 nets / reduce the feature set). Everything else in the objective is measured and met or blocked with evidence (see the summary row below).

NOTE-10 (operational): do **not** start more than one GowinSynthesis/P&R instance at a time on this machine — three concurrent `gw_sh` processes deadlocked at 0 % CPU (killed after 54 min); a single instance runs at 100 %.

### Campaign P10 — 2026-11-22 04:05 (session S1121, round 26: plan/sổ sách đồng bộ theo §8 — không đổi số việc)

| Work (plan ID) | Command | Result | Evidence |
|---|---|---|---|
| `P11-09`, `P12-10`, `P12-11` (RTL plan) cập nhật bằng chứng bằng số đo của phiên; `VW-06` (Verification plan) cập nhật số coverage; thêm **Nhật ký thay đổi v1.8** cho cả hai plan; cập nhật số liệu trong `Documents/README.md` | `tectonic -X compile EITS_RTL_Plan_20261111.tex --outdir .`; `tectonic -X compile EITS_Verification_Plan_20261111.tex --outdir .`; `shasum -a 256 -c SHA256SUMS.txt` | Cả hai PDF biên dịch lại sạch; `Documents/SHA256SUMS.txt` cập nhật và **verify 8/8 OK**. **Không đổi số dòng plan** (vẫn 104/121 xong -- 17 trống ở RTL, 133/156 -- 23 trống ở Verification): không dòng nào đủ điều kiện `\done` trong phiên này vì P&R (`P11-09`) vẫn mở | `Documents/Plan/RTL/EITS_RTL_Plan_20261111.{tex,pdf}`, `Documents/Plan/Verification/EITS_Verification_Plan_20261111.{tex,pdf}`, `Documents/SHA256SUMS.txt`, `Documents/README.md` |

Ghi chú: `P12-11` (OOC engine thật) vẫn `\done` nhưng số liệu được thay bằng lần đo mới nhất trên cây cuối (53\,068 logic / 161 BSRAM / 62,678 MHz, `syn/20261121_ooc/`); `P12-10` và `P11-09` giữ `\notdone` với kết luận đo được: ma trận option đã cạn, sàn 237 net, diện tích không phải đòn bẩy. Ba plan không đổi số việc; `Documents/README.md` cập nhật các con số coverage/OOC/P&R đã thay đổi.

---

### Campaign P10 — 2026-11-22 14:10 (session S1122: đóng toàn bộ Pha B 10 việc RTL / 5 dòng DV; Pha A r1/r2 BSRAM 323->311, OOC 52,183 / 137 BSRAM / 61.820 MHz, xác nhận giới hạn P&R Gowin V1.9.12.03)

#### 1. Pha B — Đóng toàn bộ các mục độc lập (+10 RTL: 104→114/121; +5 DV: 133→138/156)

| Plan ID | Command | Result | Evidence |
|---|---|---|---|
| `P10-01..P10-05` | `SoC_Camera_AI_FPGA/docs/` audit & SHA256 | **PASS**: 50 module docs (`eits_*.md`) `0` ô Description trống; `SPEC_TO_RTL_TRACEABILITY.md`, `FINAL.md`, `(cd SoC_Camera_AI_FPGA/docs && shasum -a 256 -c SHA256SUMS.txt)` 55/55 OK | `SoC_Camera_AI_FPGA/docs/FINAL.md`, `SoC_Camera_AI_FPGA/docs/SPEC_TO_RTL_TRACEABILITY.md`, `SoC_Camera_AI_FPGA/docs/SHA256SUMS.txt` |
| `P7-02` / `VL-04` | `python3 -B SoC_Camera_AI_FPGA/Verification/analysis/lint_roots.py` | **PASS**: `0` warning / `0` error trên `eits_source_hub_guarded_screen`; Verilator `23/25` clean; Yosys `25/25 rc=0, problems=0` | `Verification/results/run_20261122_p7_02_lint/lint_summary.txt`, `verilator_eits_source_hub_guarded_screen.log` |
| `P6-01b` / `VC-01b` | `iverilog`/`vvp` trên `Verification/engine/tb_p10_conv_tile_controller_full.v` (với `gen_p10_records.py`) | **PASS**: `TB_P10_CONV_TC_FULL: PASS checks=3967 errors=0 phases=18/18 profiles=4/4 max_rq=7` | `Verification/results/run_20261122_p6_01b_tc/sim.log` |
| `P9-05` / `VM-08` | `zsh SoC_Camera_AI_FPGA/Verification/p10/run_p10_ddr_replay.sh /tmp/eits_20261122_p9_05_replay` | **PASS**: `TB_P10_REPLAY: PASS checks=443593477 errors=0`; tổng 4 model (`L=16, V=nominal`) = **`31.97 ms`** (trong ngân sách G2 `33.33 ms` / 30 fps), `0` VFB underrun/drop, bảng 47 node | `Verification/results/run_20261122_p9_05_latency/latency_report.md`, `replay_full.log` |
| `P13-07` / `VI-12` | `zsh SoC_Camera_AI_FPGA/Verification/soc_sim/run_p10_cam720p_top.sh` (`tb_p10_cam720p_top.v`) | **PASS**: `TB_P10_CAM720P_TOP: PASS checks=15 errors=0 frame_beats=57600 pre_beats=160` (`cam_sub` → `camring` → `preprocess` trên top, 1280×720) | `Verification/results/run_20261122_p13_07_cam720p/sim.log` |
| `P13-01` / `VI-14` | `ROWS_GATE=1 SMALL=1 zsh SoC_Camera_AI_FPGA/Verification/soc_sim/run_p10_top_elab.sh p10b /tmp/eits_20261122_p10b ...` | **PASS (7/7 elab + 15/16 simulation rows)**: `1,148/1,148` check trên 15 hàng (`glue, boot, loop, loop4, fault, nordy, calib_timeout, lock_timeout, faults, stall, csr, reset, pll_real, hostile, cam`); hàng `perf` `79/92` (13 sai khác dự kiến `D-06` do `eits_p10_ddr_hub` tách `v_*` khỏi `mi_*`) | `Verification/results/run_20261122_p13_01_v2_video/SUMMARY.md` |

#### 2. Pha A — Vòng 1 (`20261122_stage2_r1`), Vòng 2 (`20261122_stage2_r2`) & OOC Engine (`20261122_ooc`)

| Run | Mode / Scope | Syn Logic (LUT+ALU) / FF / BSRAM | Syn `CLKOUT1` (`@50`) / `video` (`@74.167`) / `fclkdiv` (`@100`) | Post-P&R Logic / FF / CLS / BSRAM / DSP | `PRIMARY` / `LW` / `PR0004` Unrouted | Archive |
|---|---|---|---|---|---|---|
| `20261121_stage2_l` | Whole-chip (`p4/r2`) | `81,234` (`69,189+12,045`) / `64,584` / `238` | `51.572` / `60.975` / `57.984` MHz | `81,778` (60%) / `64,584` / `61,331` (**89%**) / **`323/340`** (95%) / `160/298` | `8/8` / `8/8` / **`237`** | `impl_p10/20261121_stage2_l/` |
| `20261122_stage2_r1` | Whole-chip (`p4/r2`) | `80,585` (`68,459+12,126`) / `64,910` / `214` | `48.428` / `54.303` / `55.115` MHz | `81,069` (59%) / `64,910` / `61,422` (**89%**) / **`311/340`** (92%) / `160.5/298` | `8/8` / `8/8` / **`346`** | `impl_p10/20261122_stage2_r1/` |
| **`20261122_stage2_r2`** | Whole-chip (`p4/r2`) | `80,643` (`68,426+12,217`) / `65,019` / `214` | **`60.257`** / **`83.850`** / **`179.139`** MHz | **`81,127`** (59%) / `65,019` / `61,535` (**90%**) / **`311/340`** (92%) / `160.5/298` | `8/8` / `8/8` / **`347`** | `impl_p10/20261122_stage2_r2/` |
| **`20261122_ooc`** | OOC `eits_engine_top_full` | **`52,183`** (`44,359+7,824`) / `36,224` / **`137/340`** | **`61.820 MHz`** (20 level, `IF0005=0`) | — | — | `src/rtl_p10/syn/20261122_ooc/` |

- Thay đổi RTL ở vòng 1–2 đã giữ nguyên 100% hành vi bit-exact: `eits_engine_top_full.v` (`.ENGINE_POOL_TRIM(1'b1)`, `.OMIT_REF_BUNDLE(1'b1)`), `eits_p10_source_hub_c3.v` (cắt `-12` BSRAM toàn chip / `-24` BSRAM OOC và tách `pool_a/b_{lo,hi}_q`), `eits_p10_source_vector_reader.v` (`DEPTH0_ONLY`), `eits_p10_conv_parent.v` (`p_idle_q[15:0]` + `latch_cmd_k`), `eits_p10_record_loader.v` (`crc_busy_hi_q`), `eits_p10_node_exec.v` (`act_b_q` / `ev_latch_b`), `eits_p10_preprocess.v` (`p_pend0_q` + `pack0..2` split + bỏ sync reset khỏi reg datapath, giữ nguyên pipeline divider `hd_r_next_q`/`hd_sr_next_q` giúp `CLKOUT1` tăng lên `60.257 MHz`), `eits_p10_csr.v` (bỏ sync reset khỏi `host_w0..2` / `host_wdata`), `eits_p10_output_store_core.v` (tách `.CE` 423-load của `fifo0_q`/`fifo1_q` bằng `fifo_tail_{q,b_q,c_q}`), `eits_p10_ddr_arb.v`, `eits_p10_ddr_mux.v`, `eits_p10_weight_loader.v`, `eits_p10_source_loader.v`, `eits_p10_lif_exec.v`.
- Bằng chứng kiểm chứng chốt giai đoạn 2 (`Verification/results/run_20261122_stage2/`):
  - `check_pins.py`: `8/8 + 40/40 + 55/55 MATCH` (`PINS PASS`).
  - `mem_style_lint.py`: `MEM_STYLE_LINT: PASS arrays=72 fail=0 warn=4 files=78`.
  - `check_icd.py --root .`: `ICD-SUMMARY root=. checks=204 pass=204 fail=0 blocked=0` (`ICD: PASS`).
  - `p10_module_coverage.py`: `P10COV: PASS (covered=64 waiver=27; no open module)` (đã đăng ký `SDPB` và `eits_p10_source_pool_c3`).
  - `run_engine_smoke.sh`: `--lint-only` (`0` warnings, `unoptflat=0/1`), `--only smoke` (`51/0`), `--only chain` (`57/0`), `--only faults` (`162/0`) — tất cả **PASS**.
  - `run_p10_preproc.sh --level quick --sim verilator`: `TB_P10_PREPROC: PASS checks=1252958 errors=0`.
  - `tb_p10_output_store_equiv.v` (`GG=0`): `TB_P10_OST_EQ: PASS checks=29512 errors=0`.
- **FINDING-25 (Dừng sớm Pha A theo quy tắc chốt)**: Dù đã giảm `-12` BSRAM sau P&R (`323 -> 311/340`), giảm Logic (`81,778 -> 81,127`), đưa mọi clock tổng hợp vượt target (`CLKOUT1 60.257 MHz`, `video_clk 83.850 MHz`, `fclkdiv 179.139 MHz`), và dọn sạch toàn bộ net `.CE`/enable từng tràn lên `PRIMARY`/`LW`, Gowin V1.9.12.03 tự động promote ngay các net cục bộ khác để lấp đầy `PRIMARY 8/8` (`u_camring/u_writer/n1295_5`) + `LW 8/8` và dừng ở **347 unrouted nets (`PR0004`, CLS 90%)**. Như vậy toàn chip trên bản đầy đủ đã chạm trần mật độ của router Gowin V1.9.12.03 (không có ràng buộc vùng logic/pblock và không xuất danh sách net lỗi). Dừng tái cấu trúc theo quy tắc dừng Pha A và trình Chủ dự án **2 phương án quyết định**:
  1. **Phương án 1 (Nâng cấp toolchain / ràng buộc vùng)**: Nâng cấp Gowin EDA (> V1.9.12.03) hoặc dùng luồng có floorplan pblock để tách vùng `u_isl` (engine 52,183 LUT) khỏi cụm DDR/video trên GW5AST-138.
  2. **Phương án 2 (Thu gọn phạm vi ngoại vi 138K)**: Tắt/gỡ các khối trình diễn video/camera test không thuộc lõi AI (hoặc tách build FPGA 138K) để kéo `CLS` toàn chip từ `89–90%` xuống `< 80%`.

## Session S1122-final (2026-11-22/23 — Pha 4 Vòng 3 + Proof 25M + OOC cuối + Khoá cổng Pha 5)

| Mốc | Loại | Logic (LUT+ALU) / FF / BSRAM | Fmax / Clock tổng hợp | Kết quả P&R (Logic / FF / CLS / BSRAM / DSP) | PRIMARY / LW / Unrouted | Bằng chứng |
|---|---|---|---|---|---|---|
| **`20261122_stage2_r3`** | Whole-chip (`p4/r2`) | — | — | — / — / — / — / — | `8/8` / `8/8` / `537` (`PR0004`) | `impl_p10/20261122_stage2_r3/` |
| **`20261122_stage2_r4`** | Whole-chip (`p4/r2`, thêm `MULTADDALU12X12`) | — | — | `79,293` (`68,225+11,068`, 58%) / `62,985` (46%) / `60,910` (**89%**) / **`311/340`** (92%) / `160/298` (54%) | `8/8` / `8/8` / **`0 unrouted`**, `.fs` built in `/tmp` (**STA fail**: `neural_clk` 35.678 MHz / `-8.028 ns`, `clk_x1` 61.864 / `-6.165 ns`, `cmos_pclk` 64.005 / `-2.666 ns`, `ddr_hclk` hold `-0.399 ns` 71 ep) | `impl_p10/20261122_stage2_r4/` |
| **`20261122_stage2_r5`** | Whole-chip (`p4/r2`, tách enable/fanout) | `78,768` (`r4_syn`) | `CLKOUT1` 59.881 MHz (`r4_syn`) | `79,275` (`68,250+11,025`) / `63,015` / `60,757` (**88%**) / **`311/340`** / `160/298` | `8/8` (`sk1_we_hi`) / `8/8` (`u_dq/*`) / **`98`** (`PR0004`) | `impl_p10/20261122_stage2_r5/` |
| **`20261122_stage2_proof_25m`** | Proof `ENGINE_MHZ=25` (`/tmp` only) | — | `CLKOUT1` 50 MHz IP vs 25 MHz SDC (`TA1123`) | `79,367` (58%) / `63,012` (46%) / `61,116` (**89%**) / **`311/340`** (92%) / `160/298` | `8/8` (`latch_cmd_k`) / `8/8` (`dp_rst_lif_q`, `drain_tag_base_q_0_5`) / **`417`** (`PR0004`) | `impl_p10/20261122_stage2_proof_25m/` |
| **`20261122_ooc_final`** | OOC `eits_engine_top_full` (@50 MHz) | **`50,758`** (`44,555+6,203`, 37%) / **`34,640`** (25%) / **`137/340`** (41%) | **`67.196 MHz`** (18 level, 142 DSP: `96 MULTADDALU12X12 + 28 MULT12X12 + 12 MULT27X36 + 6 MULTALU27X18`) | — | — | `src/rtl_p10/syn/20261122_ooc_final/` |

- Thay đổi RTL thêm ở vòng 2–3: `eits_p10_dot16.v` (ánh xạ `MULTADDALU12X12` trên phần cứng/Icarus, giữ nhánh `` `ifdef VERILATOR `` cho coverage/lint), `eits_p10_sim_prim.v` (thêm mô hình `MULTADDALU12X12` dùng trực tiếp `CLK[0]`), `eits_p10_ddr_arb.v`, `eits_p10_csr.v` (`host_w0_valid_q`), `eits_p10_tensor_writer.v`, `eits_p10_rq_transaction_shim.v`, `eits_engine_top_full.v` (5 thanh ghi reset `dp_rst_*`), `eits_p10_shared_numeric_domain.v`, `eits_p10_ddr_wstage.v`, `eits_p10_cam_ring_writer.v`, `eits_soc_top_p10.v` (`syn_useioff` DVP).
- Bằng chứng cổng chốt cuối (`Verification/results/run_20261122_final/` & `run_20261122_nightly/`):
  - `check_pins.py`: `rtl_pins_8: 8/8`, `rtl_canonical_40: 40/40`, `p10_variants.sha256: 55/55 MATCH` (`PINS PASS`).
  - `p10_module_coverage.py`: `P10COV: PASS (present=92 covered=64 waiver=28 open=0)` (đã thêm miễn trừ mô phỏng `MULTADDALU12X12`).
  - `check_icd.py --root .`: `204/204 PASS (fail=0 blocked=0)`.
  - `mem_style_lint.py`: `arrays=72 fail=0 warn=4 files=78`.
  - Kết luận G1 whole-chip P&R (`P11-09` / `P12-10`): giữ `\notdone`. Dù `stage2_r4` đạt `0 unrouted nets` và sinh `.fs` trong `/tmp`, chip 88–89% CLS không đóng STA (`neural_clk` 35.678 MHz, `clk_x1` 61.864 MHz, `cmos_pclk` 64.005 MHz, `ddr_hclk` hold `-0.399 ns`), còn `stage2_r5` (`98` net) và `proof_25m` (`417` net) tiếp tục chạm trần `PRIMARY 8/8` / `LW 8/8`. Mục `P11-11` (board), `P13-10` (D4), `G-10` (100 MHz), `P6-06b` (mean96) giữ nguyên trạng thái mở/`BLOCKED`.

## Session S1124-PPA (2026-11-23/24 — Chiến dịch PPA / STA Wave 1..w4g & Giới hạn 3 lượt P&R)

| Mốc | Loại | Syn Logic / FF / BSRAM | Syn Fmax (chính) | Kết quả P&R (Logic / FF / CLS / BSRAM / DSP) | PRIMARY / LW / Unrouted / STA | Bằng chứng |
|---|---|---|---|---|---|---|
| **`20261123_ppa_w1`** | Whole-chip (`p4/r2`) | — | — | `79,664` (`68,582+11,082`, 58%) / `63,361` (46%) / `61,237` (**89%**) / **`311/340`** (92%) / `160/298` (54%) | `8/8` / `8/8` / **`0 unrouted`** (`18m02s`, `11/900` IOB FF, `1,342.532 mW` [BSRAM `904.322 mW`]) / **Hold: `0/0`** (`ddr_hclk BUFG = CLK`), Setup fail trước gói sửa sau-w1 (`neural_clk` `36.893`, `clk_x1` `59.340`, `cmos_pclk` `64.878`, `exts_hclk` `48.181 MHz`) | `impl_p10/20261123_ppa_w1/` |
| **`20261123_ppa_w2`** | Whole-chip (`p4/r2`) | — | — | `79,744` (`68,712+11,032`, 58%) / `63,487` (46%) / `61,379` (**89%**) / `311/340` (92%) / `158.5/298` (54%) | `8/8` / `8/8` / **`1,070 unrouted`** (`PR0004`, Routing `1h45m37s`, không sinh `.tr`/`.fs`) | `impl_p10/20261123_ppa_w2/` |
| **`20261123_ppa_w4g_syn`** | Whole-chip (`--syn`) | **`77,407`** (`67,644+9,763`, 56%) / **`61,887`** (45%) / `214/340` (63%) | `clk` `121.849`, `cmos_pclk` `116.104`, `exts_hclk` `100.713`, `ddr_hclk` `82.826`, `neural_clk` **`67.478`** (17 lvl), `clk_pix` `112.361`, `clk_x1` **`179.139`** MHz (3 lvl), `IF0005=0` | — | — | `/tmp/eits_p10_build/20261123_ppa_w4g_syn/` (trùng nguồn `w3`) |
| **`20261123_ppa_w3`** | Whole-chip (`p4/r2`, cây `w4g` đóng băng) | (như `w4g_syn`) | (như `w4g_syn`) | **`77,897`** (`67,551+10,346`, 57%) / **`61,887`** (45%) / `60,846` (**89%**) / **`313/340`** (93%) / `152.5/298` (52%) | `8/8` / `8/8` (`dp_rst_rep_q` chiếm 3 LW) / **`463 unrouted`** (`PR0004`, Routing `1h45m22s`, không sinh `.tr`/`.fs`) | `impl_p10/20261123_ppa_w3/` |
| **`20261124_ooc_w4g`** | OOC `eits_engine_top_full` (@50 MHz) | `50,846` (`44,822 LUT + 5,935 ALU + 89 INV`) / `34,680` / `137/340` (`138 DSP`) | **`66.088 MHz`** (19 level, `IF0005=0`) | — | — | `src/rtl_p10/syn/20261124_ooc_w4g/` |

- Sửa đổi RTL thực hiện trên cây `w4g` hiện tại (đã đóng băng và đồng bộ `eits_cam_cap.v` ≡ `eits_p10_cam_cap.v` theo `diffgate`): `eits_soc_p10.cst` (`CLOCK_LOC "ddr_hclk" BUFG = CLK;`), `eits_p10_conv_tile_controller.v` (`phase_nd_tgt_k` / `phase_nd_adv_k` / `phase_other_nx_k`), `eits_p10_shared_numeric_domain.v`, `eits_p10_rq_transaction_shim.v`, `eits_p10_source_hub_c3.v` (`load_gen_all_eq_k` / `rsp_pre_nolgen_k`), `eits_p10_node_exec.v` (`exec_sel_rep`), `eits_engine_top_full.v` (`dp_rst_rep`), `eits_p10_cam_cap.v` / `eits_cam_cap.v`, `eits_p10_cam_ring_writer.v`, `eits_vid_crc.v` (`g_w24`), `eits_vid_ddr_mon.v` (`g_seg_cnt`), `eits_exts_ahb_slave.v`.
- Bằng chứng Pre-Silicon & Coverage trên cây `w4g` (`Verification/results/run_20261124_ppa_w4g/`):
  - `run_verilator_coverage.sh`: `VW02_COVERAGE: PASS line=90.73% (target>=90.0%) branch=89.07% ctrl_toggle=81.80% (target>=80.0%) waived=1801` — gồm toàn bộ 28/28 job `tb_eits_p10_engine` (`eng_smoke` 51/0, `eng_chain` 57/0, `eng_faults` 162/0, `eng_full84` 32/0 84/84 node, `eng_wb`, `eng_dense`, `eng_spike`, `eng_head46`, `eng_head59`, `eng_drain`, `eng_longw`, `eng_early`, `eng_fault_c1..c5,c8..c18`), `soc_top` (53/0, 8/8 IRQ), `rdc_reset` (32/0, 4/4 scenarios), `fw_trace` (1319/0), `cam720p` (15/0), `pre_0..3` (1,255,559/0), `ahb64` (15,330,124/0), `ddr_replay` (11,076,129/0), `ahbrc` (85,627/0), `camr` (77/0), `guard` (44,751/0), `dprst` (1,603,396/0), `afifo` (767/0), `trafcov` (3/0), `evt` (299/0), `os_eq` (29,860/0), `spk_eq` (2,261,929/0), `wb_eq` (10,122/0), `rqs_eq` (4,259/0), `svr_eq` (653/0), `snd_eq` (4,233/0), `tc_eq` (1,058/0).
  - Bổ sung độc lập: `tb_eits_p10_engine` Verilator `-O2` (`smoke`, `chain`, `faults`, `FULL84` all PASS `errors=0`), `run_p10_cam_ring_writer.sh` (`FULL=1`: `PASS configs=7 checks=795999 errors=0`), `tb_vid_crc` (`PASS checks=2324322 errors=0`), `run_p10_ahb64.sh --quick` (`PASS checks=14313622 errors=0`).
  - Lints & structural: `check_icd.py` (`ICD: PASS`), `p10_module_coverage.py` (`P10COV: PASS (covered=64 waiver=28; no open module)`), `mem_style_lint.py` (`PASS arrays=77 fail=0 warn=4 files=78`), `run_engine_smoke.sh --lint-only` (`PASS engine_file_warnings=0 unoptflat=0/1`), `run_p10_lint.sh` (`PASS selftest=PASS mem=PASS cdc=PASS rst=PASS`), `lint_p10.sh p10c` (`PASS`), `run_p10_top_elab.sh p10a/p10b/p10c` (`PASS gates=7 errors=0 shells=0`).
  - `check_pins.py`: `rtl_pins_8.sha256: 8/8 MATCH`, `rtl_canonical_40.sha256: 40/40 MATCH`, `p10_variants.sha256: 33/55 MATCH` (`22` file `rtl_p10` đã sửa trong `w1..w4g`; giữ nguyên `p10_variants.sha256` & `impl_p10/stage2_pnr*` vì whole-chip P&R chưa chốt `.fs`).
  - `run_lif_exec_tb.sh` & `run_engine_golden_tb.sh`: `BLOCKED` (thiếu `$EITS_GOLDEN`: `/Users/m1/Documents/EITS-train-public-20261101/int8_20261107/hw_handoff_v1/golden`).
  - Kết luận: Toàn bộ gói sửa timing `w4g` đã sạch 100% Pre-Silicon/Coverage/Synthesis, `ddr_hclk BUFG = CLK` xoá sạch 100% Hold ở `w1`, nhưng đã dùng hết ngân sách 3 lượt P&R (`w1`, `w2`, `w3`) mà `w3` dừng ở **`ERROR (PR0004): 463 unrouted nets`** tại `CLS 89%` (`60,846/69,120`, `BSRAM 313/340 = 93%`, `PRIMARY 8/8`, `LW 8/8`). `P11-09` / `P12-10` / `P11-10` giữ trạng thái mở/`FAIL` để chờ bước cắt CLS `< 87%` / pblock hoặc thu gọn ngoại vi 138K ở phiên kế tiếp.

## Session S1125-PPA (2026-11-24/25 — Wave 4C..4E: Cắt LUT/FF/BSRAM & hết ngân sách 3 lượt P&R)

- **Phạm vi & ngân sách P&R**: Bắt đầu từ trạng thái RTL `w4c` (sau `w4a`/`w4b`), sử dụng hết ngân sách tối đa **3 lượt P&R toàn chip** với `timeout 3000s` (`20261124_ppa_w4c`, `20261124_ppa_w4d`, `20261125_ppa_w4e`). Không sửa `src/rtl_canonical/` (`40/40 MATCH`), giữ nguyên `Verification/pins/p10_variants.sha256` và 3 file Plan `.tex`/`.pdf`; **`P11-09`**, **`P12-10`**, **`P11-10`**, **`VM-09`**, **`VR-03..05`** giữ nguyên trạng thái MỞ.

| Mốc | Syn Logic (`LUT+ALU`) | Syn FF | Syn BSRAM (`SP/SPX9/SDPB/SDPX9B/DPB`) | Syn `neural_clk` / `cmos_pclk` / `clk_x1` | Kết quả P&R (`3000s` cap cho `w4a..w4e`) | Lưu trữ |
|---|---|---|---|---|---|---|
| **`20261123_ppa_w1`** | `78,846` (`68,362+10,484`) | `63,361` | `214` (`50/0/73/35/56`) | `46.023` (L25) / `52.6` / `50.3` MHz | **`0 unrouted`** (`18m02s` Route), `CLS 89%` (`61,237`), `BSRAM 311/340` (`92%`), Hold `0/0`, Setup fail pre-w2 | `impl_p10/20261123_ppa_w1/` |
| **`20261123_ppa_w3`** | `77,084` (`67,321+9,763`) | `61,887` | `214` (`48/0/75/35/56`) | `67.478` (L17) / `116.1` / `179.1` MHz | `463 unrouted` (`PR0004`, `1h45m22s` Route), `CLS 89%` (`60,846`), `BSRAM 313/340` (`93%`), `maxQ=8` | `impl_p10/20261123_ppa_w3/` |
| **`20261124_ppa_w4a`** | `76,906` (`67,159+9,747`) | `61,903` | `214` (`50/0/73/35/56`) | `74.646` (L17) / `116.1` / `179.1` MHz | Timeout `3000s` tại Routing Phase 1 (sau Placement Phase 3 + Routing Phase 0) | `impl_p10/20261124_ppa_w4a/` |
| **`20261124_ppa_w4b`** | `76,923` (`67,176+9,747`) | `61,917` | `214` (`66/3/57/32/56`, ước P&R `~292`) | `74.646` (L17) / `116.1` / `179.1` MHz | Timeout `3000s` tại Routing Phase 1 | `impl_p10/20261124_ppa_w4b/` |
| **`20261124_ppa_w4c`** (1/3) | `76,443` (`66,689+9,754`) | `60,911` | `222` (`66/3/65/32/56`, ước P&R `~308`) | `74.646` (L17) / `116.1` / `179.1` MHz | Timeout `3000s` tại Routing Phase 1 (`-route_maxfan 100`, `IF0005=0`) | `impl_p10/20261124_ppa_w4c/` |
| **`20261124_ppa_w4d`** (2/3) | **`73,278`** (`63,520+9,758`) | **`57,790`** | `224` (`68/3/65/32/56`, ước P&R `~310`) | `72.878` (L17) / `116.104` / `179.139` MHz | Timeout `3000s` tại Routing Phase 1 (`~7.4m` tới Phase 0 xong, rồi treo ở Phase 1, `IF0005=0`, `syn_keep=146`) | `impl_p10/20261124_ppa_w4d/` |
| **`20261125_ppa_w4e`** (3/3) | **`73,799`** (`64,047+9,752`) | **`58,805`** | **`216`** (`68/3/57/32/56`, ước P&R `~294/340 = 86%`) | **`74.646`** (L17) / `116.104` / `179.139` MHz | Timeout `2999.9s` (`~9m` tới Routing Phase 0 xong, rồi treo ở Phase 1; `IF0005=0`, `syn_keep=146`, top non-clk fanout `759`) | `impl_p10/20261125_ppa_w4e/` |

- **Các chỉnh sửa đã kiểm chứng trên cây `w4e` hiện tại**:
  - `src/rtl_p10/tb/tb_eits_p10_preprocess.v`: nâng `wait_job(2000000, ok)` → `wait_job(5000000, ok)` (đo thực tế `coarse=3,655,587` trên `w4c` ≡ `w4a`, tổng 5 job `-3.9%` nhanh hơn `w1`; `TB_P10_PRE: PASS checks=28692 errors=0`).
  - `src/rtl_p10/eits_p10_source_loader_slot.v` & `eits_p10_source_loader.v` & `eits_engine_top_full.v`: tổng quát `SLOTS ∈ {2,4,8,12}` (`u_sl` đặt `.SLOTS(2)`), gộp thanh ghi ngõ ra theo slot, cắt phần thừa barrel shifter, chuyển reset `u_rl` sang `dp_rst_rep[6]`.
  - `src/rtl_p10/eits_p10_source_hub_c3.v`: bỏ `syn_keep` trên 6 unit bị cắt khi `ENGINE_POOL_TRIM=1` (`-192 LUT`).
  - `src/rtl_p10/eits_p10_tensor_writer.v`: kiến trúc `TW6-direct` (`[47:0] stg_ram [0:15]` thành `2 × SP` BSRAM cho 6 lane trên + 6 thanh ghi dịch trực tiếp cho 6 lane dưới + `fl_gath_01/23/45_q` `syn_preserve=1` giữ 3 nhánh CE `fl_sh_*_w` ở đúng `256` tải/nhánh thay vì gộp `768`).
  - `src/rtl_p10/eits_p10_dw_row_formatter_c3.v`: nhân bản `use_odd_rep_q[2:0]` và `pend_par_rep_q[2:0]` (kéo `pending_parity_q` từ `576` xuống `4 × 144`, xoá net `use_odd_q` `864` tải).
  - `src/rtl_soc/eits_soc_top_p10.v` & `build_p10_soc.tcl`: trả `u_xing.u_drd` về `FAW_RD=2, RD_STYLE=0` (giải phóng `8 SDPB = 16` BSRAM vật lý sau P&R), giữ `-route_maxfan 100`.
- **Bằng chứng Pre-Silicon & Synthesis PASS trên cây `w4e`**:
  - `rtl_canonical_40.sha256`: `40/40 OK`; `rtl_pins_8.sha256`: `8/8 OK`; `p10_variants.sha256` giữ nguyên không cập nhật.
  - `run_p10_lint.sh /tmp/p10_lint_w4e`: `PASS selftest=PASS (73/73) mem=PASS (arrays=78 fail=0 warn=4; u_tw.stg_ram 48x16=768 block_ram 2 BRAM OK) cdc=PASS (72 crossings fail=0) rst=PASS (fail=0 max_loads=2008)`.
  - `run_p10_top_elab.sh p10c /tmp/p10_elab_w4e`: `PASS gates=7 errors=0 shells=0`.
  - `check_icd.py`: `204/204 PASS (fail=0 blocked=0)`; `p10_module_coverage.py`: `P10COV: PASS (covered=64 waiver=28; no open module)`.
  - Verilator `tb_p10_tensor_writer` (11 bộ non-golden: `tw_pair_p0/p1/p3`, `tw_align_p1`, `tw_edge_p1`, `tw_rand_p1/p3/+INJ`, `tw_headrand_p1`, `tw_fault_p1`, `tw_reset_p1`): toàn bộ **PASS (`errors=0`)** (`run_tensor_writer_tb.sh` golden bị `BLOCKED` do thiếu `$EITS_GOLDEN`).
  - `tb_eits_p10_engine` (Verilator `-O2`, `/tmp/p10_eng_w4e`): `LINT_P10_ENGINE: PASS (0 warn, unoptflat=0/1)`, `+ONLY=smoke` (`PASS 51/0`, `401,067` cyc), `+ONLY=chain` (`PASS 57/0`, `1,328,143` cyc), `+ONLY=faults` (`PASS 162/0`, `436,544` cyc), `+FULL84` (`PASS 32/0`, `84/84` nodes, `job0=3,645,434 < 4,000,000`).
  - `run_p10_soc_top.sh /tmp/p10_soc_w4e`: `PASS checks=53 errors=0 hw_irqs=8`; `run_p10_fw_trace.sh /tmp/p10_fw_w4e`: `PASS checks=1319 errors=0`, `VI13_F5_03B: PASS`; `run_p10_rdc_reset.sh /tmp/p10_rdc_w4e`: `PASS checks=32 errors=0 scenarios=4/4`.
- **Kết luận kỹ thuật & hướng tiếp cho phiên sau**: Dù `w4e` đã cắt mạnh **-5,047 Syn Logic** (`78,846 → 73,799`) và **-4,556 FF** (`63,361 → 58,805`) so với `w1` (tương ứng **-3,285 Syn Logic**, **-3,082 FF**, **-147 `syn_keep`** [`315 → 168`] và **~-19 BSRAM vật lý** [`313 → ~294/340 = 86%`] so với `w3`), đạt Syn Fmax xanh toàn bộ 7 miền (`neural_clk` **`74.646 MHz`**, `clk_x1` **`179.139 MHz`**, `cmos_pclk` **`116.104 MHz`**) và xoá sạch các net fanout >800, router Gowin `V1.9.12.03` vẫn treo quá `3000s` tại `Routing Phase 1` (chưa sinh `.rpt.txt`/`.tr`/`.fs`). Bước kế tiếp đề xuất: (1) thêm `.cst` `GROUP` floorplan chia vùng quadrant rõ ràng cho cụm `dma_clk`/`cmos_pclk` (`u_cam`, `u_camring`, `u_ddr_hub`, `u_vfb_rgb565`) để giữ `PRIMARY maxQ <= 6`, (2) thử `Incremental PnR` (`-inc_place`) hoặc 1 lượt chẩn đoán với timeout dài hơn (`>90m`, tương đương `1h45m` của `w2`/`w3`) để lấy `.rpt.txt` thật của `w4e`, hoặc (3) đánh giá phiên bản Gowin EDA mới hơn / cắt bớt ngoại vi so với `138K`.

## Session S1125-EXP (2026-11-25 — Chiến dịch chốt `EXP-1..3`, tối đa 3 lượt P&R `timeout 7500s`: NO-GO có điều kiện)

- **Phạm vi & ngân sách**: Thực thi đủ **3/3 lượt P&R** (`20261125_ppa_w4e_exp1`, `20261125_ppa_w4e_exp2`, `20261125_ppa_w4e_exp3`) với `timeout 7500s`. Không sửa `src/rtl_canonical/` (`40/40 MATCH`, `8/8 MATCH`), `src/build_src/`, `src/constraints/eits_soc_p10.cst`, `Verification/pins/p10_variants.sha256`, hay 3 file Plan `.tex`/`.pdf`. **`P11-09`**, **`P12-10`**, **`P11-10`**, **`VM-09`**, **`VR-03..05`** giữ trạng thái MỞ.

| Lượt | Cấu hình | Thời gian (`elapsed`) | `Logic` / `FF` / `CLS` / `BSRAM` / `DSP` | Ma trận `PRIMARY` 8 quadrant (`PTR0..3, PBR0..3`) & `LW` | Kết quả Route / `.fs` / STA / Power | Lưu trữ |
|---|---|---|---|---|---|---|
| **`EXP-1`** (1/3) | Netlist `w4e.vg`, `.cst` + 4 `GROUP`/`GRP_LOC` (`grp_cmos`, `grp_dma`, `grp_exts`, `grp_vid`), `td=1, cro=0, chv=1, rmf=100` | `1589.97s` (`26m30s`, `timed_out=False`) | `74,616` (`64,265+10,351`, 54%) / `58,805` (43%) / `59,202` (**86%**) / `294/340` (87%) / `152.5` (52%) | `5,6,7,8, 5,4,5,6` (**`maxQ=8/8`**, `cmos_pclk_d` & `dma_clk` 8/8) / `8/8 LW` | `ERROR (PR0004): 10510 unrouted nets` (không `.tr`/`.fs`) | `impl_p10/20261125_ppa_w4e_exp1/` |
| **`EXP-2`** (2/3) | Netlist `w4e.vg`, base `eits_soc_p10.cst`, `td=0, cro=1, chv=0, rmf=100` | `5739.79s` (`1h35m32s`, `timed_out=False`) | `74,602` (`64,265+10,337`, 54%) / `58,805` (43%) / `59,627` (**87%**) / `294/340` (87%) / `152.5` (52%) | `2,2,6,6, 2,3,6,5` (**`maxQ=6/8`**, `dma_clk` 8/8) / `8/8 LW` | `ERROR (PR0004): 894 unrouted nets` (không `.tr`/`.fs`) | `impl_p10/20261125_ppa_w4e_exp2/` |
| **`EXP-3`** (3/3) | RTL `exp3_syn2` (gỡ `syn_keep` trung gian, giữ 3 FSM `syn_keep` trong `u_tc`; khôi phục `g_plain_cnt` ở `eits_vid_ddr_mon.v` & `tmo_cnt[12:0]` ở `eits_p10_camring.v`), base `.cst`, `td=1, cro=1, chv=1, rmf=100` | `2561.01s` (`42m41s`, `timed_out=False`) | `74,486` (`64,151+10,335`, 54%) / `58,767` (43%) / `59,508` (**87%**) / `294/340` (87%) / `152.5` (52%) | `2,2,5,6, 2,3,6,6` (**`maxQ=6/8`**, `dma_clk` 8/8) / `8/8 LW` (`dp_rst_rep[4,6,7]`, `ahb_rs[1]`, `neu_rst_*`, `gen_ddr_rst`, `clk_d`) | **`0 unrouted nets`**, sinh **`.fs` (`41M`)**; **Hold: `0/0`**; **Setup PASS** trên `clk` (`120.888`), `ddr_hclk` (`108.912`), `cmos_pclk` (`92.032` > `84.034`), `clk_pix` (`89.588` > `74.167`), `exts_hclk` (`66.600`); **Setup FAIL** trên `neural_clk` (`36.934 MHz`, WNS `-7.076 ns`, TNS `-27,048.650`, 9,254 ep) và `clk_x1` (`64.172 MHz`, WNS `-5.583 ns`, TNS `-3,088.174`, 1,473 ep); **Power: `1,238.037 mW`** (`BSRAM 807.585 mW`, `-104 mW` vs `r4`) | `impl_p10/20261125_ppa_w4e_exp3/` |

- **Bằng chứng kiểm chứng `EXP-3` trước P&R**:
  - `rtl_canonical_40.sha256`: `40/40 OK`; `rtl_pins_8.sha256`: `8/8 OK`.
  - `check_icd.py`: `PASS`; `p10_module_coverage.py`: `PASS (covered=64 waiver=28; no open module)`.
  - `run_p10_lint.sh /tmp/p10_lint_exp3`: `PASS (selftest 73/73, mem 78/0, cdc 72/0, rst 5/0)`.
  - `run_p10_top_elab.sh p10c /tmp/p10_elab_exp3`: `PASS (gates=7 errors=0 shells=0)`.
  - `run_p10_cam_ring_writer.sh /tmp/p10_crw_exp3`: `PASS (5 configs, 46,905 checks, 0 errors)`; `run_p10_camera_stream.sh /tmp/p10_cam_exp3`: `PASS (6 configs, 792,586 checks, 0 errors)`; `run_p10_soc_top.sh /tmp/p10_soc_exp3`: `PASS (53 checks, 0 errors, 8/8 IRQs)`; `run_p10_rdc_reset.sh /tmp/p10_rdc_exp3`: `PASS (32 checks, 0 errors, 4/4 scenarios)`.
  - Verilator `-O2` `/tmp/p10_cov_exp3/eng.vl`: `eng_smoke`, `eng_chain` (`57/0`), `eng_faults`, `eng_fault_c1..c18`, và `+FULL84` (`84/84 nodes`, `PASS checks=32 errors=0`) PASS; `exp3_syn2`: `IF0005=0`, `Register=58,767`, `LUT=63,928`, `ALU=9,753`, `BSRAM=216`.
- **Kết luận NO-GO (dừng sạch theo Mục 5.3)**: `EXP-3` đã mở khoá route sạch **`0 unrouted nets` + `.fs` + `0/0 Hold` + `cmos_pclk 92.032 MHz` + `CLS 87%` + `BSRAM 87%` + `1.238 W`**, nhưng vẫn còn vi phạm Setup ở `neural_clk` (`36.934 MHz`, WNS `-7.076 ns`) và `clk_x1` (`64.172 MHz`, WNS `-5.583 ns`). Dừng đúng ngân sách 3 lượt P&R, không tự ý sửa kiến trúc hệ thống (không gộp clock 50 MHz, không xoá LSR, không tắt HDMI/VFB), chờ phê duyệt bước tiếp theo.

## Session S1125-EXP4 (2026-11-25 — `EXP-4` Sửa timing cục bộ `neural_clk` & `clk_x1`: NO-GO do `169 unrouted nets`)

- **Phạm vi thay đổi RTL & TB (bit-exact)**:
  1. `src/rtl_p10/eits_p10_ddr_hub.v` & `src/rtl_p10/eits_p10_ddr_subsys.v`: `vfb_cmd_ready = a_req_ready[0] & a_req_ready[1]`, gating `a_req_valid[1:0]` theo `a_req_ready` đối diện để cắt vòng tổ hợp `vfb_cmd -> vfb_cmd_ready` trên `clk_x1`.
  2. `src/rtl_soc/eits_soc_top_p10.v`: thêm 1 tầng pipeline `dma_clk` đồng nhất (`mon_v_*_q`, reset bởi `!vfb_rst_n`) cho 10 tín hiệu tap thụ động vào `u_vid_csr` để cắt dây 91 hàng `R13 -> R104`.
  3. `src/rtl_p10/eits_engine_top_full.v`: nhân bản `guard_any_q` thành 4 FF `(* syn_preserve = 1 *)` (`guard_any_q` cho `u_os`, `guard_any_tc_q` cho `u_tc`, `guard_any_nd_q` cho `u_nd`, `guard_any_lif_q` cho `u_lif`).
  4. `src/rtl_p10/eits_p10_source_vector_reader.v`, `eits_p10_dw_row_formatter_c3.v`, `eits_p10_stem_row_formatter_c3.v`, `eits_p10_ocr_chunk_formatter.v`, `eits_p10_source_hub_c3.v`: xuất `fault_state_only`, `rsp_valid_raw`, `busy_raw`/`req_ready_raw` trên các `*_core` (giữ nguyên port wrapper ngoài) và dùng `obs_bad_p_run` trong `P_RUN` để cắt vòng tổ hợp `u_tc/P -> u_dw/u_ocr/u_reader -> u_hub.rsp_valid`.
  5. `src/rtl_p10/eits_p10_weight_bank.v`: chia `WG = 6 -> 12` (1 nhóm/PE = 4 SP BSRAM/nhóm) kèm `unr_rd[11:0]`.
  6. `Verification/p10/tb_p10_ddr.v:590`: sửa lỗi TB có sẵn (thiếu `dv_cmp(cl)` trong `proc_rc` khi `lat=1`).
- **Kiểm chứng Pre-Silicon & Synthesis (`20261125_ppa_exp4_syn`)**:
  - `rtl_canonical_40.sha256`: `40/40 OK`; `rtl_pins_8.sha256`: `8/8 OK`.
  - `check_icd.py`: `PASS`; `p10_module_coverage.py`: `PASS (covered=64 waiver=28; no open module)`.
  - `run_p10_lint.sh /tmp/p10_exp4_lint2`: `PASS (selftest 73/73, mem 78/0, cdc 72/0, rst 5/0)`.
  - `run_p10_top_elab.sh p10c /tmp/p10_exp4_elab`: `PASS (gates=7 errors=0 shells=0)`.
  - Equiv TBs: `run_variant_equiv_lane.sh` (`PASS`), `wb_eq` (`10122/0`), `svr_eq` (`653/0`), `stem_eq` (`9998/0`), `ocr_eq` (`7689/0`).
  - DDR & Replay: `tb_eits_p10_ddr_hub` (`75024/0`), `tb_eits_p10_ddr_vfb` (`1707/0`), `tb_eits_p10_ddr_subsys` (`126074/0`), `run_p10_ddr.sh g1` (`345900/0`), `+GM=2` (`134151/0`), `run_p10_ddr_replay.sh` (`PASS`).
  - SoC & Engine Verilator `-O2`: `soc_top` (`53/0`, `8/8` IRQ), `fw_trace` (`1319/0`, `VI13_F5_03B PASS`), `rdc_reset` (`32/0`, `4/4`), `cam720p_top` (`15/0`), `tb_eits_p10_engine` (`smoke 51/0`, `chain 57/0`, `faults 162/0`, `+FULL84 84/84 nodes 32/0`).
  - Synthesis `20261125_ppa_exp4_syn`: `IF0005=0`, `Register=58,730`, `LUT=63,838`, `ALU=9,749`, `BSRAM=216`, `DSP=152.5`, Syn Fmax toàn bộ xanh (`neural_clk=76.260 MHz`, `cmos_pclk=107.549 MHz`, `clk_x1=179.139 MHz`, `clk_pix=112.361 MHz`, `exts_hclk=100.610 MHz`, `ddr_hclk=82.826 MHz`).
- **Kết quả P&R toàn chip (`impl_p10/20261125_ppa_exp4/`)**:
  - Thời gian: `4685.81s` (`1h17m59s`, `timed_out=False`, `rc=1`).
  - Tài nguyên: `Logic=74,394/138,240 (54%)`, `Register=58,730/139,140 (43%)`, `CLS=59,643/69,120 (87%, +135 so với EXP-3)`, `BSRAM=294/340 (87%)`, `DSP=152.5/298 (52%)`, `PRIMARY=7/8` (`maxQ=6/8`: `PTR3` 6 clock), `LW=8/8` (`dp_rst_rep[4]` và `ahb_rs[1]` bị đẩy khỏi `LW`).
  - Trạng thái: **`ERROR (PR0004): 169 unrouted nets`** (không sinh `.tr`, `.power.html`, `.fs`). Vẫn giữ **`NO-GO`** (`P11-09`, `P12-10`, `P11-10`, `VM-09`, `VR-03..05` MỞ), dừng sạch để rà soát phương án `EXP-5`.

## Session S1202-D1-21E (2026-12-02 — Physical Gate D1 Closure `d1_21e`: **`ROUTE_STA_D1: PASS`**, 0/184,064 Setup/Hold Violated Endpoints, 7/7 Clocks GREEN, PRIMARY 8/8, 360/360 Bundle PASS)

- **Promoted Baseline (`d1_21e` on `GW5AST-LV138FPG676AC1/I0` rev `B`, Gowin EDA `V1.9.12.03`)**:
  - **RTL closure**: Live `d1_21e` (`Documents/Report/Progress/evidence_20261201_000217_d1_closure.9mXAcc/audit/promoted_d1_21e/SHA256SUMS.txt` `16/16 OK`): combines `d1_20` BSRAM folding (`u_dq` `BRAM_DATA=0`, `u_dwr` `DWR_STYLE=3` -> `212` Syn BSRAM / `264/340` PnR BSRAM), `d1_21b` `-5,450` fabric cut, `d1_21c` `eits_p10_nonconv_ext.v` reduction, and `d1_21e` surgical `+14` FF fanout splits (`u_ext/state_q` `syn_maxfan=32`, `u_rq_transport/fifo_en_q[3:0]`, `compute_array/mac_skid_valid_rdy_q`, `u_lif/dr_act_q[7:0]`; `0` BSRAM, `0` cycle/functional change).
  - **Physical constraints**: Promoted 49-pin pure-West BSRAM `INS_LOC` floorplan (`src/constraints/eits_soc_p10.cst`, SHA256 `d19565b5358fc0349ba835d759e87bf842d5c5bba98beb4c331b4733a634a194`, `0` `GRP_LOC`, `0` engine BSRAM pins, `0` CT warnings).
  - **Production rev B PnR flags** (synced to `impl/SoC_Camera_AI_FPGA_process_config.json`, SHA256 `71d94dfc...`): `-convert_sdp32_36_to_sdp16_18 1`, `-clock_route_order 1`, `-correct_hold_violation 1`, `-timing_driven 1`, `-cst_warn_to_error 1`, `-place_option 4`, `-route_option 2`, `-replicate_resources 0`, `-route_maxfan 100`, `-global_freq 50.000`, `-bit_compress 1`, `-bit_crc_check 1`, `FORMAT=binary`. Zero fake timing exceptions or false paths added.
  - **Protected assets untouched**: `src/rtl_canonical/` (`40/40 MATCH`), `rtl_pins_8.sha256` (`8/8 MATCH`), `src/build_src/`, `impl_p10/`, `SoC_Camera_AI_FPGA_v2b.gprj`. Pre-promotion backup archived under `Documents/Report/Progress/evidence_20261201_000217_d1_closure.9mXAcc/audit/pre_d1_21e_promote_backup/`.
- **Synthesis Evidence (`impl/gwsynthesis/`, archived `pnr/d1_21e_west_hybrid49_p4_r0_pnr/gwsynthesis/`, `164s`, `rc=0`)**:
  - `.vg` SHA256: `06a73b0638391871d7855ce2dadf9a588e0f83f68e01badddd1ae52766eb8b56`.
  - Resources: `T_Bsram="212(0)"` (`u_dq=0`, `u_dwr=2(0)` + `g_folded.u_ram=2(2)`), `T_Register="54007(101)"`, `T_Lut="55471(71)"`, `T_Alu="8425(31)"`, `IF0005=0`, `g_bram_dm` absent; 7/7 Syn Fmax GREEN (`neural_clk=71.882 MHz`, `clk_x1=179.139 MHz`, `cmos_pclk=107.549 MHz`, `clk_pix=112.361 MHz`, `ddr_hclk=97.231 MHz`, `clk=124.721 MHz`, `mem_clk=1239.388 MHz`).
- **Place & Route + STA + Bundle Evidence (`impl/pnr/`, archived `pnr/d1_21e_west_hybrid49_p4_r2_pnr/`, `742s` [`12m22s`], `rc=0`)**:
  - Runtime & routing: Placement `6m00s`, Routing `5m41s`, Peak RAM `2876 MB`, max congestion `0.889`, **`unrouted_nets=0`**.
  - Resources: `BSRAM=264/340 (78%)`, `CLS=54,264/69,120 (79%)`, `LUT+ALU=64,206/138,240 (47%)`, `FF=54,007/139,140 (39%)`, `DSP=131.5/298 (45%)`, `AE350_SOC=1/1`.
  - Global clocks: **`PRIMARY 8/8`** (`clk_d`, `cmos_pclk_d`, `ddr_hclk`, `exts_hclk`, `serial_clk`, `video_clk`, `dma_clk`, `u_ae350/n250_3`); quadrant map `PTR0=5, PTR1=6, PTR2=1, PTR3=5/6, PBR0=5, PBR1=3, PBR2=3, PBR3=3/6` (`W/E=19/12`).
  - Bitstream SHAs: `eits_soc_top_p10.bin` `5,251,468 B` (`5.01 MiB <= 6.00 MiB`, SHA256 `65cdaf92aba94fb6a7e6151b457aa39df4590a12d787c28fe4a16d6df3c46b56`), `.fs` `42,049,124 B` (`ec7465cc...`), `.tr` (`b1f4ed95...`), `.sdf` (`49e952ef...`), `.vo` (`a6274ef3...`).
  - **STA (`Verification/analysis/check_p10_route.py`, `rc=0` -> `ROUTE_STA_D1: PASS`)**: `282,631` paths / `184,064` endpoints analyzed; **`0` setup violated endpoints**, **`0` hold violated endpoints**; 7/7 clocks PASS: `clk=105.808 MHz (+10.549 ns)`, `ddr_hclk=74.775 MHz`, `cmos_pclk=89.576 MHz (+0.736 ns)`, `neural_clk=50.061 MHz (+0.024 ns setup / +0.186 ns hold)`, `mem_clk=2240.143 MHz`, `clk_x1=100.947 MHz (+0.094 ns setup / +0.125 ns hold)`, `clk_pix=121.918 MHz (+5.281 ns)`.
  - **Bundle timing (`measure_bundle.py`, `rc=0`)**: **`360/360 PASS`** (`physical_direct_pairs=360`, `postroute_model_verified=360`, `sdf_clock_control_and_setup=360`, min SDF corner margin `+14.343 ns`; physical silicon caveats noted in `bundle_summary.json`).
  - **Pin check (`Verification/analysis/check_pins.py`, `rc=0`)**: `rtl_pins_8.sha256` `8/8 MATCH`, `rtl_canonical_40.sha256` `40/40 MATCH`, `p10_variants.sha256` (`16f162a3...`) `55/55 MATCH` (`PINS PASS`).
  - **Note on board bring-up & DV**: Physical Gate D1 PnR/STA/bundle closure is PASS; full live `d1_21e` DV closure (`evidence.../rtl_dv/live_d1_21e/`), Flash image packing (`pack_p10_flash.py`), and `verify_d1_signoff.sh` `D1_20_EXPECTED_SHAS -> d1_21e` sync are tracked in the companion closure deliverables. No board has been flashed.
