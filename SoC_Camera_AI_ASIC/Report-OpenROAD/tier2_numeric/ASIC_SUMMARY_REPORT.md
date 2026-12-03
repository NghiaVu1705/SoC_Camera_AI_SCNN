# ASIC summary - tier2_numeric (`eits_shared_numeric_domain`) on asap7

- Generated: `2026-11-12T10:21:06.455035+07:00`
- Tier config: `designs/tier2_numeric/config.mk`, SDC: `designs/tier2_numeric/constraint.sdc`
- Clock: `core_clk` = **2500 ps** (400.0 MHz), I/O delay 20% of period, `rst_n` false path
- Liberty corner used by ORFS: **FF** (ORFS asap7 default `CORNER=BC`; see caveats)
- Deepest stage completed: **floorplan**
- Time unit: **ps** (ASAP7 liberty `time_unit = 1ps`)

## 1. Timing (OpenROAD/OpenSTA, propagated clock)

| Metric | Value | Notes |
| :--- | ---: | :--- |
| Target period | 2500 ps | `create_clock` in the flow's `1_synth.sdc` = 2,500.000 ps |
| WNS (setup) | 629.198 ps | finish stage, `timing__setup__ws` |
| TNS (setup) | 0.000 ps | `TNS_END_PERCENT=100` |
| Setup violations | n/a | endpoints with negative slack |
| Hold WNS | 33.398 ps | positive = met |
| Hold violations | n/a | |
| Achievable period | 1,870.802 ps | target - WNS |
| Fmax (from WNS) | 534.5 MHz | 1e6 / achievable period |
| Fmax (ORFS `report_clock_min_period`) | 534.5 MHz | reg-to-reg min period, ignores I/O delays |

_`Fmax (from WNS)` holds the I/O delays at the target value; the section-4 sweep scales them with the period, so its crossing is at a smaller period. Quote `period - WNS` when the I/O delay stays fixed, the sweep when it scales._

| Timing verdict | **PASS** at 2500 ps | WNS >= 0 |

## 2. Cells and area

| Metric | Value |
| :--- | ---: |
| Instances (finish) | 222,150 |
| std cell instances | 222,150 |
| macros | 0 |
| IO ports | 13,469 |
| post-synth cells (Yosys) | 222,073 |
| post-synth DFF (Yosys) | 19,924 |
| post-synth area | 26,082.833 um^2 |
| std cell area (placed) | 26,086.200 um^2 |
| core area | 65,129.100 um^2 |
| die area | 67,265.500 um^2 |
| core utilization | 40.1 % |

## 3. Power (ORFS `report_power`, default activity)

| Metric | Value |
| :--- | ---: |
| Total | 56.011 mW |
| Internal | 39.631 mW |
| Switching | 16.358 mW |
| Leakage | 21,845.300 nW |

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

### Measured Fmax (STA sweep on the routed database)

Clock period swept with the same SDC shape (I/O delay stays 20% of the period); parasitics from ``.

| period (ps) | WNS (ps) | TNS (ps) | verdict |
| ---: | ---: | ---: | :--- |
| 1000 | -573.7 | -72,286.6 | violated |
| 1500 | -170.8 | -4,156.8 | violated |
| 1625 | -70.8 | n/a | violated |
| 1688 | -20.8 | n/a | violated |
| 1703 | -8.3 | n/a | violated |
| 1711 | -2.1 | n/a | violated |
| 1715 | 1.1 | n/a | MET |
| 1719 | 4.2 | n/a | MET |
| 1750 | 29.2 | n/a | MET |
| 2000 | 229.2 | n/a | MET |
| 2500 | 629.2 | 0.0 | MET |

**Measured Fmax = 583.1 MHz** (closes at 1714.8 ps; 1710.9 ps violates).

## 5. Stage time and memory

| stage | wall (s) | peak RSS (MB) | rc | WNS at stage (ps) |
| :--- | ---: | ---: | ---: | ---: |
| floorplan | 79 | 1123 | 0,2 (non-zero run: see stage log) [3 invocations] | 629.198 |
| synth | 497.4 | n/a | 0 [time from ORFS log] | n/a |
| place | 1 | n/a | 0 | n/a |
| cts | 2 | 2 | 0 | n/a |
| route | 1 | 5 | 0,2 (non-zero run: see stage log) | n/a |

_No CSV row for: gds, drc_ - either the stage was not run for this tier (budget stop) or its wrapper was interrupted. The stage's own ORFS log is in the flow tree and any artifacts/metrics it produced are still used above.

Peak RSS is the summed resident set of the stage's own process tree (make -> openroad/yosys/klayout), sampled every second by `scripts/stage_run.sh`; wall time is the ORFS stage (including its own sub-makes). A non-zero rc is either a tool failure (e.g. the KLayout DRC deck, see caveats) or a wrapper-level interruption while the flows were being edited; the stage log says which.

## 6. RTL provenance (snapshot + patch layer)

- Snapshot: `RTL/fpga_snapshot_fpga_snapshot_20261112_083013/` (verbatim copies + SHA256SUMS + MANIFEST_CHECK.tsv)
- Generated RTL: `RTL/asic/` (6 files in this tier's closure)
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

- 0 arrays, **0 bits** (0.0 KiB), defines: `-`

| kind | arrays | bits |
| :--- | ---: | ---: |

## 7. Memory strategy for this tier

- `SYNTH_MEMORY_MAX_BITS = 1000000`
- `VERILOG_DEFINES = (none)`
- `SYNTH_HIERARCHICAL = 0`, `SYNTH_MINIMUM_KEEP_SIZE = (ORFS default)`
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
4. **I/O delay** is 20% of the period on every port, so I/O-bound paths see 500 ps of external delay. The Fmax sweep in section 4 keeps that 20% relationship, so it closes at a *smaller* period than `period - WNS` (which holds the I/O delay at the target value); both numbers are in the table.
5. **KLayout DRC** (`asap7.lydrc`, a KLayout macro XML) cannot be executed by the KLayout install here: the `klayout` in PATH is the Python-API wrapper (0.30.10) and the ORFS `drc` target feeds the XML to `-r`, which fails at line 1 (`Report-OpenROAD/<tier>/logs/drc.log`). The DRC number reported is OpenROAD's own detailed-route DRC count, not a foundry deck.
6. **Peak RSS** is the summed resident set of openroad/yosys/klayout processes sampled every second by `scripts/stage_run.sh`; when several tiers ran at the same time it is an upper bound for the stage.
7. **DRC** is the OpenROAD detailed-route DRC count (`detailedroute__route__drc_errors`) plus the KLayout report if it was produced; it is not a foundry sign-off deck.
