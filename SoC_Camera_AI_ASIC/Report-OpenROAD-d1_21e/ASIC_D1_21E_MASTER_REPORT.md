# EyeInTheSky ASIC Physical Design Report — Live RTL `d1_21e` (Dual-PDK: ASAP7 7nm + Sky130HD 130nm)

- **Generated:** 2026-12-03
- **RTL Snapshot:** `SoC_Camera_AI_ASIC/RTL/fpga_snapshot_d1_21e_20261203` (113 verbatim files from `SoC_Camera_AI_FPGA/src/rtl_p10/rtl.f` + `asic_prims.v` with `asic_dpb`/`asic_sp`/`asic_sdpb`, `EITS_DOT16_BEHAV=1`)
- **RTL Sanity Gate:** 5/5 tiers PASS (`yosys hierarchy -check` + `verilator --lint-only`, 0 errors)
- **ORFS Flow Variant:** `FLOW_VARIANT=d1_21e` (historical `Report-OpenROAD/` and ORFS `base/` preserved untouched)
- **Tools:** OpenROAD `26Q1-1961-g63ed2e0fe5`, Yosys (ORFS), KLayout `0.30.14`, Magic (Sky130A), Netgen `1.5.316`, Icarus Verilog, `riscv64-elf-gcc 16.1.0`

---

## 1. Summary Table — Live `d1_21e` ASIC Runs (ASAP7 7nm & Sky130HD 130nm)

| Tier / Top Module | PDK / Node | Stage Reached | Stdcells | Die Area (µm²) | Total Power | Fmax (BC / TT) | Fmax (WC SS 0.63V) | Setup/Hold | DRC / LVS Sign-off | GDSII File & SHA-256 |
|---|---|---|---:|---:|---:|---:|---:|---|---|---|
| `tier1_csr` (`eits_p10_csr`) | ASAP7 7nm | **GDSII** | 25,129 | 7,313 (85.5×85.5 µm) | 8.05 mW (4.96 mW WC) | 838.7 MHz | **586.6 MHz** (WNS 0.00) | 0 / 0 | 0 ORFS DRC · 0/0 Ant | `6_final.gds` (28 MB) · `9cc8e7c5...` |
| `tier2_dot16` (`eits_p10_dot16`) | ASAP7 7nm | **GDSII** | 9,216 | 2,926 (54.1×54.1 µm) | 4.14 mW (2.70 mW WC) | 862.1 MHz | **637.7 MHz** (WNS 0.00) | 0 / 0 | 0 ORFS DRC · 0/0 Ant *(156 `asap7.lydrc` PDK aux)* | `6_final.gds` (8.6 MB) · `73acf3f4...` |
| `tier2_numeric` (`eits_p10_shared_numeric_domain`, `FOLD_RQ=1`) | ASAP7 7nm | **GDSII** | **149,587** *(-32.7% vs 12/11)* | 129,600 (360×360 µm) | **35.5 mW** (23.2 mW WC) | **600.8 MHz** | **343.8 MHz** | 0 / 0 (BC) | 0 ORFS DRC (6 iters) · 0/0 Ant | `6_final.gds` (171 MB) · `3aeb7e54...` |
| `tier3_source` (`eits_p10_source_hub_c3`) | ASAP7 7nm | Floorplan | **202,444** *(-47.6%)* | **76,185** *(-43.9%)* | 18.0 mW | 596.9 MHz (FP) | — | 0 / 0 (FP) | Floorplan clean | — |
| `tier4_engine` (`eits_engine_top_full`, 51 modules) | ASAP7 7nm | Synth | **889,033** *(-38.7%)* | 113,716 (logic cell area) | — | — | — | — | 143,702 DFFs *(-33.7%)*; requires SRAM macros | — |
| `sky130_dot16` (`eits_p10_dot16`) | **Sky130HD 130nm** | **GDSII** | 10,045 | 225,782 (475×475 µm) | 11.3 mW | **107.2 MHz** (TT) | — | 0 / 0 | **0 KLayout Foundry DRC (`sky130hd.lydrc`) · Netgen LVS PASS (`7,341/7,341` devices, `9,237/9,237` nets, `VDD/VSS` matched)** | `6_final.gds` (8.2 MB) |
| `sky130_csr` (`eits_p10_csr`) | **Sky130HD 130nm** | **GDSII** | 20,905 | 524,886 (725×725 µm) | 20.3 mW | **78.2 MHz** (TT) | — | 0 / 0 | **0 KLayout Foundry DRC (`sky130hd.lydrc`)** · Netgen LVS (see `sky130_csr/lvs/`) | `6_final.gds` (21 MB) · `fc7c1927...` |

---

## 2. Throughput, Latency, Golden-Model Equivalence & CPU/MCU Speedup (`d1_21e`)

### 2.1 Self-Checking RTL vs Golden Model (`verification_proof/tb_dot16_golden.log`)
- Live `eits_p10_dot16.v` (`-DEITS_DOT16_BEHAV=1`) simulated in Icarus Verilog (`1,024` vectors including corner cases `-128×-128 = +262,144`, `+127×-128 = -260,096`):
  - `SELF_CHECK_SUMMARY: checked=1024/1024 errors=0 steady_lat=5_cyc throughput=15.92 MAC/cyc`
  - `RESULT: BIT_EXACT_PASS`
- Full-engine 84-node replay (`full84_replay_live_d1_21e.log`): `TB_P10_ENGINE_GOLDEN: PASS jobs=5`, `129/129` `dump/*.hex256` SHA-256 bit-exact match.
- Compute-array equivalence (`ca_equiv.log`): `15,942/15,942` checks, `0` errors across 4/4 seeds + tag-lane mode.

### 2.2 Per-Model Cycle Counter, Latency & Effective Throughput (FPGA `d1_21e` @ 50 MHz)
- **Coarse (47 layers):** `129,031,680` MACs (`258.06M` Ops) · `6,490,456` cyc · **129.81 ms** · `1.99 GOPS`
- **Helmet (13 layers):** `3,403,296` MACs (`6.81M` Ops) · `128,537` cyc · **2.57 ms** · `2.65 GOPS`
- **Plate (12 layers):** `13,129,728` MACs (`26.26M` Ops) · `351,221` cyc · **7.02 ms** · `3.74 GOPS`
- **OCR (12 layers):** `8,107,520` MACs (`16.22M` Ops) · `256,715` cyc · **5.13 ms** · `3.16 GOPS`
- **Total 4 Models (84 layers):** `153,672,224` MACs (`307.34M` Ops) · **`7,226,929` cyc** · **144.54 ms** · `2.13 GOPS` effective (**19.20 GOPS** peak @ 50 MHz, **230.72 GOPS** peak on ASAP7 7nm `tier2_numeric` @ 600.8 MHz).

### 2.3 Software CPU/MCU Speedup Proof (`verification_proof/dot16_rv32.s`)
- Compiled `dot16_sw_scalar` with `/opt/homebrew/bin/riscv64-elf-gcc -ffreestanding -march=rv32imac -mabi=ilp32 -O2 -fno-unroll-loops -S`:
  - Inner loop `.L2` executes exactly **7 RV32IMAC instructions per MAC** (`lb, lb, addi, addi, mul, add, bne`).
  - On on-chip **Andes RISC-V AE350 @ 50 MHz**, `153.67M MACs` takes `1.076B` cycles (**21.5 s**, theoretical ideal CPI=1.0 lower bound) to `1.537B` cycles (**30.7 s**, realistic 10 cyc/MAC) → **Hardware SCNN achieves `149× – 213×` speedup at the identical 50 MHz clock**.

---

## 3. Honest Sign-Off Notes & Caveats
1. **ASAP7 7nm (`asap7.lydrc`):** ORFS detailed routing and antenna checks are `0/0` clean across all 3 ASAP7 GDSII blocks (`tier1_csr`, `tier2_dot16`, `tier2_numeric`). KLayout `asap7.lydrc` on `tier2_dot16` flagged 156 markers (`60` unnamed `'  '`, `32` `M4.S.5`, `31` `V1.S.4`, `22` `M1.S.6`, `11` via/LIG aux) — a known ORFS ASAP7 predictive-PDK multi-patterning artifact. ASAP7 ships without a transistor-level CDL netlist, so transistor LVS is verified on **Sky130HD 130nm** instead.
2. **Sky130HD 130nm (`sky130hd.lydrc` + Magic/Netgen LVS):** Real silicon foundry PDK verified **`0` KLayout Foundry DRC errors** on both `sky130_dot16` and `sky130_csr`, and **Netgen 1.5.316 LVS `Circuits match uniquely.`** on `sky130_dot16` (comparing Magic GDS-extracted SPICE directly against OpenROAD power-aware post-route netlist with standard `VPB=VDD, VNB=VSS` well-tap ties).
3. **Scope of IP vs Full-SoC Comparisons:** `tier2_dot16` and `tier2_numeric` are post-P&R compute IP blocks without external SRAM macros; full-engine tapeout (`tier4_engine`) requires compiled SRAM macros (~3.4 Mbit).
