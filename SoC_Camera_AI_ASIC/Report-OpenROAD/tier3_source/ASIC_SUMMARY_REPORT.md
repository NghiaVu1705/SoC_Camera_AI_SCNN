# ASIC summary - tier3_source (`eits_source_hub`) on asap7

- Generated: `2026-11-12T10:21:06.553731+07:00`
- Tier config: `designs/tier3_source/config.mk`, SDC: `designs/tier3_source/constraint.sdc`
- Clock: `core_clk` = **3000 ps** (333.3 MHz), I/O delay 20% of period, `rst_n` false path
- Liberty corner used by ORFS: **FF** (ORFS asap7 default `CORNER=BC`; see caveats)
- Deepest stage completed: **floorplan**
- Time unit: **ps** (ASAP7 liberty `time_unit = 1ps`)

## 1. Timing (OpenROAD/OpenSTA, propagated clock)

| Metric | Value | Notes |
| :--- | ---: | :--- |
| Target period | 3000 ps | `create_clock` in the flow's `1_synth.sdc` = 3,000.000 ps |
| WNS (setup) | 1,030.050 ps | finish stage, `timing__setup__ws` |
| TNS (setup) | 0.000 ps | `TNS_END_PERCENT=100` |
| Setup violations | n/a | endpoints with negative slack |
| Hold WNS | 33.378 ps | positive = met |
| Hold violations | n/a | |
| Achievable period | 1,969.950 ps | target - WNS |
| Fmax (from WNS) | 507.6 MHz | 1e6 / achievable period |
| Fmax (ORFS `report_clock_min_period`) | 507.6 MHz | reg-to-reg min period, ignores I/O delays |

_`Fmax (from WNS)` holds the I/O delays at the target value; the section-4 sweep scales them with the period, so its crossing is at a smaller period. Quote `period - WNS` when the I/O delay stays fixed, the sweep when it scales._

| Timing verdict | **PASS** at 3000 ps | WNS >= 0 |

## 2. Cells and area

| Metric | Value |
| :--- | ---: |
| Instances (finish) | 386,030 |
| std cell instances | 386,030 |
| macros | 0 |
| IO ports | 6,736 |
| post-synth cells (Yosys) | 385,358 |
| post-synth DFF (Yosys) | 51,902 |
| post-synth area | 46,524.620 um^2 |
| std cell area (placed) | 46,554.000 um^2 |
| core area | 132,762.000 um^2 |
| die area | 135,860.000 um^2 |
| core utilization | 35.1 % |

## 3. Power (ORFS `report_power`, default activity)

| Metric | Value |
| :--- | ---: |
| Total | 33.762 mW |
| Internal | 30.707 mW |
| Switching | 3.011 mW |
| Leakage | 43,622.200 nW |

## 4. Routing and DRC

| Metric | Value |
| :--- | ---: |
| Detailed-route wirelength | n/a |
| Vias | n/a |
| DRC errors (`detailedroute__route__drc_errors`) | n/a |
| KLayout DRC markers (`asap7.lydrc`, `6_drc_count.rpt`) | n/a |
| `5_route_drc.rpt` lines | n/a |
| Antenna violating nets/pins | n/a / n/a |
| DRC verdict | **n/a (route not reached)** |

## 5. Stage time and memory

| stage | wall (s) | peak RSS (MB) | rc | WNS at stage (ps) |
| :--- | ---: | ---: | ---: | ---: |
| floorplan | 453 | 1745 | 0 | 1,030.050 |

_No CSV row for: synth, place, cts, route, gds, drc_ - either the stage was not run for this tier (budget stop) or its wrapper was interrupted. The stage's own ORFS log is in the flow tree and any artifacts/metrics it produced are still used above.

Peak RSS is the summed resident set of the stage's own process tree (make -> openroad/yosys/klayout), sampled every second by `scripts/stage_run.sh`; wall time is the ORFS stage (including its own sub-makes). A non-zero rc is either a tool failure (e.g. the KLayout DRC deck, see caveats) or a wrapper-level interruption while the flows were being edited; the stage log says which.

## 6. RTL provenance (snapshot + patch layer)

- Snapshot: `RTL/fpga_snapshot_fpga_snapshot_20261112_083013/` (verbatim copies + SHA256SUMS + MANIFEST_CHECK.tsv)
- Generated RTL: `RTL/asic/` (7 files in this tier's closure)
- Patch rules applied: {"R1_primitive_instance": 5, "R2_fpga_attr": 248, "R2_synthesis_comment": 58, "R3_initial_block": 1}
- Files changed vs FPGA source: **25**, lines +308/-312

| file | + | - | R1 prim | R2 attr | R2 comment | R3 initial |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| eits_add_pair_controller.v | 10 | 10 | 0 | 0 | 10 | 0 |
| eits_conv_parent_adapter.v | 24 | 24 | 0 | 24 | 0 | 0 |
| eits_conv_tile_controller.v | 10 | 10 | 0 | 10 | 0 | 0 |
| eits_lif_state_store.v | 28 | 28 | 1 | 27 | 0 | 0 |
| eits_numeric_resource_scan.v | 3 | 3 | 0 | 0 | 3 | 0 |
| eits_output_store.v | 1 | 1 | 1 | 0 | 0 | 0 |
| eits_output_store_core.v | 9 | 9 | 0 | 0 | 9 | 0 |
| eits_p10_async_fifo.v | 1 | 1 | 0 | 1 | 0 | 0 |
| eits_p10_cdc_sync.v | 2 | 6 | 0 | 2 | 2 | 1 |
| eits_p10_csr.v | 1 | 1 | 0 | 1 | 1 | 0 |
| eits_p10_ddr_dataq.v | 6 | 6 | 0 | 3 | 3 | 0 |
| eits_p10_ddr_mux.v | 8 | 8 | 0 | 4 | 4 | 0 |
| eits_p10_dma.v | 2 | 2 | 0 | 1 | 1 | 0 |
| eits_p10_fifo.v | 4 | 4 | 0 | 2 | 2 | 0 |
| eits_p10_node_exec.v | 1 | 1 | 0 | 1 | 0 | 0 |
| eits_p10_preprocess.v | 7 | 7 | 0 | 7 | 0 | 0 |
| eits_p10_prog_store.v | 2 | 2 | 0 | 2 | 0 | 0 |
| eits_p10_record_loader.v | 2 | 2 | 0 | 2 | 0 | 0 |
| eits_p10_source_loader.v | 1 | 1 | 0 | 1 | 0 | 0 |
| eits_shared_numeric_domain.v | 12 | 12 | 0 | 12 | 0 | 0 |
| eits_source_hub.v | 24 | 24 | 0 | 2 | 22 | 0 |
| eits_source_pool.v | 1 | 1 | 1 | 0 | 0 | 0 |
| eits_spike_store.v | 1 | 1 | 1 | 0 | 0 | 0 |
| eits_spike_store_core.v | 5 | 5 | 0 | 5 | 0 | 0 |
| eits_weight_bank_core_guarded.v | 143 | 143 | 1 | 141 | 1 | 0 |

### Memory inventory (Yosys `memory_collect`, tier knobs applied)

- 69 arrays, **33,138 bits** (4.0 KiB), defines: `-DASIC_DPB_DEPTH=32`

| kind | arrays | bits |
| :--- | ---: | ---: |
| asic_dpb (dual-port BSRAM model) | 64 | 32,768 |
| inferred RTL array | 5 | 370 |

## 7. Memory strategy for this tier

- `SYNTH_MEMORY_MAX_BITS = 1000000`
- `VERILOG_DEFINES = -DASIC_DPB_DEPTH=32`
- `SYNTH_HIERARCHICAL = 1`, `SYNTH_MINIMUM_KEEP_SIZE = 1000`
- All memories are mapped to flip-flops by Yosys (`memory_map`); no SRAM macro is instantiated in this run, so the area/power numbers contain an FF model of the memories instead of real bit-cells.

## 8. Artefacts

Large files stay in the ORFS tree (iCloud is not used as a GDS store):

| file | size (MB) | path | SHA-256 |
| :--- | ---: | :--- | :--- |
| n/a | | | |

Copied into this directory: 2_floorplan_final.rpt, synth_check.txt, synth_stat.txt (raw reports in `raw_reports/`)

## 9. Caveats (read before quoting a number)

1. **Corner**: ORFS asap7 defaults to `CORNER=BC` (FF) — fast/fast liberty, 0.77 V, 25 C. These are best-case numbers, not sign-off.
2. **Unit fix**: the previous ALU SDC asked for `-period 1.0` believing 1 ns; with ASAP7 liberty (`1ps`) OpenSTA read it as 1 ps. That is why the old report showed WNS -193 ps against a "1 GHz" clock. This flow always writes the period in ps and the collector derives every frequency from ps.
3. **Memories**: FF-mapped (see section 7). The FPGA design uses ~220 BSRAM (3.4 Mbit in the engine); a real ASIC would need SRAM macros for that.
4. **I/O delay** is 20% of the period on every port, so I/O-bound paths see 600 ps of external delay. The Fmax sweep in section 4 keeps that 20% relationship, so it closes at a *smaller* period than `period - WNS` (which holds the I/O delay at the target value); both numbers are in the table.
5. **KLayout DRC** (`asap7.lydrc`, a KLayout macro XML) cannot be executed by the KLayout install here: the `klayout` in PATH is the Python-API wrapper (0.30.10) and the ORFS `drc` target feeds the XML to `-r`, which fails at line 1 (`Report-OpenROAD/<tier>/logs/drc.log`). The DRC number reported is OpenROAD's own detailed-route DRC count, not a foundry deck.
6. **Peak RSS** is the summed resident set of openroad/yosys/klayout processes sampled every second by `scripts/stage_run.sh`; when several tiers ran at the same time it is an upper bound for the stage.
7. **DRC** is the OpenROAD detailed-route DRC count (`detailedroute__route__drc_errors`) plus the KLayout report if it was produced; it is not a foundry sign-off deck.
