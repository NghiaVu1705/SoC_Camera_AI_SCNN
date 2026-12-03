# ASIC summary - tier1_csr (`eits_p10_csr`) on asap7

- Generated: `2026-11-12T10:21:06.222515+07:00`
- Tier config: `designs/tier1_csr/config.mk`, SDC: `designs/tier1_csr/constraint.sdc`
- Clock: `core_clk` = **2000 ps** (500.0 MHz), I/O delay 20% of period, `rst_n` false path
- Liberty corner used by ORFS: **FF** (ORFS asap7 default `CORNER=BC`; see caveats)
- Deepest stage completed: **gds**
- Time unit: **ps** (ASAP7 liberty `time_unit = 1ps`)

## 1. Timing (OpenROAD/OpenSTA, propagated clock)

| Metric | Value | Notes |
| :--- | ---: | :--- |
| Target period | 2000 ps | `create_clock` in the flow's `1_synth.sdc` = 2,000.000 ps |
| WNS (setup) | 739.421 ps | finish stage, `timing__setup__ws` |
| TNS (setup) | 0.000 ps | `TNS_END_PERCENT=100` |
| Setup violations | 0 | endpoints with negative slack |
| Hold WNS | 31.501 ps | positive = met |
| Hold violations | 0 | |
| Achievable period | 1,260.579 ps | target - WNS |
| Fmax (from WNS) | 793.3 MHz | 1e6 / achievable period |
| Fmax (ORFS `report_clock_min_period`) | 793.3 MHz | reg-to-reg min period, ignores I/O delays |

_`Fmax (from WNS)` holds the I/O delays at the target value; the section-4 sweep scales them with the period, so its crossing is at a smaller period. Quote `period - WNS` when the I/O delay stays fixed, the sweep when it scales._

| Timing verdict | **PASS** at 2000 ps | WNS >= 0 |

## 2. Cells and area

| Metric | Value |
| :--- | ---: |
| Instances (finish) | 26,184 |
| std cell instances | 26,184 |
| macros | 0 |
| IO ports | 1,569 |
| post-synth cells (Yosys) | 25,064 |
| post-synth DFF (Yosys) | 4,351 |
| post-synth area | 3,083.626 um^2 |
| std cell area (placed) | 3,232.940 um^2 |
| core area | 6,808.200 um^2 |
| die area | 7,530.590 um^2 |
| core utilization | 47.5 % |

Instance classes (finish):

| class | count |
| :--- | ---: |
| clock_buffer | 375 |
| clock_inverter | 59 |
| fill_cell | 35,281 |
| inverter | 2,802 |
| multi_input_combinational_cell | 15,561 |
| sequential_cell | 4,351 |
| tap_cell | 1,070 |
| tie_cell | 11 |
| timing_repair_buffer | 1,955 |

## 3. Power (ORFS `report_power`, default activity)

| Metric | Value |
| :--- | ---: |
| Total | 8.070 mW |
| Internal | 6.064 mW |
| Switching | 2.003 mW |
| Leakage | 2,774.140 nW |

## 4. Routing and DRC

| Metric | Value |
| :--- | ---: |
| Detailed-route wirelength | 106,131.000 um |
| Vias | 238,483 |
| DRC errors (`detailedroute__route__drc_errors`) | 0 |
| KLayout DRC markers (`asap7.lydrc`, `6_drc_count.rpt`) | n/a |
| `5_route_drc.rpt` lines | 0 |
| Antenna violating nets/pins | 0 / 0 |
| DRC verdict | **CLEAN** |

### Measured Fmax (STA sweep on the routed database)

Clock period swept with the same SDC shape (I/O delay stays 20% of the period); parasitics from `6_final.spef`.

| period (ps) | WNS (ps) | TNS (ps) | verdict |
| ---: | ---: | ---: | :--- |
| 333 | -521.3 | -250,850.9 | violated |
| 500 | -354.3 | -54,091.4 | violated |
| 666 | -188.3 | -7,976.5 | violated |
| 833 | -21.3 | n/a | violated |
| 854 | -0.4 | n/a | violated |
| 855 | 0.9 | n/a | MET |
| 856 | 2.2 | n/a | MET |
| 859 | 4.8 | n/a | MET |
| 864 | 10.0 | n/a | MET |
| 875 | 20.4 | n/a | MET |
| 916 | 62.2 | n/a | MET |
| 1000 | 139.4 | 0.0 | MET |
| 1500 | 439.4 | 0.0 | MET |
| 2000 | 739.4 | 0.0 | MET |

**Measured Fmax = 1,169.3 MHz** (closes at 855.2 ps; 853.9 ps violates).

## 5. Stage time and memory

| stage | wall (s) | peak RSS (MB) | rc | WNS at stage (ps) |
| :--- | ---: | ---: | ---: | ---: |
| synth | 27 | 385 | 0 [2 invocations] | n/a |
| floorplan | 17 | 293 | 0 [2 invocations] | 940.281 |
| place | 64 | 596 | 0 [2 invocations] | n/a |
| cts | 19 | 392 | 0 [2 invocations] | 762.151 |
| gds | 54 | 8186 | 0 [3 invocations] | n/a |
| drc | 0.2 | 8207 | 0,2 (non-zero run: see stage log) [time from ORFS log] | n/a |
| route | 720.8 | n/a | 0 [time from ORFS log] | n/a |

Peak RSS is the summed resident set of the stage's own process tree (make -> openroad/yosys/klayout), sampled every second by `scripts/stage_run.sh`; wall time is the ORFS stage (including its own sub-makes). A non-zero rc is either a tool failure (e.g. the KLayout DRC deck, see caveats) or a wrapper-level interruption while the flows were being edited; the stage log says which.

## 6. RTL provenance (snapshot + patch layer)

- Snapshot: `RTL/fpga_snapshot_fpga_snapshot_20261112_083013/` (verbatim copies + SHA256SUMS + MANIFEST_CHECK.tsv)
- Generated RTL: `RTL/asic/` (2 files in this tier's closure)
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

- 1 arrays, **2,688 bits** (0.3 KiB), defines: `-`

| kind | arrays | bits |
| :--- | ---: | ---: |
| inferred RTL array | 1 | 2,688 |

## 7. Memory strategy for this tier

- `SYNTH_MEMORY_MAX_BITS = 1000000`
- `VERILOG_DEFINES = (none)`
- `SYNTH_HIERARCHICAL = 0`, `SYNTH_MINIMUM_KEEP_SIZE = (ORFS default)`
- All memories are mapped to flip-flops by Yosys (`memory_map`); no SRAM macro is instantiated in this run, so the area/power numbers contain an FF model of the memories instead of real bit-cells.

## 8. Artefacts

Large files stay in the ORFS tree (iCloud is not used as a GDS store):

| file | size (MB) | path | SHA-256 |
| :--- | ---: | :--- | :--- |
| 6_final.def | 26.01 | `/Users/m1/Documents/OpenROAD/ORFS_Source/flow/results/asap7/eits_p10_csr/base/6_final.def` | `8ef3cafdc156e97df6d06a73de9c04f1...` |
| 6_final.gds | 30.17 | `/Users/m1/Documents/OpenROAD/ORFS_Source/flow/results/asap7/eits_p10_csr/base/6_final.gds` | `4c73a37bdf4391c8934c4ce44def0fc6...` |
| 6_final.odb | 43.82 | `/Users/m1/Documents/OpenROAD/ORFS_Source/flow/results/asap7/eits_p10_csr/base/6_final.odb` | `79332eb8522ac2f5e74d2192527f49cc...` |
| 6_final.spef | 33.27 | `/Users/m1/Documents/OpenROAD/ORFS_Source/flow/results/asap7/eits_p10_csr/base/6_final.spef` | `ac3fa9a850c097f3527a36262e693dd4...` |
| 6_final.v | 2.64 | `/Users/m1/Documents/OpenROAD/ORFS_Source/flow/results/asap7/eits_p10_csr/base/6_final.v` | `78a95f49024835e12a3893273c40964b...` |

Copied into this directory: 2_floorplan_final.rpt, 3_detailed_place.rpt, 3_global_place.rpt, 3_resizer.rpt, 4_cts_final.rpt, 5_global_route.rpt, 5_route_drc.rpt, 6_drc_count.rpt, 6_finish.rpt, cts_core_clk.webp, cts_default_core_clk_layout.webp, drt_antennas.log ... (raw reports in `raw_reports/`)

## 9. Caveats (read before quoting a number)

1. **Corner**: ORFS asap7 defaults to `CORNER=BC` (FF) — fast/fast liberty, 0.77 V, 25 C. These are best-case numbers, not sign-off.
2. **Unit fix**: the previous ALU SDC asked for `-period 1.0` believing 1 ns; with ASAP7 liberty (`1ps`) OpenSTA read it as 1 ps. That is why the old report showed WNS -193 ps against a "1 GHz" clock. This flow always writes the period in ps and the collector derives every frequency from ps.
3. **Memories**: FF-mapped (see section 7). The FPGA design uses ~220 BSRAM (3.4 Mbit in the engine); a real ASIC would need SRAM macros for that.
4. **I/O delay** is 20% of the period on every port, so I/O-bound paths see 400 ps of external delay. The Fmax sweep in section 4 keeps that 20% relationship, so it closes at a *smaller* period than `period - WNS` (which holds the I/O delay at the target value); both numbers are in the table.
5. **KLayout DRC** (`asap7.lydrc`, a KLayout macro XML) cannot be executed by the KLayout install here: the `klayout` in PATH is the Python-API wrapper (0.30.10) and the ORFS `drc` target feeds the XML to `-r`, which fails at line 1 (`Report-OpenROAD/<tier>/logs/drc.log`). The DRC number reported is OpenROAD's own detailed-route DRC count, not a foundry deck.
6. **Peak RSS** is the summed resident set of openroad/yosys/klayout processes sampled every second by `scripts/stage_run.sh`; when several tiers ran at the same time it is an upper bound for the stage.
7. **DRC** is the OpenROAD detailed-route DRC count (`detailedroute__route__drc_errors`) plus the KLayout report if it was produced; it is not a foundry sign-off deck.
