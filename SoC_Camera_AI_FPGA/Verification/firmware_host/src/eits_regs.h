/*
 * eits_regs.h - register map of the EITS engine slice (ENGINE), the SYS block (V0),
 * the camera front-end (CAM, V1-lite) and the V2 video block (VID). Sources of truth:
 * hardware/fpga/soc/ENGINE_CSR_V0.md, CAM_CSR_V1.md and VID_CSR_V2.md. The RTL,
 * the testbenches (sim/) and this firmware must change together;
 * tools/check_regs.py re-reads the first two markdown files and tests/host_vid_check.c
 * re-reads VID_CSR_V2.md; `make host-test` fails when an offset, a field position or
 * a code in here no longer matches them.
 *
 * Conventions:
 *   EITS_ENG_<REG>              byte offset inside the ENGINE slot (0xE8000000)
 *   EITS_SYS_<REG>              byte offset inside the SYS slot    (0xE8010000)
 *   EITS_ENG_<REG>_<FLAG>       single-bit flag mask, e.g. EITS_ENG_STATUS_DONE
 *   EITS_ENG_<REG>_<FLD>_MASK   shifted mask of a multi-bit field, plus _SHIFT
 * All accesses are 32-bit, 4-byte aligned, single (see ae350_soc.h).
 */
#ifndef EITS_REGS_H
#define EITS_REGS_H

#include "ae350_soc.h"

#define EITS_ENGINE_BASE   AE350_EXTS_ENGINE_BASE      /* 0xE8000000 */
#define EITS_SYS_BASE      AE350_EXTS_SYS_BASE         /* 0xE8010000 */

/* ======================= ENGINE (0xE8000000, section 2) ======================= */
#define EITS_ENG_ID            0x000u   /* RO  0x4549_5453 "EITS" */
#define EITS_ENG_CTRL          0x004u   /* RW  */
#define EITS_ENG_STATUS        0x008u   /* RO  */
#define EITS_ENG_IRQ_STATUS    0x00Cu   /* W1C */
#define EITS_ENG_JOB_DESC      0x010u   /* RW  [31:5] descriptor address (V0: stored, unused) */
#define EITS_ENG_JOB_SUBMIT    0x014u   /* WO  job code != 0 submits the job */
#define EITS_ENG_JOB_DONE_ID   0x018u   /* RO  code of the job that just finished */
#define EITS_ENG_FAULT_INFO    0x01Cu   /* RO  */
#define EITS_ENG_CYCLES        0x020u   /* RO  clk_neural cycles of the last job */
#define EITS_ENG_VERSION       0x024u   /* RO  0x0000_0001 (V0) */
#define EITS_ENG_CAPS          0x028u   /* RO  */
#define EITS_ENG_CLK_INFO      0x02Cu   /* RO  [15:0] clk_neural in MHz */
#define EITS_ENG_CYCLE_CNT     0x030u   /* RO  free-running clk_neural counter */
#define EITS_ENG_ST_CFG        0x040u   /* RW  self-test configuration */
#define EITS_ENG_ST_STATUS     0x044u   /* RO  */

#define EITS_ENG_ID_VALUE      0x45495453u
#define EITS_ENG_VERSION_V0    0x00000001u

/* CTRL */
#define EITS_ENG_CTRL_ENABLE        (1u << 0)
#define EITS_ENG_CTRL_SOFT_RESET    (1u << 1)   /* self-clearing; also clears the sticky fault */
#define EITS_ENG_CTRL_IRQ_EN        (1u << 2)

/* STATUS: safe boundary = QUIESCENT & PSUM_OWNED & WEIGHT_OWNED & TEMPORAL_CLOSED */
#define EITS_ENG_STATUS_BUSY            (1u << 0)
#define EITS_ENG_STATUS_QUIESCENT       (1u << 1)
#define EITS_ENG_STATUS_PSUM_OWNED      (1u << 2)
#define EITS_ENG_STATUS_WEIGHT_OWNED    (1u << 3)
#define EITS_ENG_STATUS_TEMPORAL_CLOSED (1u << 4)
#define EITS_ENG_STATUS_GUARD_FAILED    (1u << 5)
#define EITS_ENG_STATUS_ENABLED         (1u << 6)
#define EITS_ENG_STATUS_DONE            (1u << 7)
#define EITS_ENG_STATUS_SAFE_MASK  (EITS_ENG_STATUS_QUIESCENT | EITS_ENG_STATUS_PSUM_OWNED | \
                                    EITS_ENG_STATUS_WEIGHT_OWNED | EITS_ENG_STATUS_TEMPORAL_CLOSED)

/* IRQ_STATUS (write 1 to clear) */
#define EITS_ENG_IRQ_STATUS_JOB_DONE    (1u << 0)
#define EITS_ENG_IRQ_STATUS_FAULT       (1u << 1)

/* JOB_DESC */
#define EITS_ENG_JOB_DESC_ADDR_MASK     0xFFFFFFE0u     /* [31:5] */

/* FAULT_INFO: [7:0] cause, [9:8] source, [12:10] slot, [14:13] kind (section 4) */
#define EITS_ENG_FAULT_INFO_CAUSE_SHIFT   0u
#define EITS_ENG_FAULT_INFO_CAUSE_MASK    0x000000FFu
#define EITS_ENG_FAULT_INFO_SOURCE_SHIFT  8u
#define EITS_ENG_FAULT_INFO_SOURCE_MASK   0x00000300u
#define EITS_ENG_FAULT_INFO_SLOT_SHIFT    10u
#define EITS_ENG_FAULT_INFO_SLOT_MASK     0x00001C00u
#define EITS_ENG_FAULT_INFO_KIND_SHIFT    13u
#define EITS_ENG_FAULT_INFO_KIND_MASK     0x00006000u

#define EITS_FAULT_NONE          0x00u
#define EITS_FAULT_MAC_COHERENCE 0x01u   /* slot 0 */
#define EITS_FAULT_RQ_COHERENCE  0x02u   /* slot 1 */
#define EITS_FAULT_CFG           0x03u   /* bad N_PIX/K, or submit while ENABLE=0 (slot 5) */
#define EITS_FAULT_TIMEOUT       0x04u   /* no progress for 4096 cycles */
#define EITS_FAULT_SUBMIT_BUSY   0x05u   /* submit while BUSY */

/* CAPS */
#define EITS_ENG_CAPS_SELFTEST_SLICE    (1u << 0)
#define EITS_ENG_CAPS_DMA_SEQ           (1u << 1)
#define EITS_ENG_CAPS_FULL_GRAPH        (1u << 2)
#define EITS_ENG_CAPS_N_PE_SHIFT        8u
#define EITS_ENG_CAPS_N_PE_MASK         0x0000FF00u
#define EITS_ENG_CAPS_K_MAX_SHIFT       16u
#define EITS_ENG_CAPS_K_MAX_MASK        0x000F0000u
#define EITS_ENG_CAPS_PIX_MAX_SHIFT     24u
#define EITS_ENG_CAPS_PIX_MAX_MASK      0x0F000000u

/* CLK_INFO */
#define EITS_ENG_CLK_INFO_MHZ_MASK      0x0000FFFFu

/* ST_CFG: [3:0] N_PIX-1, [6:4] K_BLOCKS-1, [8] RELU_ALL, [9] SKIP_RQ */
#define EITS_ENG_ST_CFG_NPIX_M1_SHIFT   0u
#define EITS_ENG_ST_CFG_NPIX_M1_MASK    0x0000000Fu
#define EITS_ENG_ST_CFG_KBLK_M1_SHIFT   4u
#define EITS_ENG_ST_CFG_KBLK_M1_MASK    0x00000070u
#define EITS_ENG_ST_CFG_RELU_ALL        (1u << 8)
#define EITS_ENG_ST_CFG_SKIP_RQ         (1u << 9)
#define EITS_ENG_ST_CFG_RW_MASK         0x0000037Fu     /* bits that exist (bit 7 is reserved) */

/* ST_STATUS: [0] done, [1] mac_err_any, [2] rq_err_any, [3] cfg_error, [15:8] pix_done */
#define EITS_ENG_ST_STATUS_DONE         (1u << 0)
#define EITS_ENG_ST_STATUS_MAC_ERR_ANY  (1u << 1)
#define EITS_ENG_ST_STATUS_RQ_ERR_ANY   (1u << 2)
#define EITS_ENG_ST_STATUS_CFG_ERROR    (1u << 3)
#define EITS_ENG_ST_STATUS_PIX_DONE_SHIFT 8u
#define EITS_ENG_ST_STATUS_PIX_DONE_MASK  0x0000FF00u

/* ---- windows (section 2) ---- */
#define EITS_ENG_BIAS_BASE      0x100u  /* BIAS[0..11]  RW S32,   lane i at +4*i */
#define EITS_ENG_RQ_M_BASE      0x140u  /* RQ_M[0..11]  RW [23:0] */
#define EITS_ENG_RQ_SH_BASE     0x180u  /* RQ_SH[0..11] RW [5:0]  (>55: lane error, output 0) */
#define EITS_ENG_SRC_BASE       0x200u  /* SRC    32 vectors x 16 B, RW */
#define EITS_ENG_WEIGHT_BASE    0x400u  /* WEIGHT 4 blocks x 12 PE x 16 B, RW */
#define EITS_ENG_RESULT_BASE    0x800u  /* RESULT 8 pixels x 0x80 B, RO */

#define EITS_ENG_BIAS(i)        (EITS_ENG_BIAS_BASE  + 4u * (i))
#define EITS_ENG_RQ_M(i)        (EITS_ENG_RQ_M_BASE  + 4u * (i))
#define EITS_ENG_RQ_SH(i)       (EITS_ENG_RQ_SH_BASE + 4u * (i))

/* SRC: vector v = pix*4 + blk (stride 4 even when K < 4); word w at 0x200 + 16*v + 4*w;
 * byte b of the word (little endian) = channel 16*blk + 4*w + b (S8). Broadcast to all PEs. */
#define EITS_ENG_SRC_VEC(pix, blk)   ((pix) * 4u + (blk))
#define EITS_ENG_SRC(v, w)           (EITS_ENG_SRC_BASE + 16u * (v) + 4u * (w))

/* WEIGHT: word w of PE p, block blk at 0x400 + 0xC0*blk + 0x10*p + 4*w;
 * byte b = weight of input channel 16*blk + 4*w + b of output lane p (S8). Shared by all pixels. */
#define EITS_ENG_WEIGHT(blk, p, w)   (EITS_ENG_WEIGHT_BASE + 0xC0u * (blk) + 0x10u * (p) + 4u * (w))

/* RESULT: pixel p at 0x800 + 0x80*p; fields at the offsets below inside that block */
#define EITS_ENG_RESULT_PIX(p)       (EITS_ENG_RESULT_BASE + 0x80u * (p))
#define EITS_RES_ACC(i)              (0x00u + 4u * (i))     /* S32 acc of lane i (incl. bias) */
#define EITS_RES_RQ8(j)              (0x30u + 4u * (j))     /* word j: lanes 4j..4j+3, lane 4j in byte 0 */
#define EITS_RES_RSVD_3C             0x3Cu                  /* reads 0 */
#define EITS_RES_SCALED32(i)         (0x40u + 4u * (i))     /* RNE result, not clamped to S8 */
#define EITS_RES_FLAGS_A             0x70u                  /* [11:0] mac_error, [27:16] rq_error */
#define EITS_RES_FLAGS_B             0x74u                  /* [11:0] scaled32_error */
#define EITS_RES_RSVD_78             0x78u                  /* reads 0 */
#define EITS_RES_RSVD_7C             0x7Cu                  /* reads 0 */
#define EITS_RES_FLAGS_A_MAC_SHIFT   0u
#define EITS_RES_FLAGS_A_RQ_SHIFT    16u
#define EITS_RES_FLAGS_B_S32_SHIFT   0u
#define EITS_RES_LANE_MASK           0x00000FFFu            /* 12 lanes */

/* ======================= SYS (0xE8010000, section 3) ======================= */
#define EITS_SYS_ID             0x00u   /* RO  0x5359_5331 "SYS1" */
#define EITS_SYS_BUILD          0x04u   /* RO  build number, decimal yyyymmdd */
#define EITS_SYS_CLK_INFO       0x08u   /* RO  [15:0] clk_neural MHz, [31:16] AHB/APB MHz (50) */
#define EITS_SYS_STATUS         0x0Cu   /* RO  */
#define EITS_SYS_SCRATCH0       0x10u   /* RW  */
#define EITS_SYS_SCRATCH1       0x14u   /* RW  */
#define EITS_SYS_LED            0x18u   /* RW  */
#define EITS_SYS_UPTIME         0x1Cu   /* RO  32-bit free-running counter at 50 MHz */
#define EITS_SYS_FEATURES       0x20u   /* RO  */

#define EITS_SYS_ID_VALUE       0x53595331u

#define EITS_SYS_CLK_INFO_NEURAL_MASK   0x0000FFFFu
#define EITS_SYS_CLK_INFO_AHB_SHIFT     16u
#define EITS_SYS_CLK_INFO_AHB_MASK      0xFFFF0000u

#define EITS_SYS_STATUS_PLL_AE350_LOCK  (1u << 0)
#define EITS_SYS_STATUS_PLL_NEURAL_LOCK (1u << 1)
#define EITS_SYS_STATUS_DDR_CALIB       (1u << 2)   /* V2: DDR3 shell RUN (VID_CSR_V2.md section 4); V0 / V1 read 0 */
#define EITS_SYS_STATUS_CAMERA_ALIVE    (1u << 3)   /* V1 / V2: camera PCLK alive; V0 reads 0 */

#define EITS_SYS_LED_VALUE_MASK         0x0000001Fu /* [4:0] */
#define EITS_SYS_LED_OVERRIDE           (1u << 8)   /* 1 = LED[4:0] overrides the diagnostic LEDs */
#define EITS_SYS_LED_RW_MASK            0x0000011Fu

#define EITS_SYS_FEATURES_ENGINE_SLICE  (1u << 0)
#define EITS_SYS_FEATURES_DDR3          (1u << 1)
#define EITS_SYS_FEATURES_CAMERA        (1u << 2)
#define EITS_SYS_FEATURES_HDMI          (1u << 3)

/* AHB/APB clock the SYS block must report (new 50 MHz profile) */
#define EITS_SYS_AHB_MHZ                50u

/* ======================= CAM (0xE8020000, CAM_CSR_V1.md) =======================
 * Camera DVP front-end V1-lite: OV5640 720p RGB565, one frame captured decimated by 8
 * into a 160 x 90 BSRAM buffer that the CPU reads through a register window.
 * Bus: 32-bit aligned; a write to anything but CTRL, a read of an undefined offset and a
 * read of BUF word k >= 7200 are answered with AHB ERROR. */
#define EITS_CAM_BASE           AE350_EXTS_CAM_BASE         /* 0xE8020000 */

#define EITS_CAM_ID             0x0000u   /* RO  0x4341_4D31 "CAM1" */
#define EITS_CAM_CTRL           0x0004u   /* RW  */
#define EITS_CAM_STATUS         0x0008u   /* RO  */
#define EITS_CAM_FRAME_CNT      0x000Cu   /* RO  VSYNC rising edges seen (free running, 32 bit) */
#define EITS_CAM_MEAS           0x0010u   /* RO  [15:0] max pixels per line, [31:16] lines of the captured frame */
#define EITS_CAM_CAP_SUM        0x0014u   /* RO  32-bit sum of every stored 16-bit RGB565 word of the frame */
#define EITS_CAM_CAP_DIM        0x0018u   /* RO  [15:0] = 160 (width), [31:16] = 90 (height) */
#define EITS_CAM_PCLK_KHZ       0x001Cu   /* RO  PCLK measured over 1 ms, kHz (0 = no PCLK) */
#define EITS_CAM_CAP_COUNT      0x0020u   /* RO  pixels stored (14400 for a full 1280 x 720 frame) */
#define EITS_CAM_BUF_BASE       0x1000u   /* RO  BUF window: word k at 0x1000 + 4*k, k = 0..7199 */
#define EITS_CAM_BUF(k)         (EITS_CAM_BUF_BASE + 4u * (k))
#define EITS_CAM_BUF_WORDS      7200u     /* valid k = 0..7199; k >= 7200 -> bus error */

#define EITS_CAM_ID_VALUE       0x43414D31u

/* CTRL: ARM only counts when written TOGETHER with CAM_EN = 1 (CTRL = 0x3), in the RUN state and
 * while no capture is busy; every CTRL write stores bit 0 into CAM_EN, so never write ARM alone. */
#define EITS_CAM_CTRL_CAM_EN    (1u << 0)
#define EITS_CAM_CTRL_ARM       (1u << 1)   /* self-clearing: capture one frame at the next VSYNC */
#define EITS_CAM_CTRL_RESTART   (1u << 2)   /* self-clearing: run the power / SCCB sequence again */
#define EITS_CAM_CTRL_CAPTURE   (EITS_CAM_CTRL_CAM_EN | EITS_CAM_CTRL_ARM)

/* STATUS */
#define EITS_CAM_STATUS_CFG_DONE        (1u << 0)
#define EITS_CAM_STATUS_CFG_ERROR       (1u << 1)   /* SCCB byte not ACKed */
#define EITS_CAM_STATUS_POWER_STATE_SHIFT 2u
#define EITS_CAM_STATUS_POWER_STATE_MASK  0x0000000Cu
#define EITS_CAM_STATUS_PCLK_ALIVE      (1u << 8)
#define EITS_CAM_STATUS_VSYNC_SEEN      (1u << 9)
#define EITS_CAM_STATUS_CAP_BUSY        (1u << 16)
#define EITS_CAM_STATUS_CAP_DONE        (1u << 17)  /* held until the next ARM */

#define EITS_CAM_PWR_PWDN       0u
#define EITS_CAM_PWR_RESET      1u
#define EITS_CAM_PWR_SETTLE     2u
#define EITS_CAM_PWR_RUN        3u

/* MEAS */
#define EITS_CAM_MEAS_MAXPIX_MASK       0x0000FFFFu
#define EITS_CAM_MEAS_LINES_SHIFT       16u
#define EITS_CAM_MEAS_LINES_MASK        0xFFFF0000u

/* CAP_DIM, geometry of the stored image and of the sensor mode of the SCCB table */
#define EITS_CAM_W              160u
#define EITS_CAM_H              90u
#define EITS_CAM_PIXELS         (EITS_CAM_W * EITS_CAM_H)   /* 14400 */
#define EITS_CAM_DECIM          8u                          /* every 8th pixel of every 8th line */
#define EITS_CAM_SENSOR_W       1280u
#define EITS_CAM_SENSOR_H       720u
#define EITS_CAM_CAP_DIM_W_MASK 0x0000FFFFu
#define EITS_CAM_CAP_DIM_H_SHIFT 16u
#define EITS_CAM_CAP_DIM_H_MASK 0xFFFF0000u

/* ======================= VID (0xE8030000, VID_CSR_V2.md) =======================
 * V2 video block: DDR3 sequencer ("shell") + Gowin VFB + HDMI TX + camera tap + loopback CRC test.
 * Present only in the V2A / V2B bitstreams (SYS.FEATURES[1] DDR3 and [3] HDMI set). Word accesses.
 * Unmapped offsets inside the slot read 0, writes to RO registers are ignored (no bus error), but the
 * slot does not exist in a V0 / V1 bitstream: there every access is an AHB ERROR (never probe it blind). */
#define EITS_VID_BASE           (AE350_EXTS_BASE + 3u * AE350_EXTS_SLOT_SIZE)   /* 0xE8030000 */

#define EITS_VID_ID             0x000u   /* RO  0x5649_4431 "VID1" */
#define EITS_VID_CAPS           0x004u   /* RO  */
#define EITS_VID_CTRL           0x008u   /* RW  reset value 0x10 */
#define EITS_VID_STATUS         0x00Cu   /* RO  */
#define EITS_VID_STICKY         0x010u   /* RO  cleared by CTRL.CLR */
#define EITS_VID_SHELL_DIAG     0x014u   /* RO  */
#define EITS_VID_T_LOCK         0x018u   /* RO  50 MHz ticks, por_ok -> qualified lock */
#define EITS_VID_T_CALIB        0x01Cu   /* RO  50 MHz ticks, por_ok -> fresh_calib */
#define EITS_VID_VIN_FRAMES     0x020u   /* RO  [15:0] */
#define EITS_VID_VOUT_FRAMES    0x024u   /* RO  [15:0] */
#define EITS_VID_CRC_IN         0x028u   /* RO  CRC-32 of the last frame at the VFB input */
#define EITS_VID_CRC_OUT        0x02Cu   /* RO  CRC-32 of the last frame at the VFB output */
#define EITS_VID_LOOP_CNT       0x030u   /* RO  [15:0] matches, [31:16] mismatches */
#define EITS_VID_PERF_BASE      0x040u   /* RO  PERF window 0x040..0x07C (16 words, layout owned by the RTL) */
#define EITS_VID_PERF_WORDS     16u
#define EITS_VID_PERF(i)        (EITS_VID_PERF_BASE + 4u * (i))

#define EITS_VID_ID_VALUE       0x56494431u

/* CAPS */
#define EITS_VID_CAPS_ENGINE    (1u << 0)   /* 1 = real engine (V2B), 0 = stub (V2A) */
#define EITS_VID_CAPS_SEQ_MIN   (1u << 1)   /* 1 = MIN sequencer, 0 = SHELL (predecessor) sequencer */
#define EITS_VID_CAPS_PERF      (1u << 2)   /* perf monitor present */
#define EITS_VID_CAPS_CASCADE   (1u << 3)   /* cascade TMDS PLL */

/* CTRL */
#define EITS_VID_CTRL_SRC_MODE_SHIFT 0u
#define EITS_VID_CTRL_SRC_MODE_MASK  0x00000003u
#define EITS_VID_CTRL_LOOP_EN        (1u << 2)
#define EITS_VID_CTRL_CLR            (1u << 3)   /* write-1 pulse: clears sticky bits and counters, reads 0 */
#define EITS_VID_CTRL_MON_EN         (1u << 4)
#define EITS_VID_CTRL_RESET_VALUE    0x00000010u /* SRC_MODE = AUTO, LOOP_EN = 0, MON_EN = 1 */
#define EITS_VID_CTRL_RW_MASK        0x0000001Fu /* bits that exist ([3] reads 0) */

#define EITS_VID_SRC_AUTO       0u   /* SRC_MODE values */
#define EITS_VID_SRC_BARS       1u
#define EITS_VID_SRC_PRBS       2u
#define EITS_VID_SRC_CAMERA     3u

/* STATUS */
#define EITS_VID_STATUS_RAW_LOCK        (1u << 0)
#define EITS_VID_STATUS_QUAL_LOCK       (1u << 1)
#define EITS_VID_STATUS_FRESH_CALIB     (1u << 2)
#define EITS_VID_STATUS_SHELL_RUN       (1u << 3)
#define EITS_VID_STATUS_SHELL_STATE_SHIFT 4u
#define EITS_VID_STATUS_SHELL_STATE_MASK  0x000000F0u
#define EITS_VID_STATUS_TMDS_LOCK_Q     (1u << 8)
#define EITS_VID_STATUS_DVI_RELEASED    (1u << 9)
#define EITS_VID_STATUS_CAM_CFG_DONE    (1u << 10)
#define EITS_VID_STATUS_CAM_PCLK_ALIVE  (1u << 11)
#define EITS_VID_STATUS_ACTIVE_SHIFT    12u
#define EITS_VID_STATUS_ACTIVE_MASK     0x00003000u

#define EITS_VID_ACT_BARS       0u   /* STATUS.ACTIVE_SRC values: 0 BARS, 1 PRBS, 2 CAMERA */
#define EITS_VID_ACT_PRBS       1u
#define EITS_VID_ACT_CAMERA     2u

/* shell_state codes (SHELL sequencer; the MIN sequencer uses a subset with RUN = 7) */
#define EITS_VID_SHELL_STATE_RUN 7u

/* STICKY */
#define EITS_VID_STICKY_VIN_FIFO_FULL   (1u << 0)
#define EITS_VID_STICKY_VOUT_FIFO_EMPTY (1u << 1)
#define EITS_VID_STICKY_LINE_BAD        (1u << 2)
#define EITS_VID_STICKY_OVERFLOW        (1u << 3)
#define EITS_VID_STICKY_SHELL_CAUSE     (1u << 4)
#define EITS_VID_STICKY_LEFT_RUN        (1u << 5)
#define EITS_VID_STICKY_LOOP_MISMATCH   (1u << 6)
#define EITS_VID_STICKY_RAW_UI          (1u << 7)
#define EITS_VID_STICKY_DDR_RST         (1u << 8)
#define EITS_VID_STICKY_PLL_STOP        (1u << 9)
/* firmware policy (not hardware): bits [7:0] are errors, bits [9:8] are vendor-behaviour observations */
#define EITS_VID_STICKY_ERR_MASK        0x000000FFu
#define EITS_VID_STICKY_INFO_MASK       0x00000300u

/* SHELL_DIAG */
#define EITS_VID_SHELL_DIAG_DETAIL_MASK  0x000000FFu
#define EITS_VID_SHELL_DIAG_CAUSE_SHIFT  8u
#define EITS_VID_SHELL_DIAG_CAUSE_MASK   0x00000F00u

/* LOOP_CNT */
#define EITS_VID_LOOP_MATCH_MASK        0x0000FFFFu
#define EITS_VID_LOOP_MISMATCH_SHIFT    16u
#define EITS_VID_LOOP_MISMATCH_MASK     0xFFFF0000u

/* VIN_FRAMES / VOUT_FRAMES */
#define EITS_VID_FRAMES_MASK            0x0000FFFFu

/* SYS.FEATURES bits that say "this bitstream has the VID slot" (V2A = 4'b1110, V2B = 4'b1111) */
#define EITS_VID_FEATURES_REQ   (EITS_SYS_FEATURES_DDR3 | EITS_SYS_FEATURES_HDMI)

#endif /* EITS_REGS_H */
