/*
 * vid.h - V2 video block driver (VID slot 0xE803_0000, hardware/fpga/soc/VID_CSR_V2.md): identity and
 * DDR3-shell verdicts, the PRBS loopback test, the per-second status line, the UART demo key and the
 * LED map of the V2A / V2B demo bitstreams (HDMI + DDR3 + camera).
 *
 * Compiled only with -DEITS_V2_VID=1 (make EITS_V2_VID=1, image eits_smoke_v2.bin); without it this
 * header defines EITS_WITH_VID 0 and nothing else, so the V0 and V1 images stay byte-identical.
 * The V2 image contains the V1 camera code too (the V2 bitstreams carry the CAM slot).
 *
 * Facts this driver relies on (VID_CSR_V2.md, the contract shared with the RTL):
 *   - the slot exists only when SYS.FEATURES[1] (DDR3) and [3] (HDMI) are set; a V0 / V1 bitstream answers
 *     every access with an AHB ERROR (the core traps), so presence is decided from SYS.FEATURES, never by
 *     probing; inside the slot unmapped offsets read 0 and writes to RO registers are ignored;
 *   - CTRL is the only register that is written: SRC_MODE [1:0], LOOP_EN [2], CLR [3] (a pulse that clears
 *     the sticky bits and the counters, reads 0) and MON_EN [4]; always read-modify-write, CLR only in a
 *     write of its own intent;
 *   - the source select is sampled once per frame, so a SRC_MODE write shows up in STATUS.ACTIVE_SRC at the
 *     next frame start and in the VFB path a few frames later (triple buffer);
 *   - every wait is bounded (ms counter AND mcycle), a dead block can never hang the firmware.
 */
#ifndef EITS_VID_DRIVER_H
#define EITS_VID_DRIVER_H

#include <stdint.h>
#include "eits_regs.h"
#include "eits_cam.h"

#if defined(EITS_V2_VID) && (EITS_V2_VID + 0 != 0)
#define EITS_WITH_VID 1
#else
#define EITS_WITH_VID 0
#endif

#if EITS_WITH_VID

#if !EITS_WITH_CAMERA
#error "EITS_V2_VID=1 needs the camera code of the V1 image (-DEITS_V1_CAMERA=1; the Makefile adds it)"
#endif

/* DDR3 shell: lock 2 ms + PLL init ~13 ms + calibration (timeout 250 ms in the SHELL sequencer), one
 * restart cycle ~0.4 s: the V0 / V1 sections have normally given it seconds before the wait starts */
#ifndef EITS_VID_SHELL_TIMEOUT_MS
#define EITS_VID_SHELL_TIMEOUT_MS  3000u
#endif
/* loopback / source window: frames counted after the CLR (59.93 Hz: 8 frames = 134 ms) */
#ifndef EITS_VID_LOOP_FRAMES
#define EITS_VID_LOOP_FRAMES       8u
#endif
/* frames that must leave the VFB after a source change before the window starts (triple buffer + select
 * sampled at the next frame start) */
#ifndef EITS_VID_SETTLE_FRAMES
#define EITS_VID_SETTLE_FRAMES     6u
#endif
/* after CTRL.CLR the counters read stale values for the length of a clock-domain handshake: wait this long
 * (>> the ~1 us of the handshakes, << one 16.7 ms frame) before taking the frame baselines */
#ifndef EITS_VID_CLR_SETTLE_MS
#define EITS_VID_CLR_SETTLE_MS     2u
#endif
/* STATUS.ACTIVE_SRC must follow SRC_MODE within this time (the select is sampled once per 16.7 ms frame) */
#ifndef EITS_VID_SRC_TIMEOUT_MS
#define EITS_VID_SRC_TIMEOUT_MS    250u
#endif
/* one frame wait (settle or window) gives up after this time (the frames come every 16.7 ms) */
#ifndef EITS_VID_FRAME_TIMEOUT_MS
#define EITS_VID_FRAME_TIMEOUT_MS  1500u
#endif

/* reasons (0 = PASS); vid_why_name() gives the word that is printed after "reason=" */
#define VID_OK                0
#define VID_E_NO_VID          1    /* bitstream without the VID block (SYS.FEATURES) */
#define VID_E_ID              2    /* VID.ID is not "VID1" */
#define VID_E_CAPS            3    /* VID.CAPS.engine disagrees with SYS.FEATURES.engine_slice */
#define VID_E_SHELL_TIMEOUT   4    /* the DDR3 shell did not reach RUN in time */
#define VID_E_NO_TMDS         5    /* TMDS lock / DVI release missing: no pixel clock, nothing to measure */
#define VID_E_SHELL_NOT_RUN   6    /* the DDR3 shell is not in RUN, the VFB path cannot work */
#define VID_E_NO_SWITCH       7    /* STATUS.ACTIVE_SRC did not follow SRC_MODE */
#define VID_E_NO_FRAMES       8    /* VOUT_FRAMES did not advance */
#define VID_E_NO_INPUT        9    /* VIN_FRAMES did not advance */
#define VID_E_MISMATCH        10   /* the hardware comparator counted a mismatch */
#define VID_E_STICKY          11   /* an error bit of STICKY is set */
#define VID_E_NO_MATCH        12   /* the comparator never counted a match */
#define VID_E_CRC             13   /* CRC_IN != CRC_OUT although every PRBS frame is identical */
#define VID_E_CAM_DOWN        14   /* camera not configured / no PCLK */
#define VID_E_WRONG_SRC       15   /* the active source is not the one that was selected */

/* a snapshot of the register file (one read each, not one coherent instant) */
typedef struct {
    uint32_t id, caps, ctrl, status, sticky, diag, t_lock, t_calib;
    uint32_t vin, vout, crc_in, crc_out, loop;
} vid_regs_t;

/* result of the bounded wait for shell RUN */
typedef struct {
    int        ok;
    uint32_t   waited_ms;
    vid_regs_t r;             /* last snapshot */
} vid_shell_t;

/* one measurement window: source selected, settled, CLR, then EITS_VID_LOOP_FRAMES frames */
typedef struct {
    int      why;             /* VID_OK or the reason the window could not be measured / judged */
    uint32_t vin_d, vout_d;   /* frames counted inside the window */
    uint32_t matches, mismatches;
    uint32_t sticky_before;   /* STICKY just before the CLR (what happened until the window started) */
    uint32_t sticky;          /* STICKY at the end of the window */
    uint32_t status, crc_in, crc_out;
} vid_win_t;

/* ---- pure helpers (host-tested without hardware) ---- */
int         vid_slot_present(uint32_t sys_features);               /* SYS.FEATURES says the VID slot exists */
const char *vid_state_name(uint32_t shell_state);                  /* SHELL sequencer state, "?" if unknown */
const char *vid_cause_name(uint32_t cause);
const char *vid_active_name(uint32_t active);                      /* STATUS.ACTIVE_SRC: BARS / PRBS / CAMERA */
const char *vid_mode_name(uint32_t mode);                          /* SRC_MODE: AUTO / BARS / PRBS / CAMERA */
const char *vid_why_name(int why);
uint32_t    vid_auto_active(uint32_t status);                      /* source SRC_MODE=AUTO selects for this STATUS */
uint32_t    vid_active_for_mode(uint32_t mode, uint32_t status);   /* STATUS.ACTIVE_SRC value a mode must show */
uint32_t    vid_ms_x100(uint32_t ticks50mhz);                      /* 50 MHz ticks -> hundredths of a millisecond */
uint32_t    vid_led_word(uint32_t status, uint32_t sticky, int fw_fail, unsigned hb);   /* SYS.LED value, override on */
int         vid_loop_judge(const vid_win_t *w, uint32_t want_frames);   /* PRBS loopback window -> reason */
int         vid_cam_judge(const vid_win_t *w, uint32_t want_frames);    /* CAMERA window -> reason */

/* ---- bus access (ae350_soc.h comes in through eits_regs.h) ---- */
static inline uint32_t vid_rd(uint32_t off)             { return mmio_rd32(EITS_VID_BASE + off); }
static inline void     vid_wr(uint32_t off, uint32_t v) { mmio_wr32(EITS_VID_BASE + off, v); }

void vid_read(vid_regs_t *r);
/* the engine slot may be touched: SYS.FEATURES.engine_slice and (when the VID slot exists) VID.CAPS.engine
 * agree that the engine is real; a V2A bitstream has a stub there that answers AHB ERROR to most offsets */
int  vid_has_engine(uint32_t sys_features);
int  vid_wait_shell(vid_shell_t *s);                               /* bounded wait for STATUS.SHELL_RUN */

/*
 * The V2 section of the smoke test: VID-ID, VID-SHELL, VID-LOOP (PRBS through the VFB, SRC_MODE restored
 * to AUTO, LOOP_EN off) and VID-RESULT. Prints the lines, counts NOTE lines in *notes, returns 1 when every
 * step PASSed. A step that could not run because an earlier one failed is printed as SKIP and counts as a
 * failure.
 */
int  vid_section(uint32_t sys_features, unsigned *notes);

void vid_print_status(void);        /* "VID: id=... caps=... status=... sticky=... vin vout crcin crcout loop tlock tcalib" */
void vid_print_perf(const char *when);   /* "VID-PERF: when=<when> 040=.. .. 07c=.." 16 raw words (layout owned by the RTL), only when CAPS.perf */
int  vid_demo_step(void);           /* UART key 'v': next of BARS -> PRBS -> CAMERA -> AUTO, prints "VID-SRC:"; 1 = PASS */
void vid_demo_reset(void);          /* the next vid_demo_step() selects BARS */

#endif /* EITS_WITH_VID */
#endif /* EITS_VID_DRIVER_H */
