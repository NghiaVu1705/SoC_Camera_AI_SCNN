# EITS P10 RTL — Interface Contract (working document)

Status: Phase 1–3, S1–S3, Phase 12 (WP1–WP8), Phase 13 SoC integration, and C3 area reduction implemented (2026-11-12; synchronized 2026-11-17). This file mirrors the frozen P0 contract in `Documents/Specification/EITS_Specification_20261111.tex` §3.4 / Appendix D and `Documents/Plan/RTL/EITS_RTL_Plan_20261111.tex`, and the P10 RTL in this directory. Do not change a frozen value here without a project change request.

## 1. Scope and ownership

- `src/rtl_p10/` is the only new RTL area. It contains P8-01..P8-10 modules,
  P10-specific variants, unit TBs and OOC summaries.
- The 8 SHA-pinned files and all 40 files in `src/rtl_canonical/` are read-only.
  If a variant is required, it is created in `src/rtl_p10/` with a distinct
  name and recorded in the build manifest.
- `src/rtl_soc/` receives only additive P10 wrappers/tops.
  `src/build_src/`, `src/constraints/` receive only additive P10 files.
- `impl_p10/` receives full-chip P&R output. Existing `impl/` is not touched.
- Existing V2B build files and evidence are not modified.

## 2. Frozen P0 values used by this RTL

### 2.1 Descriptor (128 bit, little-endian two 64-bit words)

| Bits | Field | Width | Meaning |
|---|---|---|---|
| 127:120 | node_id | 8 | 0..83 |
| 119:112 | layer_id | 8 | weight-bank layer |
| 111:108 | op | 4 | 0 CONV, 1 ADD, 2 LIF, 3 MEAN, 4 UPSAMPLE, 5 SPIKE, 6 HEAD |
| 107:104 | profile | 4 | 0 DENSE, 1 DW, 2 STEM, 3 OCR, 4 ADD_GEN, 5 MEAN36, 6 MEAN2, 7 UP2X |
| 103:96 | flags | 8 | RELU, SKIP_RQ, PACKED_S1, DW_SH2, DW_SW2, STEM_GRAY, FIRST, LAST |
| 95 | src_arena | 1 | source arena |
| 94 | dst_arena | 1 | destination arena |
| 93:86 | dep_node_a | 8 | 0xFF = none |
| 85:78 | dep_node_b | 8 | 0xFF = none |
| 77 | src_b_arena | 1 | second ADD source arena |
| 76:69 | param_idx | 8 | parameter table index |
| 68:64 | reserved | 5 | zero |
| 63:56 | C | 8 | 1..128 |
| 55:46 | H | 10 | 1..960 |
| 45:36 | W | 10 | 1..960 |
| 35:30 | K | 6 | stored K−1, hardware K = field+1 (1..64) |
| 29:26 | G | 4 | 12-lane group count 1..11 |
| 25:16 | tile_count | 10 | 1..480 |
| 15:8 | next_node | 8 | 0xFF = end |
| 7:0 | checksum | 8 | CRC-8 poly 0x07, init 0xFF over bits 127:8 |

CRC bit order: the 120-bit field is processed **MSB-first** (desc[127] first,
desc[8] last), one bit per clock in `eits_p10_crc8_120`. The P0 contract fixes
polynomial and init; this implementation fixes the otherwise-unspecified bit
order and the TB golden uses the same rule.

### 2.2 Parameter table (84 × 16 B, `PARAM_BASE`)

| Word | Fields |
|---|---|
| 0 | [7:0] Cin; [11:8] stride_h; [15:12] stride_w; [23:16] pad_top; [31:24] pad_left |
| 1 | [9:0] in_H; [19:10] in_W; [23:20] kh; [27:24] kw; [31:28] flags2 |
| 2 | [9:0] weight_row_base; [19:10] weight_rows; [31:20] param_base |
| 3 | [31:22] dst_page (CR-P0-06: 4 KiB page of the node output in the 2 MiB tensor heap at 0x1000_0000; 0 for HEAD nodes whose output goes to the output ring); [21:0] reserved = 0 (CR-P0-08, the old src_* fields are gone) |

For op = ADD (CR-P0-14) words 0/1 = {2'b0, SH[5:0], M[23:0]} of branch a (`dep_node_a`) / branch b
(`dep_node_b`); weight_rows = param_base = 0. The source of a node is the `dst_page` of its `dep_node_a`/`dep_node_b`
(`dep_node_a` = 0xFF reads the model input at page 0). The three arena bits of the descriptor are pool selects only
(src_arena = node & 1, dst_arena = 1 - src_arena, src_b_arena = 0); the RTL must not use them to locate tensors.

`PROG_COUNT = PARAM_COUNT = 84`. Parameter table must be complete before
`JOB_SUBMIT`; `OWNER_STATUS.PARAM_VALID` confirms. The parameter row of a node is read through the
descriptor's `param_idx` (an unwritten row or `param_idx >= PARAM_COUNT` raises FAULT 0x01).

### 2.3 ENGINE CSR map (P10 extension)

Base `0xE800_0000`; offsets are 12-bit APB byte offsets. Implemented in
`eits_p10_csr.v`.

| Offset | Name | Access | Notes |
|---|---|---|---|
| 0x000 | ID | RO | 0x4549_5453 |
| 0x004 | CTRL | RW | [0] ENABLE, [1] SOFT_RESET (self-clear), [2] IRQ_EN |
| 0x008 | STATUS | RO | [0] BUSY, [1] QUIESCENT, [2] PSUM_OWNED, [3] WEIGHT_OWNED, [4] TEMPORAL_CLOSED=0, [5] GUARD_FAILED, [6] ENABLED, [7] DONE |
| 0x00C | IRQ_STATUS | W1C | [0] JOB_DONE, [1] FAULT, [2] DMA_DONE, [3] DMA_ERROR, [4] CAM_FRAME, [5] VID_SHELL, [6] WATCHDOG, [7] SPOOL |
| 0x010 | JOB_DESC | RW | CR-P0-07, reset 0: [7:0] START_NODE (0/47/60/72), [9:8] MODEL (0 coarse, 1 helmet, 2 plate, 3 OCR), [15:10] reserved (write ignored, reads 0), [31:16] FRAME_ID; latched at an accepted JOB_SUBMIT; START_NODE >= PROG_COUNT -> FAULT 0x01 at submit |
| 0x014 | JOB_SUBMIT | WO | non-zero job id; accepted in IDLE/DONE with CTRL.ENABLE=1 (latches JOB_DESC/WROW_BASE/WPARAM_BASE, CUR_NODE <- START_NODE, runs the next_node chain to 0xFF); dropped silently if ENABLE=0; while busy raises FAULT 0x06; ignored while FAULT (SOFT_RESET first) |
| 0x018 | JOB_DONE_ID | RO | completed job id |
| 0x01C | FAULT_INFO | RO | [7:0] cause, [9:8] source, [12:10] slot, [14:13] type |
| 0x020 | CYCLES | RO | cycles of last completed job |
| 0x024 | VERSION | RO | 0x0001_1000 |
| 0x028 | CAPS | RO | [0] SELFTEST=0, [1] DMA_SEQ=1, [2] FULL_GRAPH=1, [15:8] N_PE=12, [19:16] K_MAX marker=0xF, [27:24] PIX_MAX=8 |
| 0x02C | CLK_INFO | RO | neural clock MHz (parameter CLK_MHZ) |
| 0x030 | CYCLE_CNT | RO | free-running counter |
| 0x040 | ST_CFG | RW | V0.9 self-test config, retained |
| 0x044 | ST_STATUS | RO | 0 (full engine does not use the V0.9 self-test slice) |
| 0x050 | PROG_BASE | RW | DDR byte address of 84×16 B descriptor table |
| 0x054 | PROG_COUNT | RW | reset 84, clamped 1..84 |
| 0x058 | CUR_NODE | RO | node being executed; = START_NODE from the accepted submit (also a rejected one), last chain node after DONE |
| 0x05C | SCOREBOARD0 | RO | done[31:0]. Spec D.11: the done bit of CUR_NODE is cleared while the job executes it (from the clock CUR_NODE moves to it, FETCH..DISPATCH) and set at COMMIT; every other bit keeps its value until CTRL.SOFT_RESET or reset |
| 0x060 | SCOREBOARD1 | RO | done[63:32] |
| 0x064 | SCOREBOARD2 | RO | [19:0] done[83:64]; [27:20] busy_count; [28] busy_any; [29] fault_any; [31:30] 0 |
| 0x068 | OWNER_STATUS | RO | see §2.4 |
| 0x06C | WATCHDOG | RW | threshold, reset 4096, 0 writes clamp to 1 |
| 0x070 | DMA_STATUS | RO | value from `eits_p10_dma` (see §4.3) |
| 0x074 | IRQ_MASK | RW | reset 0x0000_00FF; bits 0..7 are PLIC sources 4..11 |
| 0x078 | PARAM_BASE | RW | DDR byte address of 84×16 B parameter table |
| 0x07C | PARAM_COUNT | RW | reset 84, clamped 1..84 |
| 0x090 | WROW_BASE | RW | CR-P0-10, [11:0], reset 0, latched at an accepted submit: index of the first 192-B weight row of the model in the weight stage (0/1018/1198/1347 = weight_offset/192 of the model table); row address of node row r = 0x1020_0000 + 192*(WROW_BASE + weight_row_base + r) |
| 0x094 | WPARAM_BASE | RW | CR-P0-10, [19:0], reset 0, latched at an accepted submit: byte offset (multiple of 16, the multiple-of-16 rule is the firmware's, all 20 bits are stored) of the model's params_g12 from the start of the weight stage (0x5FA00/0x67140/0x694B0/0x6B3A0); group record address = 0x1020_0000 + WPARAM_BASE + 16*param_base + 144*g |
| 0x098 | PERF_IDX | RW | P12-10, reset 0: [6:0] IDX (0..83, write >= 84 clamped to 0), [8] AUTO_INC, [9] CLEAR (WO pulse: zeroes `perf_mem[0..83]`, reads 0) |
| 0x09C | PERF_DATA | RO | P12-10: 32-bit cycle count of the last execution of node `PERF_IDX.IDX` (`perf_mem[IDX]`); a read advances `IDX` (`83 -> 0`) when `AUTO_INC = 1` |

Sub-blocks decoded inside the 4 KiB `ENGINE` APB slot (`0xE800_0000 + paddr[11:0]`) by `eits_p10_apb_dec.v`:
- `0x000..0x0FF`: `eits_p10_csr` (engine CSRs + CR-P0-01 `0x080..0x08C` host window + `0x090..0x09C` `WROW_BASE`/`WPARAM_BASE`/`PERF_IDX`/`PERF_DATA`).
- `0x100..0x17F`: `eits_p10_preprocess` (`PRE_CTRL` `0x100`, `PRE_SRC` `0x104`, `PRE_DST` `0x108`, `PRE_SHAPE` `0x10C`, `PRE_CROP_XY` `0x110`, `PRE_CROP_WH` `0x114`, `PRE_SCALE` `0x118`, `PRE_HOMO0..7` `0x120..0x13C`, `PRE_STATUS` `0x140`, `PRE_DONE` `0x144`).
- `0x240..0x27F`: `eits_p10_regs_camr` (`CAMR_RING_BASE` `0x240` RO, `CAMR_RING_SIZE` `0x244` RO, `CAMR_ACK` `0x248` WO, `CAMR_WR_PTR` `0x24C` RO, `CAMR_RD_PTR` `0x250` RO, `CAMR_FREE_BYTES` `0x254` RO, `CAMR_FRAME_BASE` `0x258` RO, `CAMR_FRAME_SEQ` `0x25C` RO, `CAMR_STATUS` `0x260` RO/W1C, `CAMR_CTRL` `0x264` RW, `CAMR_OVF_CNT` `0x268` RO, `CAMR_BAD_SEQ` `0x26C` RO).
- `0x280..0x2BF`: `eits_p10_regs_outr` (`OUTR_BASE` `0x280` RO, `OUTR_SIZE` `0x284` RO, `OUTR_ACK` `0x288` WO, `OUTR_WR_PTR` `0x28C` RO, `OUTR_RD_PTR` `0x290` RO, `OUTR_FREE` `0x294` RO, `OUTR_STATUS` `0x298` RO/W1C, `OUTR_COMMITS` `0x29C` RO).
- `0x2C0..0x2FF`: `eits_p10_regs_traf` (`TRAF_CTRL` `0x2C0` RW `[0] ENABLE, [1] FAULT_CLEAR WO, [2] ACK_LOOP_DIS`, `TRAF_DEMAND` `0x2C4` RW, `TRAF_GREEN_MS` `0x2C8` RW clamped 10000..30000, `TRAF_YELLOW_MS` `0x2CC` RW clamped 3000, `TRAF_ALLRED_MS` `0x2D0` RW clamped 1000, `TRAF_STATUS` `0x2D4` RO `[3:0] STATE, [4] FAULT, [5] STALE, [6] REQ_VALID, [10:8] LAMP_NS, [14:12] LAMP_EW, [17:16] REQ_PHASE`, `TRAF_ACK_TIMEOUT_MS` `0x2D8` RW clamped 50..2000).
- `0x300..0x33F`: `eits_p10_regs_ddrx` (`DDRX_STATUS` `0x300` RO, `DDRX_STICKY` `0x304` W1C `[8:0]`, `DDRX_CTRL` `0x308` RW, `DDRX_ERR_CNT` `0x30C` RO).
- `0x340..0x37F`: `eits_p10_regs_irqx` (`IRQX_RAW` `0x340` RO, `IRQX_FORCE` `0x344` RW, `IRQX_CAUSE` `0x348` W1C `[0] HEAD_COMMIT, [1] TRAF_FAULT`, `IRQX_EN` `0x34C` RW).

`CAPS.K_MAX` is a 4-bit field in the frozen map while K is 6 bits (1..64).
P10 writes 0xF as a saturated marker; the real K comes from the descriptor.
This is an encoding note, not a change to any frozen offset.

### 2.4 Owner/scoreboard encoding

`OWNER_STATUS` (implemented):
[0] engine owner, [1] dma owner, [2] cpu owner, [3] quiescent,
[4] param_valid (all 84 parameter words written), [5] weight_valid,
[6] output_pending, [7] busy_any (any busy bit), [8] fault_any (any bit of score_fault OR the FSM is in FAULT: every latched fault until SOFT_RESET),
[15:9] epoch (7 bits), [23:16] owner_tag (= job_id[7:0]), [31:24] reserved.

The full 84-bit `done`, `busy` and `fault` scoreboards are module outputs for
the sequencer; the CSR exposes `done` in SCOREBOARD0..2 and the busy/fault
summary in SCOREBOARD2 ([19:0] done[83:64]; [27:20] busy_count (0 or 1: the job FSM is serial); [28] busy_any;
[29] fault_any; [31:30] 0). `score_fault` bits are set only by an engine `node_fault` (cause = `ext_fault_code`, 0 -> 0x0B).

### 2.5 FAULT_INFO causes

0x00 none, 0x01 descriptor, 0x02 shape/limit, 0x03 checksum, 0x04 watchdog,
0x05 dependency, 0x06 owner/quiescence, 0x07 DMA, 0x08 output overflow,
0x09 numeric/RQ, 0x0A LIF, 0x0B internal.

Source encoding: 0 engine, 1 DMA, 2 CSR/descriptor, 3 memory. Type: 0
descriptor/limit, 1 protocol/dependency, 2 timeout/external, 3 internal.
Slot is the low three bits of the current node.

Additions (P8-01b/P8-02b): 0x01 also = START_NODE >= PROG_COUNT (at submit; source 2, type 0, slot START_NODE[2:0]),
descriptor `param_idx >= PARAM_COUNT` or parameter row not written, a next_node chain longer than PROG_COUNT (loop;
raised at the COMMIT of the PROG_COUNT-th node); 0x02 also = C > 128; 0x05 = `dep_node_a/b` not done on the scoreboard
(raised in DEP2, source 2, type 1, slot = node) or dependency index >= PROG_COUNT / self-dependency (raised in DECODE2).
The FAULT 0x05 is raised by the FSM itself and does not depend on WATCHDOG or `engine_progress`; the watchdog (0x04,
IRQ_STATUS[6]) covers the genuinely waiting states FETCH (CRC-busy wait), CRC, OWNER, DISPATCH, COMMIT.

### 2.6 IRQ / PLIC

PLIC source 4 = engine done, 5 = engine fault, 6 = DMA done, 7 = DMA error,
8 = CAM frame done, 9 = VID shell, 10 = watchdog, 11 = spool/SD.
`plic_irq[7:0]` maps source 4..11 to bits 0..7; each bit is
`irq_status & irq_mask`. The legacy `irq` output is `|plic_irq` gated by
`CTRL.IRQ_EN`. The P10 top must expose all eight sources to the PLIC; the V2
top keeps only source 4 on `EXT_INT[0]`.

## 3. Memory map (byte addresses, 32-bit)

| Region | Address | Size |
|---|---|---|
| VFB | 0x0000_0000 | vendor |
| Tensor A/B | 0x1000_0000 | 2 MiB (512 × 4 KiB pages, CR-P0-06 unified tensor heap) |
| Weight stage | 0x1020_0000 | 512 KiB (0x1020_0000..0x1027_FFFF; weights + params_g12 + LIF cfg) |
| Record bundle | 0x1028_0000 | 108 KiB | CR-P0-05 append-only record bundle (110,720 B, inside 512 KiB window 0x1028_0000..0x102F_FFFF) |
| Output ring | 0x1030_0000 | 1 MiB |
| LIF shadow | 0x1040_0000 | 256 KiB |
| CPU workspace | 0x1044_0000 | 1 MiB |
| Camera raw ring | 0x2000_0000 | 8 MiB |
| Event spool | 0x3000_0000 | 16 MiB (firmware-owned per CR-P0-13) |

Source pool: 2 × 64 KiB on-chip source pools inside `eits_source_hub_c3` (loaded per tile/halo by `eits_p10_source_loader` from the 2 MiB 4-KiB-paged tensor heap at `0x1000_0000 + 4096 * page`). Model input tensors at page 0: coarse 3×384×640 = 737,280 B (180 pages), plate 3×128×192 = 73,728 B (18 pages), helmet 3×96×96 = 27,648 B (7 pages), OCR 1×32×160 = 5,120 B (2 pages).

## 4. Implemented P10 interfaces

All buses are valid/ready, synchronous to `clk`, active-low synchronous reset
`rst_n`, unless noted.

### 4.1 P8-01 `eits_p10_crc8_120.v`

Ports: `clk`, `rst_n`, `start`, `data[119:0]` (descriptor bits 127:8),
`busy`, `done`, `crc[7:0]`. One bit per clock, MSB-first, poly 0x07,
init 0xFF; `start` ignored while busy.

### 4.2 P8-01 `eits_p10_prog_store.v`

84 × 128-bit descriptor RAM and 84 × 128-bit parameter RAM, both mapped to
Gowin BSRAM (`syn_ramstyle = "block_ram"`; OOC reports 8 BSRAM).

Ports:
- `clk`, `rst_n`
- `host_valid`, `host_is_param`, `host_index[6:0]`, `host_wdata[127:0]`
- `desc_written[83:0]`, `param_written[83:0]`, `param_all_valid`
- descriptor read: `desc_req`, `desc_ready` (constant 1), `desc_idx[6:0]`,
  `desc_valid` (one-cycle pulse), `desc_data[127:0]`
- parameter read: `param_req`, `param_ready` (constant 1), `param_idx[6:0]`,
  `param_valid` (one-cycle pulse), `param_data[127:0]`

Reads have one cycle of latency. Payload is not reset; the written bitmaps
are reset.

### 4.3 P8-01 `eits_p10_csr.v`

APB slave: `psel`, `penable`, `pwrite`, `paddr[11:0]`, `pwdata[31:0]`,
`prdata[31:0]`, `pready` (constant 1), `pslverr` (constant 0).

Program store: `desc_req`, `desc_ready`, `desc_idx[6:0]`, `desc_valid`,
`desc_data[127:0]`, `desc_written[83:0]`, and the matching `param_*` group.

Dispatch: `disp_valid`, `disp_ready`, `disp_node[7:0]`, `disp_layer[7:0]`,
`disp_op[3:0]`, `disp_profile[3:0]`, `disp_flags[7:0]`, `disp_src_arena`,
`disp_dst_arena`, `disp_src_b_arena`, `disp_c[7:0]`, `disp_h[9:0]`,
`disp_w[9:0]`, `disp_k[6:0]` (expanded 1..64), `disp_g[4:0]`,
`disp_tile_count[9:0]`, `disp_param_idx[7:0]`, `disp_param_w0..w3[31:0]`.

Handshake: `node_done` (pulse), `node_fault` (pulse), `ext_fault_code[7:0]`,
`engine_progress` (pulse), `commit_ready`.

Owner: `owner_grant`, `quiescent`, `owner_req`, `owner_active`.

Status inputs: `weight_valid`, `dma_owner`, `output_pending`, `dma_status[31:0]`.

IRQ inputs: `dma_done`, `dma_error`, `cam_frame`, `vid_shell`, `spool_event`.
IRQ outputs: `irq`, `irq_done`, `irq_fault`, `irq_watchdog`, `plic_irq[7:0]`.

Status outputs: `fault_info[14:0]`, `cur_node[7:0]`, `score_done[83:0]`,
`score_busy[83:0]`, `score_fault[83:0]`, `owner_status[31:0]`, `prog_base`,
`param_base`, `prog_count`, `param_count`.

FSM (one job at a time):
`IDLE|DONE -(JOB_SUBMIT accepted)-> [START_NODE>=PROG_COUNT -> FAULT 0x01] FETCH (descriptor read at CUR_NODE) -> CRC
(120 clocks; the parameter row is read through the descriptor's param_idx during it; the CRC start waits for an idle CRC
engine) -> DECODE -> DECODE2 -> DEP -> DEP2 -> OWNER -> DISPATCH -> COMMIT -> (next_node | DONE)`, with `FAULT` from any
state, sticky until `CTRL.SOFT_RESET`. `CTRL.SOFT_RESET` returns to IDLE and clears the fault/scoreboards; a coincident
SOFT_RESET wins over a watchdog expiry.

Added outputs (P8-01b/P8-02b, identical names on csr and sequencer; every existing port is unchanged):
`job_start` (one clock after an accepted JOB_SUBMIT, also for a rejected START_NODE; not for a dropped or busy submit),
`job_start_node[7:0]`, `job_model[1:0]`, `job_frame_id[15:0]`, `job_wrow_base[11:0]`, `job_wparam_base[19:0]` (all latched
at submit, held until the next accepted submit, reset 0), `job_id[31:0]` (last non-zero JOB_SUBMIT code),
`disp_wrow_abs[12:0]` (= job_wrow_base + disp_param_w2[9:0]: first weight row of the node in the weight stage),
`disp_wparam_off[20:0]` (= job_wparam_base + 16*disp_param_w2[31:20]) - valid from the end of the node's CRC phase until
the next FETCH - and `ctrl_soft_reset` (one clock when CTRL.SOFT_RESET executes). Register writes made while a job runs
only affect the next job. The watchdog is active in
all job states and fires at the `WATCHDOG` threshold (default 4096) without
`engine_progress`, a state change, a descriptor/parameter response, a CRC
completion, a dispatch handshake, `node_done`, or `commit_ready` in COMMIT.

`DECODE/DECODE2` and `DEP/DEP2` are pipeline splits added after OOC synthesis
showed 88 MHz; the final OOC estimate is 110.38 MHz.

CR-P0-01 APB host-load window (append-only, P0 offsets unchanged):
- 0x080 `HOST_IDX` RW: [6:0] index 0..83, [7] is_param, [8] auto_inc,
  [9] reset_index (write 1 clears index/is_param/auto_inc).
- 0x084 `HOST_DATA` RW: four 32-bit writes assemble one 128-bit
  little-endian word; the fourth write asserts `host_valid` for one cycle
  (with `host_is_param`, `host_index`, `host_wdata`).  Auto-inc wraps 83->0.
- 0x088 `HOST_STAT` RO: [6:0] index, [7] is_param, [8] busy, [9] error,
  [17:10] written_count (0..168).
- 0x08C `HOST_CTRL` RW: [0] flush (drop partial), [1] irq_en (stored; no
  spare P0 PLIC source, so not wired to PLIC), [2] soft_reset (host block).
- `PROG_BASE`/`PARAM_BASE` remain DDR addresses for the future DMA path.
- `eits_p10_sequencer` muxes the CSR host pulse over the legacy external
  host-load port, so `eits_engine_top_full` exposes the window through APB.
  TB: `tb_eits_p10_host_load.v` (269 checks, 84 desc + 84 param, CRC,
  index>83 error, flush, soft reset).

### 4.4 P8-03 `eits_p10_fifo.v`

Generic synchronous FIFO used by DMA streams. Parameters `WIDTH`, `AW`,
`DEPTH` (power of two). Ports: `wr_valid/wr_ready/wr_data`, `rd_valid/rd_ready/
rd_data`, `level[AW:0]`, `empty`, `full`. First-word-fall-through read.

### 4.5 P8-03b/d `eits_p10_ddr_arb.v` (native UI, CR-P0-12)

Parameters: `RSP2_AW`=5, `RSP4_AW`=5 (response FIFO depth 2^AW of clients 2/4), `RQ_AW`=6 (in-order route queue
2^AW, must be >= 2), `STARVE`=32, `LOCK_MAX`=8, `WST4_DEPTH`=2 (the subsystem uses `RSP4_AW`=1, `WST4_DEPTH`=1). The
as-built `CREDIT` parameter is gone. Flattened 5-client interface (one concatenated bus per field):
- Requests: `req_valid[4:0]`, `req_ready[4:0]` (registered), `req_write[4:0]`, `req_addr[159:0]` (5x32-bit byte
  addresses; bits [4:0] ignored, bit 31 dropped), `req_beats[39:0]` (5x8, 1..255, 0 means 1), `req_tag[39:0]` (5x8).
  One active plus one queued request per client; one native command per beat, address += 32 B.
- Write data: `wdata_valid[4:0]`, `wdata_ready[4:0]`, `wdata[1279:0]`, `wmask[159:0]` (5x32, BYTE ENABLE, 1 = write).
  Beats are consumed in order and may be presented before, with or after the request; a beat is granted only when its
  data is staged (2-entry staging per write client, 1 for client 4 when `WST4_DEPTH`=1).
- Read data: `rdata_valid[4:0]`, `rdata_ready[4:0]` (NEW), `rdata[1279:0]`, `rdata_last[4:0]`, `rdata_tag[39:0]` (= the
  request tag). Clients 2 and 4 may hold `rdata_ready` low for any time (response-FIFO credit is reserved at grant, other
  clients are never blocked); client 0 has no `rdata_ready` and must accept data in the cycle `rdata_valid` is high.
- Completion: `rsp_done[4:0]` pulse with `rsp_tag[39:0]` (NEW) once per request; for reads at least one cycle after the
  last beat was taken, for writes after native command AND data of the last beat were both accepted by the IP. A read
  granted after a write to the same beat returns the written data (RAW ordering inside the arbiter).
- Native UI to the DDR3 IP (arbiter is master): `mi_cmd[2:0]` = {2'b00, ~write} (000 write, 001 read),
  `mi_cmd_en`, `mi_cmd_ready`, `mi_addr[28:0]` = byte address >> 2 = {beat index[25:0], 3'b000},
  `mi_wr_data[255:0]`, `mi_wr_data_en`, `mi_wr_data_end` (= `mi_wr_data_en`), `mi_wr_data_rdy`,
  `mi_wr_data_mask[31:0]` (1 = byte NOT written: the arbiter converts the byte enables), `mi_burst` (held 1: every command is one
  256-bit beat), `mi_rd_data[255:0]`, `mi_rd_data_valid`, `mi_rd_data_end` (ignored: reads are matched in order).
  Command and write data are independent in-order handshakes (skew up to about 4-5 beats); the IP must return read
  data in command order.
- Status: `busy[4:0]`, `grant[4:0]`, `credits[39:0]` (8 bit per client, saturated at 255: client 0 free route-queue slots,
  clients 1/3 free write-staging beats, clients 2/4 free response slots), `err[3:0]` (NEW, must stay 0, sticky until
  reset: [0] IP read data without a read, [1] response FIFO overflow, [2] route queue overflow, [3] command/data queue
  overflow).

Policy: client roles are fixed: 0 VFB display read (isochronous, priority 1), 1 VFB camera write (priority 2), 2 engine
read, 3 engine write, 4 CPU (read or write, never both in flight: direction fence; `req_write` is honoured for client 4
only). Strict priority 0 > 1 > best effort; clients 2/3 alternate at beat level with a burst lock of at most `LOCK_MAX`
beats; client 4 is lowest and is boosted above 2/3 after `STARVE` waiting cycles. One grant per cycle. Outstanding reads:
route queue 64 (client 0), response-FIFO credits 32 (client 2), 2 (client 4 in the subsystem). Reset is synchronous and
clears all queues: reset the arbiter and the DDR IP together (IP read data without a pending read sets `err[0]` and is
dropped). The v2.2 proposal "ODMA priority when the output is full" is not implemented.
Helper modules: `eits_p10_ddr_ctx` (per-client request context), `eits_p10_ddr_dataq` (4-entry write-beat queue with
address CAM), `eits_p10_ddr_wstage` (write staging buffer, DEPTH 1|2).

### 4.6 P8-03 `eits_p10_dma.v`

256 x 64-bit descriptor table (`desc_we`, `desc_idx[7:0]`, `desc_data[63:0]`; 2 BSRAM) and two start channels
(`start_valid`, `start_ch`, `start_idx[7:0]`). Descriptor fields unchanged: `addr[31:0]`, `len[15:0]` (256-bit beats),
`flags[7:0]` (bit0 0=read/1=write, bit1 last, bit2 irq, bit3 weight/source, bit4 output, bit5 cpu), `next_idx[7:0]`
(0xFF = end). Address must be 32-byte aligned, length non-zero. Parameter `TIMEOUT`=4096 (cycles without progress while
waiting on memory; the descriptor is aborted and its late beats/completions are drained and ignored).

Channel 2 (read, arbiter client 2) streams to `ld_valid/ld_ready/ld_data[255:0]/ld_last`; channel 3 (write, client 3)
consumes `st_valid/st_ready/st_data[255:0]`. Requests `req2_*`/`req3_*` (up to 8 beats issued back to back),
`rsp_done2`, `rsp_done3`, `rsp_tag3` (NEW), read data `rdata2_valid/rdata2_ready` (NEW)`/rdata2/rdata2_last/
rdata2_tag` (NEW), write data `wdata3_valid/wdata3_ready/wdata3/wmask3` (`wmask3` is a byte enable). Tags:
`req2_tag` = {4'd0, gen2[1:0], 1'b0, final}, `req3_tag` = {4'd0, gen3[1:0], 2'b00}; the 2-bit generation changes with
every activated descriptor. After a WRITE-channel error client 3 may hold a partial request: recover with a subsystem
reset. Stream FIFOs: two 8-beat FWFT `eits_p10_fifo` (storage forced to distributed RAM, `syn_ramstyle`).
Status: `ch2_busy/done/error`, `ch3_busy/done/error`, `irq_done`, `irq_error`, `dma_status[31:0]` =
{10'd0, st_level[3:0], ld_level[3:0], 1'b0, ch3_state[2:0], 1'b0, ch2_state[2:0], ch3_error, ch3_done, ch3_busy,
ch2_error, ch2_done, ch2_busy}.

### 4.7 P8-03c `eits_p10_ahb64_bridge.v`

AHB-Lite 64-bit slave in the `hclk` domain (ddr_hclk 50 MHz): `hclk`, `hresetn`, `hsel`, `haddr[31:0]`, `htrans[1:0]`,
`hwrite`, `hsize[2:0]`, `hburst[2:0]`, `hprot[3:0]`, `hwdata[63:0]`, `hrdata[63:0]`, `hready`, `hresp`; arbiter client 4
side in the `dclk` domain (dma_clk 100 MHz, `drst_n`): `req_*`, `rdata_valid/rdata_ready/rdata/rdata_last/rdata_tag`,
`rsp_tag`, `rsp_done`, `wdata_valid/wdata_ready/wdata/wmask`. Parameters `TIMEOUT`=1024 hclk cycles, `RST_STRETCH`=8,
`QUIET`=24 dclk cycles.
- Only aligned HSIZE word/dword are legal; byte/halfword/larger/misaligned transfers get the two-cycle AHB ERROR and
  never reach the DDR. Pipelined AHB-Lite (the next address phase is accepted in the last response cycle), IDLE/BUSY
  ignored.
- 32-bit data: `hrdata[31:0]` for `haddr[2]`=0 and `hrdata[63:32]` for `haddr[2]`=1 (the other half reads 0); write lanes
  likewise; the native mask selects exactly the addressed bytes.
- No answer within `TIMEOUT` -> ERROR; then every transfer fails fast with ERROR until the late response is gone (a
  timed-out write may still be performed by the DDR side). ERROR while the DDR side is in reset. A reset of one side
  discards the in-flight transaction (no stale replay, no stale response).
- The 50 -> 100 MHz crossing is a four-phase level handshake with held bundles through 2-FF `eits_p10_cdc_sync`
  synchronizers (one transaction in flight). SDC crossing list (all inside the bridge): hclk -> dclk: `req_lvl`
  (`u_req_sync` s1/s2) and `h_rst_q` (`u_hrst_sync`), held bundle `b_addr[31:0]`, `b_wr`, `b_dw`, `b_wdata[63:0]` (stable
  while `req_lvl`=1); dclk -> hclk: `ack_lvl` (`u_ack_sync`), `d_rst_q` (`u_drst_sync`), held bundle `r_data[63:0]` (stable
  while `ack_lvl`=1). Recommended constraint: `set_false_path` (or `set_max_delay -datapath_only` <= one source period)
  from those flops to the first synchronizer flop and from the bundle flops to their capture flops; bundle stability is a
  design property verified in simulation with six unrelated clock ratios and phases. Synchronizer registers carry
  `async_reg` and `syn_preserve`.

### 4.8 P8-03 `eits_p10_ddr_subsys.v`

Clocks: `clk` = dma_clk (100 MHz UI clock, `rst_n` synchronous to `clk`); `hclk`/`hresetn` = ddr_hclk 50 MHz AHB
clock/reset (NEW inputs; either reset may be asserted alone; TBs without a CPU window tie `hclk`=`clk`, `hresetn`=`rst_n`,
`hsel`=0, `htrans`=0). Ports:
- VFB native slave (the standard native UI seen from the slave end): in `vfb_cmd_en`, `vfb_cmd[2:0]`, `vfb_addr[28:0]`,
  `vfb_wr_data_en`, `vfb_wr_data[255:0]`, `vfb_wr_data_mask[31:0]`; out `vfb_cmd_ready`, `vfb_wr_data_rdy`,
  `vfb_rd_data_valid`, `vfb_rd_data[255:0]`, `vfb_rd_data_end`. Command 3'b000 = write (client 1), 3'b001 = read
  (client 0); any other command is swallowed and sets `err[4]`. `vfb_addr` = byte address >> 2 (beat = `vfb_addr[28:3]`);
  mask bit 1 = byte NOT written; command and write data are independent in-order handshakes; one 256-bit beat per command;
  read data in command order, one valid pulse per read, `vfb_rd_data_end` = `vfb_rd_data_valid`; the VFB must accept
  read data in the cycle valid is high.
- DMA: `dma_desc_we`, `dma_desc_idx[7:0]`, `dma_desc_data[63:0]`, `dma_start_valid`, `dma_start_ch`, `dma_start_idx[7:0]`,
  `dma_ld_ready`, `dma_st_valid`, `dma_st_data[255:0]` in; `dma_ld_valid`, `dma_ld_data[255:0]`, `dma_ld_last`,
  `dma_st_ready`, `dma_ch2_busy/done/error`, `dma_ch3_busy/done/error`, `dma_irq_done`, `dma_irq_error`,
  `dma_status[31:0]` out (channel 2 = read = client 2, channel 3 = write = client 3).
- CPU AHB-Lite 64-bit slave (`hclk` domain): `hclk`, `hresetn`, `hsel`, `haddr[31:0]`, `htrans[1:0]`, `hwrite`,
  `hsize[2:0]`, `hburst[2:0]`, `hprot[3:0]`, `hwdata[63:0]` in; `hrdata[63:0]`, `hready`, `hresp` out. `haddr` is the byte
  address of client 4 (bits [30:5] = beat index, bit 31 dropped).
- Native UI to the DDR3 IP (subsystem is master): `mi_*` as in 4.5.
- Status: `client_busy[4:0]`, `client_credit[39:0]` (as `credits` of 4.5), `err[4:0]` (NEW; [3:0] = arbiter `err` sticky until
  reset, [4] invalid VFB command; all must stay 0).
Address-space rule: `mi_addr` = byte[30:2]; byte bit 31 is dropped silently and addresses with bit 30 set reach
`mi_addr[28]`=1, which a 1 GiB DDR3 does not decode (the native model counts them out of range). The engine heap
0x1000_0000, weight stage 0x1020_0000, record bundle 0x1028_0000, output ring 0x1030_0000, camera ring 0x2000_0000, spool 0x3000_0000 and the
VFB window do not alias.
Verification: `tools/run_ddr_tbs.sh <arb|range|ahb|subsys|vfb|traffic|all|soak> [OUTDIR]` (verdict lines
`TB_P10_DDRARB`, `TB_P10_DDRRANGE`, `TB_P10_AHBCDC`, `TB_P10_DDR`, `TB_P10_VFB`, `TB_P10_TRAFFIC`), all against the
unmodified `Verification/soc_sim/models/ddr3_native_model.v`; `tools/ddr_resource_report.sh` gives Yosys LUT/RAM
numbers (a proxy, not GowinSynthesis).

### 4.9 P8-05 `eits_p10_output_drain.v`

Head/tile drain. Parameters `RING_SIZE` (default 1 MiB). Ports:
- Ring: `ring_base[31:0]`, `ack_valid`, `ack_len[31:0]`, `wr_ptr[31:0]`,
  `rd_ptr[31:0]`, `free_bytes[31:0]`.
- Head: `head_valid`, `head_ready`, `head_model[7:0]`,
  `head_frame_id[31:0]`, `head_node_id[7:0]`, `head_dtype[7:0]`,
  `head_flags[7:0]`, `head_c[15:0]`, `head_h[15:0]`, `head_w[15:0]`,
  `head_byte_len[31:0]`.
- Tile: `tile_valid`, `tile_ready`, `tile_data[255:0]`, `tile_last`.
- DDR: `wr_valid`, `wr_ready`, `wr_addr[31:0]`, `wr_data[255:0]`,
  `wr_last`; one 256-bit beat per request.
- Commit/fault: `commit_valid`, `commit_addr[31:0]`, `commit_len[31:0]`,
  `fault`, `fault_code[7:0]`, `busy`.

Head record (32 B, little-endian words):
`{crc32, payload_addr, byte_len, {W,H}, {C,8'h0,node}, frame_id,
{flags,dtype,model,8'h01}, 0x45484452}`.
Payload is written first at head+32; then the head is written with the final
CRC-32 (Ethernet reflected, init 0xFFFFFFFF, final XOR). Payload must be
1..6144 B and a multiple of 32 B. Ring full or oversize sets fault 0x08.
The TB overrides `RING_SIZE=8192` to reach the overflow path quickly.

### 4.10 P8-02 `eits_p10_sequencer.v`

Wraps `eits_p10_prog_store` + `eits_p10_csr` and adds the P8-02 policies:
- `wload_req`, `wload_layer[7:0]`, `wload_param_idx[7:0]`,
  `wload_row_base[9:0]`, `wload_rows[9:0]`, `wload_done`, `wload_error`,
  `weight_valid`. Dispatch is held (`disp_ready` gated) until the layer is
  loaded; a layer change or `!weight_valid` triggers LOAD → LOADED → COMPUTE.
  `wload_error` raises FAULT 0x09.
- The weight-bank 'loaded' key is `{WROW_BASE, layer_id}` (layer ids restart at 0 in every model); the key of an in-flight
  reload is captured at the request; `CTRL.SOFT_RESET` invalidates the weights and abandons a pending reload (a late
  `wload_done`/`wload_error` with no pending reload is ignored). `wload_rows` may be 0 (ADD/LIF/MEAN/UP2X/SPIKE nodes): the
  datapath must answer `wload_done` at once.
- `output_retired` drives the CSR COMMIT gate.
- Exposes the full sequencer/CSR APB, host load, dispatch, owner, IRQ and
  scoreboard ports.

### 4.11 P8-10 Phase 2 `eits_engine_top_full.v`

Skeleton that instantiates the P8-02 sequencer and P8-05 drain. It exposes APB,
host load, dispatch, weight reload, head/tile, DDR write, commit, ring, IRQ and
status. The source hub, weight bank, numeric domain, output store, LIF and
spike stores are added in Phase 5. `output_retired` is a sticky bit set by the
drain commit and cleared when the next node is dispatched. The obsolete Phase-2
TB `tb_eits_engine_top_full.v` (73 ports of the old interface) is retired; the engine
TB is `tb/tb_eits_p10_engine.v` (see 5.2).


### 4.12 P8-06 `eits_p10_add_gen.v`

12-lane ADD with two RNE branches. Each branch instantiates the CR-P0-03
`eits_p10_requant_lane_r2` variant (multiplier U24, shift 0..55, no ReLU);
the 12-bit lane mask and S33 add/clamp use the pinned `eits_add_vector`. Throughput is
12 elements/cycle; the caller supplies C and the plane element count.
Ports: `in_valid/in_ready`, `in_a[383:0]`, `in_b[383:0]`,
`mult_a/b[23:0]`, `shift_a/b[5:0]`, `lane_mask[11:0]`, `in_tag[31:0]`;
`out_valid/out_ready`, `out_value[95:0]`, `out_mask[11:0]`,
`out_error[11:0]`, `out_saturated[11:0]`, `out_tag[31:0]`.
OOC after CR-P0-03: 24 DSP, 17,211 LUT + 5,028 ALU, 9,837 FF, 120.397 MHz;
the previous W-P10-ADD-GEN waiver is closed.

### 4.13 P8-06 `eits_p10_upsample2x.v`

Nearest 2x2 upsample. One S8 input produces one 32-bit block of four
identical samples, with `out_row[9:0]`/`out_col[9:0]` addressing the 2x2
block. `in_last` marks the last input pixel of a row; `out_last` marks the
final block. No multipliers. OOC 73 LUT, 230 MHz.

### 4.14 P8-07 `eits_p10_mean6x6_frontend.v`

96 channels = 8 groups x 12 lanes, 36 samples/group. Feeds the pinned
`eits_mean_vector` MEAN36 and emits 8 x 12-lane means. 288 input beats.
Ports: `start`, `in_valid/in_ready`, `in_data[95:0]`, `in_lane_mask[11:0]`,
`in_tag[31:0]`; `out_valid/out_ready`, `out_data[95:0]`, `out_group[2:0]`,
`out_mask[11:0]`, `out_error[11:0]`, `out_tag[31:0]`, `busy`, `done`,
`fault`.

### 4.15 P8-07 `eits_p10_mean2_frontend.v`

128 channels = 11 groups x 12 lanes (last group 8 valid lanes), 40 columns,
2 samples/column. Feeds the pinned `eits_mean_vector` MEAN2 and emits
11 x 40 output beats with `out_group[3:0]` and `out_col[5:0]`. The last group
uses lane mask 0x0FF. 880 input beats.

### 4.16 P8-08 `eits_p10_traffic.v`

Two-phase traffic FSM: IDLE, GREEN_NS, YELLOW_NS, ALL_RED_NS, GREEN_EW,
YELLOW_EW, ALL_RED_EW, REQ, FAULT. Green/yellow/all-red durations and ACK
timeout are cycle inputs (10-30 s / 3 s / 1 s / 200 ms at the programmed
clock). Missing ACK -> stale + fault + all-red; `fault_clear` returns to
IDLE. Lamps are one-hot `[0] green, [1] yellow, [2] red`.
Ports: `enable`, `demand_valid`, `demand_phase`, `req_valid`, `req_phase`,
`ack`, `green_cycles`, `yellow_cycles`, `allred_cycles`,
`ack_timeout_cycles`, `fault_clear`, `lamp_ns[2:0]`, `lamp_ew[2:0]`,
`fault`, `stale`, `state[3:0]`.

### 4.17 P8-08 `eits_p10_event_spool.v`

32-byte event header + payload into a DDR ring. Header: magic `'EITS'`
(0x53544945 little-endian), version/type, length, seq, timestamp (u64),
site, track, flags, CRC16 (CCITT poly 0x1021, init 0xFFFF over bytes 0..29).
`event_len` 32..512; payload beats = floor((event_len-1)/32). Ring pointers
are monotonic with masked addresses so a full ring is distinguishable from
an empty one. Overflow/oversize -> fault 0x08.
Ports: `ring_base`, `event_valid/event_ready`, header fields, `payload_*`,
`ack_*`, `wr_*` DDR port, `commit_*`, `seq`, `wr_ptr`, `rd_ptr`,
`free_bytes`, `fault`, `fault_code`, `busy`.


### 4.18 CR-P0-03 `eits_p10_requant_lane_r2.v`

Same ports/numerics as the pinned `eits_requant_lane`, with one extra rounding
pipeline stage (latency 6 instead of 5; valid/tag/error pipelines extended).
Used only by `eits_p10_add_gen`; the pinned file is unchanged. TB runs
STALLS=0 and STALLS=1 (random `out_ready`) with 100 vectors each plus a
shift>55 error vector: PASS checks=1202. OOC: 733 LUT, 609 FF, 122.000 MHz.


### 4.19 CR-P0-02 rev B `eits_p10_cam_ring_writer.v`

Taps the pre-VFB RGB565 stream (`vs`, `de`, `rgb565`) from
`eits_camera_vfb_line_bridge`, packs 16 pixels per 256-bit beat and exposes a
write stream for the ODMA client 3 (descriptor address programmed from
`frame_base`). Ring 8 MiB / 4 x 720p frames; one frame is reserved at VS;
`ack_valid`/`ack_len` release frames; `cam_stall` requests camera backpressure
when the beat skid buffer or ring is full; `overflow` sticks on a full ring.
TB: synthetic 2-frame stream, ring wrap, EOF/backpressure -> PASS checks=117.
OOC: 396 LUT, 910 FF, 129.105 MHz.


### 4.20 CR-P0-02 rev B `eits_p10_async_fifo.v`

Dual-clock gray-pointer FIFO, default 512 x 256 bit.  Write side:
`wclk/wrst_n/wr_valid/wr_ready/wr_data`; read side:
`rclk/rrst_n/rd_valid/rd_ready/rd_data`.  Full/empty use the synchronized
opposite-domain gray pointers; the memory is a dual-port array.  TB:
fill/drain 512 entries, full/empty flags, concurrent 200-entry traffic ->
PASS checks=715.  OOC: 76 LUT, 87 FF, 8 BSRAM, wclk 272.331 MHz,
rclk 228.741 MHz.

### 4.21 CR-P0-05 `eits_p10_record_loader.v`

Reads the 84-node record bundle from `RECORD_BASE` (default `0x1028_0000`),
validates the 512-byte header (magic `P10R`, version, 84 nodes, section
offsets/lengths/strides, CRC-32), reads CMD/PROOF/RELEASE/DESC/FRAME/META for
one node, validates the 1,280-byte payload CRC-32 and the META record, then
presents one bundle to the sequencer.  It never drives the dynamic
source/weight/output/source-response records.

Ports: `req_valid/req_ready/req_node[7:0]/req_layer[7:0]/req_credit[2:0]`,
`done_valid/done_node/done_layer`, `fault/fault_code[7:0]` (0x09),
`error_kind[3:0]`, `busy/active_node/active_layer`, `bundle_valid/
bundle_ready/bundle_node/bundle_layer/bundle_model/bundle_op/bundle_profile/
bundle_meta_layer/bundle_flags/bundle_seed`, `bundle_cmd[3311:0]`,
`bundle_proof[2548:0]`, `bundle_release[2586:0]`, `bundle_desc[334:0]`,
`bundle_frame[839:0]`, and a 256-bit DMA read master
(`dma_req_addr/beats`, `dma_rdata/last/error`).  Request FIFO depth 4;
the loader holds `bundle_valid` until `bundle_ready`.

TB `tb/tb_eits_p10_record_loader.v` (1 record, 84 records with random
backpressure, bad header/section/CRC/DMA/node, canonical parent-adapter and
tile-controller oracles): PASS checks=1551 errors=0.  OOC 1,085 LUT + 95 ALU,
11,236 FF, 0 BSRAM, 0 DSP, 138.176 MHz.

### 4.22 P8-04 `eits_p10_cam_cdc_bridge.v`

Camera domain: `eits_p10_cam_ring_writer` (`W_ACTIVE`, `H_ACTIVE`,
`RING_SIZE`) packs RGB565 into 256-bit beats.  DMA domain: a 512 x 256
gray-pointer `eits_p10_async_fifo` presents the ODMA client-3 write stream
(`odma_st_valid/ready/data`).  The FIFO data path is the only clock crossing;
`ring_base`/`ack_*` stay in the camera domain and are static/strapped by the
top.  `fifo_full`/`fifo_empty`, `frame_base`, `frame_seq`, `frame_eof`,
`overflow`, `cam_stall` and the ring pointers are exposed.

TB `tb/tb_eits_p10_cam_cdc.v`: two bridges plus real `eits_p10_ddr_subsys`
instances.  `u_main` (32 x 8, 1 KiB ring) runs two frames through writer ->
FIFO -> ODMA -> native UI DDR; all 32 beats, frame_base/seq/eof and the
third-VS ring overflow are checked.  `u_fill` (32 x 8, 1 MiB ring) fills the
512-entry FIFO (DMA held off), checks full, then drains a 32-descriptor ODMA
chain and checks empty plus all 512 beats.  PASS checks=560 errors=0.
OOC: 468 LUT + 171 ALU, 996 FF, 8 BSRAM; cmos_pclk 129.538 MHz,
dma_clk 228.741 MHz.

### 4.23 P8-04 `eits_p10_preprocess.v`

Streaming ROI/preprocess engine with the APB register block decoded by the
P10 top at `CSR_BASE + 0x100` (`PRE_CTRL/SRC/DST/SHAPE/CROP/SCALE/HOMO[8]/
STATUS/DONE`).  Read master = arbiter client 2 (8-beat source-row bursts,
1-beat plate scratch samples); write master = client 3 (32-byte CHW beats).
Implements the frozen algorithms of `INTEGRATION_ADDENDUM.md` section 17:

- coarse 640 x 384: RGB565 -> RGB888 bit replication, half-pixel Q0.8
  bilinear, one RNE, pad 128, S8 = U8 ^ 0x80, CHW 3 x 384 x 640;
- helmet 96 x 96: nearest at the pixel centre, pad 128, 3 x 96 x 96;
- plate 192 x 128: nearest + pad intermediate, then Q16.16 homography
  nearest; pass 1 writes a 32-byte-per-pixel scratch at `PRE_DST +
  0x0002_0000`, pass 2 reads it back and writes the CHW tensor;
- OCR 160 x 32: gray `(77R + 150G + 29B + 128) >> 8`, nearest, pad 128,
  1 x 32 x 160.

The pixel path has registered extraction and accumulator stages; the row
geometry has a five-stage pipeline; the homography divider is a 48-bit
signed RNE restoring divider with a final rounding stage.  `PRE_STATUS`
follows the section-17 bit map ([11:8] MODEL, [15:12] PHASE).  Functional
TB `tb/tb_eits_p10_preprocess.v` (DDR client-2/3 model, source frame from
`tools/gen_preprocess_vectors.py`, five runs: coarse, helmet, plate identity,
plate perspective, OCR, plus four config-error cases): PASS checks=28692
errors=0, every written 32-byte beat bit-exact.  Integration TB
`tb/tb_eits_p10_cam_preprocess.v` (1280 x 720 camera -> writer -> FIFO ->
ODMA -> DDR -> preprocess -> tensor): PASS checks=80647 errors=0, camera
frame 57,600 beats and tensor 23,040 beats bit-exact.

OOC: 12,585 LUT + 1,512 ALU, 16,655 FF, 25 BSRAM, 20 MULTALU27X18 +
5 MULT12X12 + 10 MULT27X36 + 1 MULTADDALU12X12, **75.151 MHz**, slack
-3.307 ns.  Waiver W-P10-PREPROCESS: the remaining path is the nearest-LUT
index/read into `p_cache_miss` and the 48-bit homography divider; the block
is safe at 50 MHz (the P10 top should run preprocess at 100/2 MHz with an
async/client wrapper, or add the registered LUT read + one setup stage to
reach 100 MHz before TOP_READY).  This is a timing waiver, not a functional
failure.

## 5. Bus and reset rules

- One clock per module; synchronous active-low reset `rst_n`.
- Reset only control state; payload/BSRAM validity is separate.
- No combinational path across clock domains; 2-FF/toggle/Gray/async FIFO.
- Valid/ready: producer holds data stable while valid and !ready.
- All P10 modules are Verilator `-Wall` clean (no waivers) and Yosys
  `hierarchy/check` clean at Phase 1.


## 6. CR-P0 status (2026-11-10)

| CR | Status | Evidence |
|---|---|---|
| CR-P0-01 APB host window | **DONE** | host TB 269 checks; OOC CSR 122.588, sequencer 122.741, top 108.640 MHz |
| CR-P0-03 RQ r2 | **DONE** | r2 TB 1202 checks (STALLS=0/1); add_gen TB 85; OOC r2 122.000, add_gen 120.397 MHz |
| CR-P0-02 rev B async FIFO | **DONE** | 715 checks PASS; OOC 76 LUT / 87 FF / 8 BSRAM / 272.331 MHz wclk |
| CR-P0-02 rev B camera ring writer | **DONE** | 117 checks PASS; OOC 396 LUT / 910 FF / 129.105 MHz |
| CR-P0-05 integration records | **READY** | addendum + 84-node generator (110,720 B, SHA ca2052a3...) + loader TB 1551 checks + lint 0 + OOC 138.176 MHz |
| P8-04 camera CDC bridge | **READY** | 560 checks PASS; OOC 468 LUT / 996 FF / 8 BSRAM / 129.538 MHz cmos / 228.741 MHz dma |
| CR-P0-02 rev B P8-04 preprocess | **DONE** | preprocess TB 28,692 checks bit-exact (4 models + perspective); cam->FIFO->ODMA TB 560; camera->preprocess integration 80,647; lint/Yosys 0; OOC 108.640 MHz (`W-P10-PREPROCESS` closed in S3) |
| CR-P0-04 P10 top | **IMPLEMENTED (TIMING/NON-CONV OPEN)** | `eits_soc_top_p10.v` + `eits_p10_engine_island.v` implemented and run through whole-chip synthesis (`20261112_1108_clean`) and P&R (`impl_p10/20261112_1108_pnr/`); conv-only 4-node smoke PASS (`tb_eits_p10_engine`, 2,844 checks); non-conv ADD/UP2X/MEAN2/LIF and 50 MHz timing closure remain open |
| Quick fixes | **DONE** | `rtl.f`/`tb.f` added and compile clean; filelist duplicates removed; INTERFACE 4.9 duplicate removed; docs updated |

## 7. Evidence (Phases 1-3 + CR-P0-01/03)

See `syn/SUMMARY.md`. Evidence is in `/tmp/eits_p10_phase1/` and
`/tmp/eits_p10_phase2_*`: P8-01 checks=38, P8-03 checks=108, P8-05 checks=50, P8-02 checks=15, top smoke checks=12, P8-06 checks=109,
P8-07 checks=7454, P8-08 checks=521; CR-P0-01 host 269; CR-P0-03 r2 1202;
camera ring writer 117; async FIFO 715; P8-04 cam CDC 560, preprocess 28,692, cam->preprocess 80,647; lint/Yosys clean. OOC Fmax: CSR 110.38,
DDR arb 102.81, drain 114.33, sequencer 118.82, top 111.01, mean6 144.61,
mean2 135.85, traffic 148.99, spool 116.26 MHz; add_gen 81.39 MHz is a
documented pinned-RQ waiver.

## 8. S3, Phase 12 (WP1–WP8), Phase 13 and C3 additions (2026-11-11 .. 2026-11-12)

### 8.1 `eits_p10_conv_parent`

Compact P10 parent adapter (CR-P0-05 (a)/(b)). Same phases and handshake as the canonical parent without the run-time
proof/release checkers (the bundle is checked by `tools/gen_p10_records.py --check --check-identity-overlay`). IDLE:
`setup_ready`=1; `setup_valid && proof_valid` (a one-cycle pulse is enough, the inputs may change afterwards) latches the
3312-bit command and `proof_record[1709:1698]` (plane_words, so the tile-patched proof must be presented); `setup_valid`
without `proof_valid` raises the sticky `fault`. CMD: `conv_cmd_valid` until `conv_cmd_ready`. PLAN: a DENSE command
(conv_kind=0; layout 0 DENSE S8, or layout 1 DENSE S1 when command bit 1898 `dense_packed_s1` is set) emits one 285-bit
PLAN record per (pixel, K block), pixels*K records in raster order, advancing on `conv_plan_valid && conv_plan_ready`:
`{tail, s1, selector, row_b, row_a, depth_b, depth_a, index, source_lease, source_generation, job, plan_base}` with
index=(py*tile_w+px)*K+k, tail=(k==K-1)?last_k_mask:16'hFFFF, word_a=2*k*plane_words+py*words_row+(s1?px>>4:px>>1),
word_b=word_a+plane_words, row/depth=word[9:0]/[11:10] zeroed when its half of tail is 0, selector=s1?px[3:0]:px[0],
s1=command bit 1898; `conv_plan_valid` falls in the cycle after the last record. Non-DENSE kinds emit no PLAN record.
DONE waits for `conv_done_valid`; RET holds `release_ready` until `release_valid`; `setup_ready` is high only in IDLE
(RTL Plan F9). Ports are the subset of `eits_conv_parent_adapter` used by `eits_conv_tile_controller` plus `fault`.
Equivalence with the canonical parent on all 70 conv nodes (template, last tile, last group, S1/edge8 flips), exhaustive
tile shapes and random legal commands: `tb/tb_eits_p10_conv_parent.v` (`+VECDIR=<gen_p10_records --hex-dir>`),
`tools/run_conv_parent_tb.sh`.

### 8.2 `eits_engine_top_full` (Phase 12 WP8 + C3 full engine)

- 19-port top module (`clk`, `rst_n`, APB slave `psel/penable/pwrite/paddr[11:0]/pwdata/prdata/pready/pslverr`,
  legacy `host_*`, 256-bit read master `mem_rd_*`, 256-bit write master `mem_wr_*`, output ring `ring_*`,
  status/IRQ `irq/irq_done/irq_fault/irq_watchdog/plic_irq[7:0]/fault_info[14:0]/cur_node[7:0]/score_done[83:0]/score_busy[83:0]/score_fault[83:0]/owner_status[31:0]/head_count[7:0]`).
- Internally integrates:
  - `eits_p10_sequencer` (`u_seq`: `eits_p10_prog_store` + `eits_p10_csr` with `0x098 PERF_IDX` / `0x09C PERF_DATA`)
  - `eits_p10_dp_reset` (`u_dpr`: 8-cycle datapath reset pulse on `CTRL.SOFT_RESET` or `rst_n`)
  - `eits_p10_node_exec` (`u_nx`: 4-cursor `L/X/R/C` tile/group scheduler, record patching, dynamic binding record assembly)
  - `eits_p10_record_loader` (`u_rl`: R0 read requester)
  - `eits_p10_weight_loader` (`u_wl`: R1 read requester -> canonical `eits_weight_bank` `u_wb` + `params_g12` stream)
  - `eits_p10_source_loader` (`u_sl`: R2 read requester -> `eits_p10_source_hub_c3` `u_sh` with `eits_p10_dw_row_formatter_c3`)
  - `eits_p10_conv_parent` (`u_par`) -> `eits_conv_tile_controller` (`u_tc`) -> `eits_shared_numeric_domain` (`u_nd`) -> `eits_output_store` (`u_os`)
  - `eits_p10_tensor_writer` (`u_tw`: W0 S8 CHW tensor writer + W1 `eits_p10_head_writer` v2 head record writer)
  - `eits_p10_nonconv_exec` (`u_nc`: R3/W2 MEAN36 + SPIKE pack implemented; ADD/UP2X/MEAN2/LIF currently raise `0x02`)
  - `eits_p10_ddr_mux` (`u_dm`: 5-read / 4-write engine sub-bus mux to single `mem_rd_*` / `mem_wr_*` engine master)
- Verified by `tb/tb_eits_p10_engine.v` (`PASS checks=2844 errors=0`: helmet 2-node conv+head chain bit-exact against golden, OCR STEM+DW+PW+HEAD 4-node chain, and fault/reset recovery).

### 8.3 Phase 12 Engine Sub-Blocks (`WP1..WP6`)

- `eits_p10_ddr_mux.v` + `eits_p10_dp_reset.v`: 5-read (`R0..R4`) / 4-write (`W0..W3`) engine DDR sub-bus mux with 16-beat R0 absorb FIFO, 4 KiB boundary splitting, and abort/orphan draining (`TB_P10_DDR_MUX: PASS`).
- `eits_p10_weight_loader.v`: loads 192-byte weight rows into `eits_weight_bank` (raw write port, 24 × 64-bit sub-writes per row) and streams 144-byte `params_g12` group records (`TB_P10_WEIGHT_LOADER: PASS`).
- `eits_p10_source_loader.v` + `eits_p10_source_loader_slot.v`: 2-slot tile/halo loader from the 4-KiB-paged DDR tensor heap into the two 64 KiB source pools (`DENSE_S8`, `DENSE_S1`, `DW_S8`, `STEM_S8`, `OCR_S8`; `TB_P10_SOURCE_LOADER: PASS`, `TB_P10_SOURCE_LOADER_FLOW: PASS`).
- `eits_p10_tensor_writer.v` + `eits_p10_head_writer.v`: drains `eits_output_store`, writes S8 CHW planes on W0 and v2 head records (`magic 0x45484452`, `version 2`, 256-bit/cycle parallel CRC-32 `0xEDB88320`, ring-full backpressure with heartbeat every 64 cycles) on W1 (`TB_P10_TENSOR_WRITER: PASS`, `TB_P10_HEAD_WRITER: PASS`).
- `eits_p10_node_exec.v`: 4-cursor (`L` source load, `X` tile execute, `R` output drain, `C` store claim) node orchestrator (`TB_P10_NODE_EXEC: PASS`).
- `eits_p10_nonconv_exec.v`: non-conv executor on R3/W2 supporting `MEAN36` (`eits_p10_mean6x6_frontend` + `eits_mean_vector`) and `SPIKE` (`S8 > 0 -> 1-bit` pack); `ADD`, `UP2X`, `MEAN2`, and `LIF` currently raise `0x02` pending Phase-2 datapath completion (`TB_P10_NONCONV_EXEC: PASS`).

### 8.4 Phase 13 SoC Integration Modules (`MM`, `RG`, `src/rtl_soc/`)

- `src/rtl_soc/eits_soc_top_p10.v` + `src/rtl_soc/eits_p10_engine_island.v`: full-chip P10 SoC top and engine island (`ENGINE_MHZ = 50`).
- `eits_p10_ddr_hub.v`, `eits_p10_ahb64_bridge_rc.v`, `eits_p10_ddr_h_guard.v`: 5-client DDR hub combining VFB display read (client 0), VFB/camera write mux (client 1), PRE/engine read-write mux (clients 2/3, with overlap witness sticky bit), and CPU AHB64 range-checked bridge (client 4, `0x0010_0000..0x3FFF_FFFF`).
- `eits_p10_eng_xing.v`, `eits_p10_xfifo_a.v`, `eits_p10_xfifo_s.v`: synchronous (`SYNC_CLOCKS=1` at 2:1 `100:50 MHz`) / asynchronous engine-to-DDR crossing FIFOs in flip-flops (0 BSRAM).
- `eits_p10_camring.v`: camera raw ring subsystem wrapping `eits_p10_cam_ring_writer`, `eits_p10_async_fifo` (8 BSRAM), and a dedicated DMA write requester to `eits_p10_ddr_hub` with frame discard/resync on overflow.
- `eits_p10_apb_dec.v`, `eits_p10_regs_camr.v`, `eits_p10_regs_outr.v`, `eits_p10_regs_traf.v`, `eits_p10_regs_ddrx.v`, `eits_p10_regs_irqx.v`, `eits_p10_rst_rep.v`: APB sub-block decoder, ring/traffic/DDR/IRQ CSR blocks, and reset tree replicator.

### 8.5 C3 Area-Reduced Variants

- `eits_p10_dw_row_formatter_c3.v` + `eits_p10_source_hub_c3.v`: replaces the 18,432-FF `tap_flat` mux in `eits_dw_row_formatter` with a 1-cycle pre-read state (`S_TAP`, 288-bit row register, saving ~35k LUT and ~18k FF) while preserving the exact canonical port/cycle contract towards `eits_conv_tile_controller`.

### 8.6 File lists

- `rtl.f` contains the complete 93-file P10 + canonical RTL set (53 P10 files + 40 canonical files); `tb.f` contains `rtl.f` plus all 47 unit TBs in `src/rtl_p10/tb/` (`tb_engine.f` holds `tb/tb_eits_p10_engine.v`).
- `engine.f` and `filelist.f` are `-f rtl.f` aliases. BSRAM/primitive simulation uses `$GOWIN/simlib/gw5a/prim_sim.v`.
