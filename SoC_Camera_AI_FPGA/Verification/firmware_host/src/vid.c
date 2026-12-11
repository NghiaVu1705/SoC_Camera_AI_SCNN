/*
 * vid.c - V2 video block driver, see vid.h and hardware/fpga/soc/VID_CSR_V2.md.
 * Everything here exists only with -DEITS_V2_VID=1.
 *
 * ---- What is judged, and how --------------------------------------------------------------------
 * VID-ID      VID.ID == "VID1" and VID.CAPS.engine == SYS.FEATURES.engine_slice (both come from the same
 *             HAS_ENGINE parameter of the top; a disagreement means a wrong or half-built bitstream).
 * VID-SHELL   STATUS.SHELL_RUN within EITS_VID_SHELL_TIMEOUT_MS; on a timeout the state, cause and detail of
 *             the sequencer are printed (they say where the DDR3 bring-up stopped).
 * VID-LOOP    PRBS through the VFB: SRC_MODE = PRBS (comparator still off), wait until STATUS.ACTIVE_SRC shows
 *             PRBS, let EITS_VID_SETTLE_FRAMES frames leave the VFB (the select is sampled once per frame and
 *             the VFB is a triple buffer: frames of the previous source are still in flight), then LOOP_EN and
 *             CLR in one write (the sticky bits and the counters restart there) and count EITS_VID_LOOP_FRAMES
 *             frames. PASS only if the comparator counted matches, no mismatch, no ERROR sticky bit
 *             (STICKY[7:0]; bits [9:8] are vendor-behaviour probes, they are reported as a NOTE) and
 *             CRC_IN == CRC_OUT (every PRBS frame is identical, so any two frames compare equal when DDR3 and
 *             VFB are healthy). Afterwards SRC_MODE = AUTO and LOOP_EN = 0 (with LOOP_EN left on, camera
 *             frames would be counted as mismatches).
 * Units: all waits poll once per millisecond of mcycle, bounded by the iteration count as well.
 */
#include "vid.h"

#if EITS_WITH_VID

#include "console.h"

#define CYCLES_PER_MS (AE350_CPU_CLK_HZ / 1000u)

_Static_assert((EITS_VID_STICKY_ERR_MASK & EITS_VID_STICKY_INFO_MASK) == 0u, "error and observation bits are disjoint");
_Static_assert(EITS_VID_LOOP_FRAMES >= 2u && EITS_VID_SETTLE_FRAMES >= 4u, "the window and the settle time need frames");

/* ------------------------------------------------------------------ pure helpers ---- */

int vid_slot_present(uint32_t sys_features)
{
    return (sys_features & EITS_VID_FEATURES_REQ) == EITS_VID_FEATURES_REQ;
}

/* SHELL sequencer encoding [FILE PRED/src/memory/eits_ddr_reset_ctrl.v:50-59]; the MIN sequencer uses a subset */
const char *vid_state_name(uint32_t st)
{
    static const char *const n[10] = { "SYSTEM_HOLD", "PLL_RESET_HOLD", "PLL_LOCK_WAIT", "CORE_RESET_HOLD",
                                       "CORE_RELEASE_WAIT", "CALIB_WAIT", "COMMON_RELEASE", "RUN",
                                       "CORE_RESTART_HOLD", "PLL_RESTART_HOLD" };

    return (st < 10u) ? n[st] : "?";
}

/* [FILE PRED/src/memory/eits_ddr_reset_ctrl.v:61-73] */
const char *vid_cause_name(uint32_t c)
{
    static const char *const n[13] = { "NONE", "MANUAL_RESTART", "PLL_LOCK_TIMEOUT", "PLL_LOSS", "DDR_START_TIMEOUT",
                                       "CALIB_TIMEOUT", "GENERATED_DDR_RST", "CALIB_LOSS", "ADAPTER_FAULT",
                                       "FABRIC_WATCHDOG", "ILLEGAL_STATE", "MEMORY_CLOCK_STOP",
                                       "DDR_HEARTBEAT_TIMEOUT" };

    return (c < 13u) ? n[c] : "?";
}

const char *vid_active_name(uint32_t a)
{
    static const char *const n[3] = { "BARS", "PRBS", "CAMERA" };

    return (a < 3u) ? n[a] : "?";
}

const char *vid_mode_name(uint32_t m)
{
    static const char *const n[4] = { "AUTO", "BARS", "PRBS", "CAMERA" };

    return n[m & 3u];
}

const char *vid_why_name(int why)
{
    switch (why) {
    case VID_OK:            return "ok";
    case VID_E_NO_VID:      return "no-vid";
    case VID_E_ID:          return "bad-id";
    case VID_E_CAPS:        return "caps-mismatch";
    case VID_E_SHELL_TIMEOUT: return "shell-timeout";
    case VID_E_NO_TMDS:     return "no-tmds";
    case VID_E_SHELL_NOT_RUN: return "shell-not-run";
    case VID_E_NO_SWITCH:   return "no-switch";
    case VID_E_NO_FRAMES:   return "no-frames";
    case VID_E_NO_INPUT:    return "no-input-frames";
    case VID_E_MISMATCH:    return "mismatches";
    case VID_E_STICKY:      return "sticky-error";
    case VID_E_NO_MATCH:    return "no-matches";
    case VID_E_CRC:         return "crc-differ";
    case VID_E_CAM_DOWN:    return "cam-not-alive";
    case VID_E_WRONG_SRC:   return "wrong-source";
    default:                return "?";
    }
}

/* AUTO: no DDR3 -> BARS; DDR3 and a configured, clocked camera -> CAMERA; otherwise the PRBS self-test pattern */
uint32_t vid_auto_active(uint32_t st)
{
    if (!(st & EITS_VID_STATUS_SHELL_RUN))
        return EITS_VID_ACT_BARS;
    if ((st & EITS_VID_STATUS_CAM_CFG_DONE) && (st & EITS_VID_STATUS_CAM_PCLK_ALIVE))
        return EITS_VID_ACT_CAMERA;
    return EITS_VID_ACT_PRBS;
}

uint32_t vid_active_for_mode(uint32_t mode, uint32_t st)
{
    switch (mode & 3u) {
    case EITS_VID_SRC_BARS:   return EITS_VID_ACT_BARS;
    case EITS_VID_SRC_PRBS:   return EITS_VID_ACT_PRBS;
    case EITS_VID_SRC_CAMERA: return EITS_VID_ACT_CAMERA;
    default:                  return vid_auto_active(st);
    }
}

uint32_t vid_ms_x100(uint32_t ticks)
{
    return ticks / 500u;                                /* 50 000 ticks = 1 ms, x100 */
}

/* bit0 firmware heartbeat, 1 DDR3 shell RUN, 2 HDMI up, 3 camera up, 4 error (sticky error bit or a FAIL verdict) */
uint32_t vid_led_word(uint32_t st, uint32_t sticky, int fw_fail, unsigned hb)
{
    uint32_t v = EITS_SYS_LED_OVERRIDE | (hb & 1u);

    if (st & EITS_VID_STATUS_SHELL_RUN)
        v |= 2u;
    if ((st & EITS_VID_STATUS_TMDS_LOCK_Q) && (st & EITS_VID_STATUS_DVI_RELEASED))
        v |= 4u;
    if ((st & EITS_VID_STATUS_CAM_CFG_DONE) && (st & EITS_VID_STATUS_CAM_PCLK_ALIVE))
        v |= 8u;
    if (fw_fail || (sticky & EITS_VID_STICKY_ERR_MASK))
        v |= 16u;
    return v;
}

/* PRBS loopback window. Order = what to look at first: no frames means nothing else is meaningful. */
int vid_loop_judge(const vid_win_t *w, uint32_t want)
{
    if (w->vout_d < want)
        return VID_E_NO_FRAMES;
    if (w->mismatches != 0u)
        return VID_E_MISMATCH;
    if (w->sticky & EITS_VID_STICKY_ERR_MASK)
        return VID_E_STICKY;
    if (w->matches == 0u)
        return VID_E_NO_MATCH;
    if (w->vin_d == 0u)
        return VID_E_NO_INPUT;
    if (w->crc_in != w->crc_out)
        return VID_E_CRC;
    return VID_OK;
}

/* CAMERA window: the comparator is off (camera frames never equal the delayed ones), so judge liveness and errors */
int vid_cam_judge(const vid_win_t *w, uint32_t want)
{
    const uint32_t st = w->status;

    if (!(st & EITS_VID_STATUS_CAM_CFG_DONE) || !(st & EITS_VID_STATUS_CAM_PCLK_ALIVE))
        return VID_E_CAM_DOWN;
    if (((st & EITS_VID_STATUS_ACTIVE_MASK) >> EITS_VID_STATUS_ACTIVE_SHIFT) != EITS_VID_ACT_CAMERA)
        return VID_E_WRONG_SRC;
    if (w->vout_d < want)
        return VID_E_NO_FRAMES;
    if (w->sticky & EITS_VID_STICKY_ERR_MASK)
        return VID_E_STICKY;
    if (w->vin_d == 0u)
        return VID_E_NO_INPUT;
    return VID_OK;
}

/* ------------------------------------------------------------------- bus level ---- */

void vid_read(vid_regs_t *r)
{
    r->id = vid_rd(EITS_VID_ID);
    r->caps = vid_rd(EITS_VID_CAPS);
    r->ctrl = vid_rd(EITS_VID_CTRL);
    r->status = vid_rd(EITS_VID_STATUS);
    r->sticky = vid_rd(EITS_VID_STICKY);
    r->diag = vid_rd(EITS_VID_SHELL_DIAG);
    r->t_lock = vid_rd(EITS_VID_T_LOCK);
    r->t_calib = vid_rd(EITS_VID_T_CALIB);
    r->vin = vid_rd(EITS_VID_VIN_FRAMES) & EITS_VID_FRAMES_MASK;
    r->vout = vid_rd(EITS_VID_VOUT_FRAMES) & EITS_VID_FRAMES_MASK;
    r->crc_in = vid_rd(EITS_VID_CRC_IN);
    r->crc_out = vid_rd(EITS_VID_CRC_OUT);
    r->loop = vid_rd(EITS_VID_LOOP_CNT);
}

int vid_has_engine(uint32_t features)
{
    if (!(features & EITS_SYS_FEATURES_ENGINE_SLICE))
        return 0;
    if (vid_slot_present(features) && !(vid_rd(EITS_VID_CAPS) & EITS_VID_CAPS_ENGINE))
        return 0;
    return 1;
}

int vid_wait_shell(vid_shell_t *s)
{
    const uint32_t t0 = cpu_cycles();
    int ok = 0;

    for (uint32_t ms = 0; ms <= EITS_VID_SHELL_TIMEOUT_MS; ms++) {
        if (vid_rd(EITS_VID_STATUS) & EITS_VID_STATUS_SHELL_RUN) {
            ok = 1;
            break;
        }
        cpu_wait_cycles(CYCLES_PER_MS);
    }
    s->ok = ok;
    s->waited_ms = (uint32_t)(cpu_cycles() - t0) / CYCLES_PER_MS;
    vid_read(&s->r);
    return ok;
}

/* CTRL read-modify-write: SRC_MODE and LOOP_EN are replaced, MON_EN is kept, CLR is never part of it */
static void set_mode(uint32_t mode, int loop_en)
{
    uint32_t c = vid_rd(EITS_VID_CTRL) & EITS_VID_CTRL_RW_MASK &
                 ~(EITS_VID_CTRL_SRC_MODE_MASK | EITS_VID_CTRL_LOOP_EN | EITS_VID_CTRL_CLR);

    c |= (mode << EITS_VID_CTRL_SRC_MODE_SHIFT) & EITS_VID_CTRL_SRC_MODE_MASK;
    if (loop_en)
        c |= EITS_VID_CTRL_LOOP_EN;
    vid_wr(EITS_VID_CTRL, c);
}

/*
 * LOOP_EN as wanted and CLR in ONE write: the window starts at this write, nothing before it is counted.
 * The clear crosses into the video / DDR clock domains and the counters come back through the snapshot
 * handshakes, so for a short time after the write the counters still read their old values: the frame
 * baselines must not be taken before that has settled (a stale baseline followed by the cleared counter
 * would look like ~65 000 frames in 16-bit modular arithmetic and end the window at once).
 */
static void start_window(int loop_en)
{
    uint32_t c = vid_rd(EITS_VID_CTRL) & EITS_VID_CTRL_RW_MASK & ~(EITS_VID_CTRL_LOOP_EN | EITS_VID_CTRL_CLR);

    if (loop_en)
        c |= EITS_VID_CTRL_LOOP_EN;
    vid_wr(EITS_VID_CTRL, c | EITS_VID_CTRL_CLR);
    cpu_wait_cycles(EITS_VID_CLR_SETTLE_MS * CYCLES_PER_MS);
}

static uint32_t active_of(uint32_t st)
{
    return (st & EITS_VID_STATUS_ACTIVE_MASK) >> EITS_VID_STATUS_ACTIVE_SHIFT;
}

static int wait_active(uint32_t want)
{
    for (uint32_t ms = 0; ms <= EITS_VID_SRC_TIMEOUT_MS; ms++) {
        if (active_of(vid_rd(EITS_VID_STATUS)) == want)
            return 1;
        cpu_wait_cycles(CYCLES_PER_MS);
    }
    return 0;
}

/* frames that left the VFB since the call started, waiting for `n` of them (bounded) */
static uint32_t wait_vout(uint32_t n)
{
    const uint32_t v0 = vid_rd(EITS_VID_VOUT_FRAMES) & EITS_VID_FRAMES_MASK;
    uint32_t d = 0u;

    for (uint32_t ms = 0; ms <= EITS_VID_FRAME_TIMEOUT_MS; ms++) {
        d = ((vid_rd(EITS_VID_VOUT_FRAMES) & EITS_VID_FRAMES_MASK) - v0) & EITS_VID_FRAMES_MASK;
        if (d >= n)
            break;
        cpu_wait_cycles(CYCLES_PER_MS);
    }
    return d;
}

/*
 * Select `mode` through the VFB (comparator still off), settle, then LOOP_EN + CLR in one write and count
 * EITS_VID_LOOP_FRAMES frames. The comparator is enabled only after the settle time so the frames of the
 * previous source that are still draining out of the triple buffer can never be counted as mismatches.
 * w->why stays VID_OK when the window was measured (the caller judges it), otherwise it is the reason the
 * measurement was impossible; the register values at the end are filled in either way. The mode is left
 * selected (the caller restores AUTO).
 */
static void src_window(uint32_t mode, int loop_en, vid_win_t *w)
{
    uint32_t vin0 = 0u;
    int based = 0;
    uint32_t st = vid_rd(EITS_VID_STATUS);

    *w = (vid_win_t){ 0 };
    w->sticky_before = vid_rd(EITS_VID_STICKY);
    if (!(st & EITS_VID_STATUS_TMDS_LOCK_Q) || !(st & EITS_VID_STATUS_DVI_RELEASED)) {
        w->why = VID_E_NO_TMDS;
    } else if (!(st & EITS_VID_STATUS_SHELL_RUN)) {
        w->why = VID_E_SHELL_NOT_RUN;
    } else {
        set_mode(mode, 0);
        if (!wait_active(vid_active_for_mode(mode, st))) {
            w->why = VID_E_NO_SWITCH;
        } else if (wait_vout(EITS_VID_SETTLE_FRAMES) < EITS_VID_SETTLE_FRAMES) {
            w->why = VID_E_NO_FRAMES;
        } else {
            w->sticky_before = vid_rd(EITS_VID_STICKY);     /* everything up to here, transition frames included */
            start_window(loop_en);
            vin0 = vid_rd(EITS_VID_VIN_FRAMES) & EITS_VID_FRAMES_MASK;
            based = 1;
            w->vout_d = wait_vout(EITS_VID_LOOP_FRAMES);
        }
    }
    w->status = vid_rd(EITS_VID_STATUS);
    w->sticky = vid_rd(EITS_VID_STICKY);
    if (based)
        w->vin_d = ((vid_rd(EITS_VID_VIN_FRAMES) & EITS_VID_FRAMES_MASK) - vin0) & EITS_VID_FRAMES_MASK;
    uint32_t lc = vid_rd(EITS_VID_LOOP_CNT);
    w->matches = lc & EITS_VID_LOOP_MATCH_MASK;
    w->mismatches = (lc & EITS_VID_LOOP_MISMATCH_MASK) >> EITS_VID_LOOP_MISMATCH_SHIFT;
    w->crc_in = vid_rd(EITS_VID_CRC_IN);
    w->crc_out = vid_rd(EITS_VID_CRC_OUT);
}

/* ------------------------------------------------------------------------ prints ---- */

static const char *pf(int ok)
{
    return ok ? "PASS" : "FAIL";
}

static const char *res(int ran, int ok)
{
    return !ran ? "SKIP" : ok ? "PASS" : "FAIL";
}

static void print_window(const vid_win_t *w)
{
    con_printf("vin=+%u vout=+%u matches=%u mismatches=%u sticky=0x%08x (before clear 0x%08x) crcin=0x%08x crcout=0x%08x",
               PU(w->vin_d), PU(w->vout_d), PU(w->matches), PU(w->mismatches), PU(w->sticky), PU(w->sticky_before),
               PU(w->crc_in), PU(w->crc_out));
}

/* vendor-behaviour probes (STICKY[9:8]) are not errors: say so once per run */
static void note_info_bits(uint32_t sticky, unsigned *notes)
{
    if (sticky & EITS_VID_STICKY_INFO_MASK) {
        (*notes)++;
        con_printf("NOTE: VID.STICKY observation bits set: ddr_rst_after_release=%u pll_stop_low_after_run=%u "
                   "(vendor-behaviour probes of the DDR3 sequencer, not counted as errors)\n",
                   PU((sticky & EITS_VID_STICKY_DDR_RST) != 0u), PU((sticky & EITS_VID_STICKY_PLL_STOP) != 0u));
    }
}

void vid_print_status(void)
{
    vid_regs_t r;

    vid_read(&r);
    con_printf("VID: id=0x%08x caps=0x%08x status=0x%08x sticky=0x%08x vin=%u vout=%u crcin=0x%08x crcout=0x%08x"
               " loop=%u/%u tlock=%u tcalib=%u shell=%s src=%s mode=%s\n",
               PU(r.id), PU(r.caps), PU(r.status), PU(r.sticky), PU(r.vin), PU(r.vout), PU(r.crc_in), PU(r.crc_out),
               PU(r.loop & EITS_VID_LOOP_MATCH_MASK), PU((r.loop & EITS_VID_LOOP_MISMATCH_MASK) >> EITS_VID_LOOP_MISMATCH_SHIFT),
               PU(r.t_lock), PU(r.t_calib),
               vid_state_name((r.status & EITS_VID_STATUS_SHELL_STATE_MASK) >> EITS_VID_STATUS_SHELL_STATE_SHIFT),
               vid_active_name(active_of(r.status)),
               vid_mode_name((r.ctrl & EITS_VID_CTRL_SRC_MODE_MASK) >> EITS_VID_CTRL_SRC_MODE_SHIFT));
}

/* The monitor clears ALL its statistics on CTRL.CLR, and its performance window is 2^26 dma_clk = 0.67 s, so the
 * loop test's own CLR would erase the history since RUN (skew, read latency, command efficiency: the vendor
 * characterisation data) before anybody reads it: the section prints it once BEFORE the CLR (when = "pre-clear"),
 * once after the window and then every 10 s ("live"). */
void vid_print_perf(const char *when)
{
    if (!(vid_rd(EITS_VID_CAPS) & EITS_VID_CAPS_PERF))
        return;
    con_printf("VID-PERF: when=%s", when);
    for (unsigned i = 0; i < EITS_VID_PERF_WORDS; i++)
        con_printf(" %03x=0x%08x", PU(EITS_VID_PERF(i)), PU(vid_rd(EITS_VID_PERF(i))));
    con_puts("\n");
}

/* --------------------------------------------------------------------- the section ---- */

static void print_result(int id_ran, int id_ok, int shell_ran, int shell_ok, int loop_ran, int loop_ok)
{
    con_printf("VID-RESULT: %s (id=%s shell=%s loop=%s)\n", pf(id_ran && id_ok && shell_ran && shell_ok && loop_ran && loop_ok),
               res(id_ran, id_ok), res(shell_ran, shell_ok), res(loop_ran, loop_ok));
}

int vid_section(uint32_t features, unsigned *notes)
{
    vid_regs_t r;
    vid_shell_t sh;
    vid_win_t w;
    int shell_ok = 0, loop_ok = 0, shell_ran = 0, loop_ran = 0;

    vid_demo_reset();
    if (!vid_slot_present(features)) {
        con_printf("VID-ID: FAIL reason=no-vid SYS.FEATURES=0x%08x (DDR3/HDMI bits clear: not a V2 bitstream, "
                   "the VID slot is not touched)\n", PU(features));
        print_result(1, 0, 0, 0, 0, 0);
        return 0;
    }

    /* ---- identity ---- */
    vid_read(&r);
    const int eng_vid = (r.caps & EITS_VID_CAPS_ENGINE) != 0u;
    const int eng_sys = (features & EITS_SYS_FEATURES_ENGINE_SLICE) != 0u;
    const int why = (r.id != EITS_VID_ID_VALUE) ? VID_E_ID : (eng_vid != eng_sys) ? VID_E_CAPS : VID_OK;
    const int id_ok = (why == VID_OK);

    con_printf("VID-ID: %s", pf(id_ok));
    if (!id_ok)
        con_printf(" reason=%s", vid_why_name(why));
    con_printf(" id=0x%08x%s caps=0x%08x engine=%u seq=%s perf=%u cascade=%u ctrl=0x%08x sys_features=0x%08x\n",
               PU(r.id), (r.id == EITS_VID_ID_VALUE) ? " (VID1)" : " (expected 0x56494431)", PU(r.caps), PU(eng_vid),
               (r.caps & EITS_VID_CAPS_SEQ_MIN) ? "MIN" : "SHELL", PU((r.caps & EITS_VID_CAPS_PERF) != 0u),
               PU((r.caps & EITS_VID_CAPS_CASCADE) != 0u), PU(r.ctrl), PU(features));
    if (why == VID_E_CAPS)
        con_printf("VID-ID: VID.CAPS.engine=%u but SYS.FEATURES.engine_slice=%u: the engine slot was not touched\n",
                   PU(eng_vid), PU(eng_sys));
    if (!id_ok) {
        print_result(1, 0, 0, 0, 0, 0);
        return 0;
    }

    /* ---- DDR3 shell ---- */
    shell_ran = 1;
    shell_ok = vid_wait_shell(&sh);
    const uint32_t sstate = (sh.r.status & EITS_VID_STATUS_SHELL_STATE_MASK) >> EITS_VID_STATUS_SHELL_STATE_SHIFT;
    const uint32_t scause = (sh.r.diag & EITS_VID_SHELL_DIAG_CAUSE_MASK) >> EITS_VID_SHELL_DIAG_CAUSE_SHIFT;

    const uint32_t ms_lock = vid_ms_x100(sh.r.t_lock), ms_calib = vid_ms_x100(sh.r.t_calib);

    con_printf("VID-SHELL: %s", pf(shell_ok));
    if (!shell_ok)
        con_puts(" reason=shell-timeout");
    con_printf(" state=%s(%u) cause=%s(%u) detail=0x%02x waited_ms=%u raw_lock=%u qual_lock=%u fresh_calib=%u tmds=%u dvi=%u"
               " tlock=%u(%u.%02ums) tcalib=%u(%u.%02ums) status=0x%08x sticky=0x%08x\n",
               vid_state_name(sstate), PU(sstate), vid_cause_name(scause), PU(scause),
               PU(sh.r.diag & EITS_VID_SHELL_DIAG_DETAIL_MASK), PU(sh.waited_ms),
               PU((sh.r.status & EITS_VID_STATUS_RAW_LOCK) != 0u), PU((sh.r.status & EITS_VID_STATUS_QUAL_LOCK) != 0u),
               PU((sh.r.status & EITS_VID_STATUS_FRESH_CALIB) != 0u), PU((sh.r.status & EITS_VID_STATUS_TMDS_LOCK_Q) != 0u),
               PU((sh.r.status & EITS_VID_STATUS_DVI_RELEASED) != 0u),
               PU(sh.r.t_lock), PU(ms_lock / 100u), PU(ms_lock % 100u), PU(sh.r.t_calib), PU(ms_calib / 100u), PU(ms_calib % 100u),
               PU(sh.r.status), PU(sh.r.sticky));
    if (shell_ok) {
        uint32_t sys_st = mmio_rd32(EITS_SYS_BASE + EITS_SYS_STATUS);

        if (((sys_st & EITS_SYS_STATUS_DDR_CALIB) != 0u) != ((sh.r.status & EITS_VID_STATUS_SHELL_RUN) != 0u)) {
            (*notes)++;
            con_printf("NOTE: SYS.STATUS.ddr_calib (bit 2) = %u but VID.STATUS.shell_run = %u\n",
                       PU((sys_st & EITS_SYS_STATUS_DDR_CALIB) != 0u), PU((sh.r.status & EITS_VID_STATUS_SHELL_RUN) != 0u));
        }
        vid_print_status();                             /* what the block looked like before the window clears it */
        vid_print_perf("pre-clear");                    /* ... and its statistics since RUN, which the CLR is about to erase */
    }

    /* ---- PRBS loopback ---- */
    if (shell_ok) {
        loop_ran = 1;
        src_window(EITS_VID_SRC_PRBS, 1, &w);
        if (w.why == VID_OK)
            w.why = vid_loop_judge(&w, EITS_VID_LOOP_FRAMES);
        loop_ok = (w.why == VID_OK);
        set_mode(EITS_VID_SRC_AUTO, 0);                 /* restore: AUTO, comparator off */

        con_printf("VID-LOOP: %s", pf(loop_ok));
        if (!loop_ok)
            con_printf(" reason=%s", vid_why_name(w.why));
        con_puts(" ");
        print_window(&w);
        con_printf(" (src restored to AUTO, loop_en off)\n");
        note_info_bits(w.sticky_before | w.sticky, notes);
        vid_print_perf("post-window");
    } else {
        con_puts("VID-LOOP: SKIP (the DDR3 shell is not in RUN, the VFB path cannot work)\n");
    }

    print_result(1, id_ok, shell_ran, shell_ok, loop_ran, loop_ok);
    return id_ok && shell_ok && loop_ok;
}

/* ------------------------------------------------------------------ the demo key ---- */

/* index in { BARS, PRBS, CAMERA, AUTO } of the mode the next 'v' selects; zero-initialised on purpose (.bss): the
 * image has no .data, so the start-up copy loop of .data stays unused exactly as in the V0 / V1 images */
static unsigned g_demo;

void vid_demo_reset(void)
{
    g_demo = 0u;
}

/*
 * UART key 'v': BARS -> PRBS -> CAMERA -> AUTO -> BARS ... One verdict line per press.
 *   BARS    direct pattern: needs only TMDS lock and the released DVI (works with DDR3 dead)
 *   PRBS    the loopback window of VID-LOOP, the mode stays selected (the monitor shows the noise)
 *   CAMERA  camera through the VFB: liveness (frames) and error bits of a CLR'd window
 *   AUTO    the hardware rule must pick the source vid_auto_active() predicts
 * PRBS and CAMERA are refused (mode not changed, the picture stays) when the VFB path cannot work.
 */
int vid_demo_step(void)
{
    static const uint32_t cycle[4] = { EITS_VID_SRC_BARS, EITS_VID_SRC_PRBS, EITS_VID_SRC_CAMERA, EITS_VID_SRC_AUTO };
    vid_win_t w = { 0 };
    int why = VID_OK, windowed = 0;

    const uint32_t mode = cycle[g_demo & 3u];
    g_demo = (g_demo + 1u) & 3u;
    uint32_t st = vid_rd(EITS_VID_STATUS);

    if (mode == EITS_VID_SRC_BARS) {
        set_mode(EITS_VID_SRC_BARS, 0);
        const int sw = wait_active(EITS_VID_ACT_BARS);
        st = vid_rd(EITS_VID_STATUS);
        why = !sw ? VID_E_NO_SWITCH
                  : (!(st & EITS_VID_STATUS_TMDS_LOCK_Q) || !(st & EITS_VID_STATUS_DVI_RELEASED)) ? VID_E_NO_TMDS : VID_OK;
    } else if (mode == EITS_VID_SRC_AUTO) {
        set_mode(EITS_VID_SRC_AUTO, 0);
        st = vid_rd(EITS_VID_STATUS);
        const uint32_t want = vid_auto_active(st);
        const int sw = wait_active(want);
        st = vid_rd(EITS_VID_STATUS);
        why = (!sw || vid_auto_active(st) != active_of(st)) ? VID_E_WRONG_SRC : VID_OK;   /* AUTO picked another source */
    } else if (mode == EITS_VID_SRC_CAMERA &&
               (!(st & EITS_VID_STATUS_CAM_CFG_DONE) || !(st & EITS_VID_STATUS_CAM_PCLK_ALIVE))) {
        why = VID_E_CAM_DOWN;                           /* refused: a dead camera would blank the screen */
    } else {
        src_window(mode, mode == EITS_VID_SRC_PRBS, &w);
        windowed = 1;
        if (w.why == VID_OK)
            w.why = (mode == EITS_VID_SRC_PRBS) ? vid_loop_judge(&w, EITS_VID_LOOP_FRAMES)
                                                : vid_cam_judge(&w, EITS_VID_LOOP_FRAMES);
        why = w.why;
        st = w.status;
    }

    con_printf("VID-SRC: %s mode=%s(%u) active=%s", pf(why == VID_OK), vid_mode_name(mode), PU(mode), vid_active_name(active_of(st)));
    if (why != VID_OK)
        con_printf(" reason=%s", vid_why_name(why));
    if (windowed) {
        con_puts(" ");
        print_window(&w);
    } else {
        con_printf(" status=0x%08x sticky=0x%08x", PU(st), PU(vid_rd(EITS_VID_STICKY)));
    }
    con_puts("\n");
    return why == VID_OK;
}

#endif /* EITS_WITH_VID */
