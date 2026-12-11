/*
 * eits_cam.h - V1-lite camera front-end (CAM slot 0xE802_0000, CAM_CSR_V1.md): bring-up,
 * one-frame capture, buffer read-back, gray conversion, ASCII preview, optional PGM dump and
 * the frame -> engine job with a small filter bank.
 *
 * Compiled only with -DEITS_V1_CAMERA=1 (make EITS_V1_CAMERA=1); without it this header
 * defines EITS_WITH_CAMERA 0 and nothing else, so the V0 image is unchanged.
 *
 * Bus facts this driver relies on (CAM_CSR_V1.md, rtl/eits_cam_csr.v, sim/tb_cam.v):
 *   - CTRL: every write stores bit 0 into CAM_EN, so ARM is always written as CTRL = 0x3
 *     (CAM_EN | ARM), never alone; ARM works only in the RUN power state and while no
 *     capture is busy, otherwise it is silently ignored;
 *   - a capture runs from the VSYNC rising edge after ARM to the next one (one frame);
 *     CAP_DONE (STATUS[17]) is cleared by an accepted ARM and held until the next one;
 *   - BUF word k holds {pixel 2k+1, pixel 2k} (RGB565), pixel index = row * 160 + col,
 *     k = 0..7199; k >= 7200 and every write outside CTRL give an AHB ERROR (never done here);
 *   - CAP_SUM is the 32-bit sum of the 16-bit words that were stored (14400 for a full frame);
 *   - the buffer is only meaningful after CAP_DONE.
 * Never touch the CAM slot when SYS.FEATURES.camera = 0 (the V0 bitstream answers with ERROR).
 */
#ifndef EITS_CAM_DRIVER_H     /* not EITS_CAM_H: eits_regs.h defines EITS_CAM_H (image height) */
#define EITS_CAM_DRIVER_H

#include <stdint.h>
#include "eits_regs.h"
#include "eits_golden.h"

#if defined(EITS_V1_CAMERA) && (EITS_V1_CAMERA + 0 != 0)
#define EITS_WITH_CAMERA 1
#else
#define EITS_WITH_CAMERA 0
#endif

/* EITS_CAM_DUMP=1: send the 160x90 gray image as a binary PGM after a marker line */
#ifndef EITS_CAM_DUMP
#define EITS_CAM_DUMP 0
#endif

#if EITS_WITH_CAMERA

/* power sequencer ~45 ms + ~250 SCCB writes (simulation); a NACKed table is retried every ~1 s */
#ifndef EITS_CAM_CFG_TIMEOUT_MS
#define EITS_CAM_CFG_TIMEOUT_MS  3000u
#endif
/* a capture needs at most two frame times (one to find VSYNC, one to store) */
#ifndef EITS_CAM_CAP_TIMEOUT_MS
#define EITS_CAM_CAP_TIMEOUT_MS  2000u
#endif

/* return codes */
#define CAM_OK               0
#define CAM_E_ID           (-1)   /* CAM.ID is not "CAM1" */
#define CAM_E_CFG_ERROR    (-2)   /* STATUS.CFG_ERROR: a SCCB byte was not ACKed (no sensor / wrong wiring) */
#define CAM_E_CFG_TIMEOUT  (-3)   /* CFG_DONE never rose (sequencer stuck, no XCLK) */
#define CAM_E_NO_PCLK      (-4)   /* configured, but PCLK_ALIVE never rose (sensor not streaming) */
#define CAM_E_ARM          (-5)   /* ARM ignored (not in RUN, or still busy) */
#define CAM_E_CAP_TIMEOUT  (-6)   /* CAP_DONE never rose (no VSYNC) */
#define CAM_E_ABORT        (-7)   /* capture aborted: the camera left the RUN state */

/* stored image and its ASCII preview */
#define CAM_ART_W            40u
#define CAM_ART_H            22u
#define CAM_ART_RAMP         " .:-=+*#%@"      /* dark -> bright, 10 steps */
#define CAM_N_FILTERS        12u
#define CAM_WIN              4u                 /* kernels are 4 x 4 = 16 channels = one engine block */
#define CAM_WIN_X0           64u                /* 8 adjacent windows, 32 px wide, centred: (160-32)/2 */
#define CAM_WIN_Y0           43u                /* 4 rows, centred: (90-4)/2 */
#define CAM_JOB_CODE         0x90u              /* JOB_SUBMIT code of the camera job */

typedef struct {
    uint32_t id;
    uint32_t status;          /* last STATUS read */
    uint32_t frame_cnt;       /* FRAME_CNT after the wait */
    uint32_t pclk_khz;        /* PCLK_KHZ after the wait */
    uint32_t cfg_ms;          /* ms from the start of the wait until CFG_DONE (no error) was first seen */
    uint32_t pclk_ms;         /* ... until PCLK_ALIVE was first seen */
    uint32_t waited_ms;       /* total wait */
    uint8_t  cfg_error_seen;  /* CFG_ERROR was set at some poll */
    uint8_t  cfg_done_seen;
    uint8_t  alive_seen;
} cam_up_t;

typedef struct {
    uint32_t arm_status;      /* STATUS right after the ARM write */
    uint32_t status;          /* STATUS when CAP_DONE was seen */
    uint32_t cap_ms;          /* ms from ARM to CAP_DONE */
    uint32_t meas, count, dim, sum_hw, frame_cnt;
    uint32_t sum_fw;          /* recomputed from the 7200 words by cam_read_frame() */
} cam_cap_t;

/* One engine filter: a 4x4 kernel (row-major, 16 S8 weights) = one PE, its bias and requant */
typedef struct {
    const char *name;
    int8_t      w[CAM_WIN * CAM_WIN];
    int32_t     bias;
    uint32_t    m;
    uint8_t     sh;
} cam_filter_t;

int         cam_present(void);                       /* SYS.FEATURES.camera */
int         cam_bringup(cam_up_t *u);                /* CAM_OK or CAM_E_ID / CFG_ERROR / CFG_TIMEOUT / NO_PCLK */
int         cam_capture(cam_cap_t *c);               /* CTRL = 0x3, wait CAP_DONE, read the result registers */
void        cam_read_frame(cam_cap_t *c);            /* read BUF, fill the gray image, recompute the sum */
const char *cam_err_name(int rc);

uint8_t        cam_rgb565_to_gray(uint16_t px);      /* 8-bit gray, integer BT.601: (77R+150G+29B+128)>>8 */
const uint8_t *cam_gray(void);                       /* 160x90, row-major, valid after cam_read_frame() */
void           cam_gray_stats(const uint8_t *g, uint32_t *mn, uint32_t *mx, uint32_t *mean);
char           cam_ramp_char(uint8_t gray);
void           cam_ascii_row(const uint8_t *g, unsigned row, char *out);   /* CAM_ART_W chars + NUL */
void           cam_pgm_dump(const uint8_t *g);       /* raw "P5\n160 90\n255\n" + 14400 bytes via uart_putc */

const cam_filter_t *cam_filter(unsigned i);          /* i < CAM_N_FILTERS */

/* K=1 block, N=8 pixels: 8 adjacent 4x4 windows of the centre strip (S8 = gray - 128) x 12 filters */
void        cam_build_job(const uint8_t *gray, eits_job_t *job);

#endif /* EITS_WITH_CAMERA */
#endif /* EITS_CAM_DRIVER_H */
