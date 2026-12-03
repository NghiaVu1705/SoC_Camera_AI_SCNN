/*
 * mock_hw.c - host harness for the whole firmware flow (no board needed).
 *
 * It provides the HOST_TEST hooks of bsp/ae350_soc.h (eits_mock_rd32/wr32,
 * eits_mock_cycles, eits_mock_wait_until) and implements, in software:
 *   - the ENGINE slice at 0xE8000000 and the SYS block at 0xE8010000, written
 *     from hardware/fpga/soc/ENGINE_CSR_V0.md with its OWN numeric literals (not
 *     the firmware macros) and its OWN arithmetic (128-bit floor division, not the
 *     firmware's magnitude/shift code), so an offset or layout typo in the
 *     firmware is not mirrored here;
 *   - UART2 (ATCUART100 register set, DLAB handling) with a capture buffer;
 *   - a simulated clock: mcycle advances with every access, UPTIME = mcycle/16.
 * NOTE - WEIGHT window: ENGINE_CSR_V0.md labels it "0x400...0x6BC", but its own formula
 * 0x400 + 0xC0*blk + 0x10*p + 4*w with 4 blocks x 12 PE x 16 B ends at 0x6FC (768 bytes).
 * The model follows the formula (the datapath needs all 192 words); the label looks like a typo.
 * Illegal accesses (unaligned, outside a slot, undefined offset, write to a RO
 * register, read of the write-only JOB_SUBMIT) are counted as bus errors: the
 * firmware must produce none.
 *
 * With -DEITS_V1_CAMERA=1 the CAM slot at 0xE8020000 is modelled too (CAM_CSR_V1.md): power sequencer
 * (PWDN 5 ms, RESET 20 ms, SETTLE 20 ms, RUN at 45 ms, CFG_DONE after --cam-cfg-ms), PCLK / VSYNC
 * (84 MHz, 30 fps), ARM only when written with CAM_EN in the RUN state, a one-frame capture of a
 * deterministic synthetic 160x90 RGB565 image (CAP_SUM, MEAS, CAP_COUNT), the BUF window (k >= 7200
 * is a bus error) and the NACK / stuck / no-PCLK / hung-capture / corrupted-word scenarios.
 *
 * With -DEITS_V2_VID=1 the VID slot at 0xE8030000 is modelled too (VID_CSR_V2.md; BRIEF section 4 is outside the repo,
 * section 1 of VID_CSR_V2.md is its copy; written with its own literals): the register file, a DDR3-shell timeline (RUN
 * at --vid-run-ms), a TMDS / DVI timeline, frame counters driven by a simulated 59.93 Hz display tick (camera input at
 * 30 fps), a VFB with a two-frame latency and the CRC loop comparator, the source select sampled once per frame, the
 * CLR pulse, the PERF window, and injectable faults (shell stuck / leaving RUN, loop corruption, sticky errors, frozen
 * frames, stuck source, bad ID / CAPS). The camera bits of VID.STATUS come from the CAM model, so "camera not alive" is
 * the CAM options. With --no-engine the ENGINE slot is the register-only stub of the V2A bitstream (ID + three scratch
 * words, every other offset a bus error); without the VID block (--no-vid) every VID access is a bus error. A MOCK-VID
 * line carries the VID hygiene counters (RO writes, unmapped reads, reserved CTRL bits).
 *
 * The firmware's eits_smoke_main() runs against this model; the UART capture is
 * written to stdout followed by a "MOCK:" status line. Options make the model
 * misbehave (corrupted results, hangs, faults, alternative reset / DONE
 * semantics) so tools/run_mock_tests.py (V0 / V1) and tests/host_vid_check.c (V2) can prove that the firmware
 * detects and reports each of them.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern int eits_smoke_main(void);

#define ENG_BASE   0xE8000000u
#define SYS_BASE   0xE8010000u
#define SLOT_SIZE  0x00010000u
#define UART_BASE  0xF0300000u
#define CAM_BASE   0xE8020000u
#define VID_BASE   0xE8030000u

#define MS_CYCLES  800000ull                    /* 1 ms of the 800 MHz core clock */
#define FRAME_T    26666667ull                  /* 30 fps */
#define VFRAME_T   13348000ull                  /* 800 MHz / 59.93 Hz: 74.1667 MHz / (1650 x 750) display frame */

enum { CAM_NORMAL = 0, CAM_NACK, CAM_STUCK, CAM_NO_PCLK, CAM_CAP_HANG };

/* ------------------------------------------------------------- options ---- */

typedef struct {
    unsigned hb_limit;                  /* leave the heartbeat loop after this many HB lines */
    const char *rx;                     /* bytes the "user" types on UART2 */
    unsigned neural_mhz;                /* 100, 80, 50 or 25 (the V0 / V1 firmware accepts only 100, 50, 25) */
    char inj_kind[16];                  /* corrupt the RESULT of the job with code inj_code */
    uint32_t inj_code, inj_pix, inj_lane;
    uint32_t hang[8];                   /* job codes that never complete */
    unsigned n_hang;
    uint32_t fault_code;                /* job code that raises a spurious fault */
    uint32_t wrong_id_code;             /* job code whose JOB_DONE_ID is wrong */
    int reset_clears_enable;            /* SOFT_RESET also clears CTRL.ENABLE */
    int reset_keeps_irq;                /* SOFT_RESET leaves IRQ_STATUS alone */
    int sticky_done;                    /* STATUS.DONE lingers after a W1C and clears late, at the next submit */
    int no_irq_latch;                   /* IRQ_STATUS.JOB_DONE is never set */
    unsigned pll_late;                  /* neural PLL lock appears after this many SYS.STATUS reads */
    unsigned w1c_latency;               /* an IRQ_STATUS write-1-to-clear lands this many cycles late */
    int      cam_present;               /* CAM slot decodes and SYS.FEATURES.camera = 1 */
    int      cam_mode;                  /* CAM_NORMAL / CAM_NACK / CAM_STUCK / CAM_NO_PCLK / CAM_CAP_HANG */
    unsigned cam_cfg_ms;                /* ms after RUN until the SCCB table has been walked */
    int      cam_corrupt_k;             /* flip bit 3 of the low pixel of BUF word k after the capture (-1: none) */
    int      cam_bad_id;                /* CAM.ID reads a wrong value */
    int      cam_ignore_arm;            /* ARM writes are ignored once this many captures were accepted (-1: never) */
    /* V2 */
    int      vid_present;               /* VID slot decodes, SYS.FEATURES[1] DDR3 and [3] HDMI = 1 */
    int      no_engine;                 /* V2A: the ENGINE slot is the register-only stub, SYS.FEATURES[0] = 0 */
    unsigned vid_run_ms;                /* the DDR3 shell reaches RUN this long after the start */
    int      vid_stuck_state;           /* >= 0: the shell parks in this state from 8 ms on and never reaches RUN */
    unsigned vid_stuck_cause, vid_stuck_detail;
    int      vid_leave_ms;              /* >= 0: the shell leaves RUN (PLL loss) this long after RUN ... */
    unsigned vid_leave_hold_ms;         /* ... and is back after this long (default 200 ms) */
    int      vid_no_frames;             /* VIN / VOUT frame counters never advance */
    int      vid_corrupt;               /* every output frame is corrupted: CRC_OUT has a flipped bit */
    int      vid_flip_after_clr;        /* > 0: the K-th loop comparison after each CLR sees a flipped CRC_OUT bit */
    uint32_t vid_sticky_mask;           /* sticky bits set K frame ticks after each CLR ... */
    unsigned vid_sticky_k;
    uint32_t vid_sticky_at_mask;        /* ... and sticky bits set once at an absolute time */
    unsigned vid_sticky_at_ms;
    int      vid_src_stuck;             /* STATUS.ACTIVE_SRC never leaves BARS */
    int      vid_bad_id;
    int      vid_caps_set;
    uint32_t vid_caps;
} opts_t;

static opts_t O = { .hb_limit = 2u, .rx = "", .neural_mhz = 100u,
                    .fault_code = 0xFFFFFFFFu, .wrong_id_code = 0xFFFFFFFFu,
#if defined(EITS_V1_CAMERA) && (EITS_V1_CAMERA + 0 != 0)
                    .cam_present = 1,
#endif
#if defined(EITS_V2_VID) && (EITS_V2_VID + 0 != 0)
                    .vid_present = 1,
#endif
                    .cam_cfg_ms = 110u, .cam_corrupt_k = -1, .cam_ignore_arm = -1,
                    .vid_run_ms = 200u, .vid_stuck_state = -1, .vid_leave_ms = -1, .vid_leave_hold_ms = 200u };

/* ---------------------------------------------------------------- state ---- */

static uint64_t g_cycles;               /* simulated mcycle */
static unsigned g_reads, g_writes, g_buserr, g_res_beyond;

static void buserr(const char *dir, uint32_t addr, const char *why)
{
    if (g_buserr < 10u)
        fprintf(stderr, "MOCK-BUSERR: %s 0x%08x %s\n", dir, addr, why);
    g_buserr++;
}

static struct {
    uint32_t scratch0, scratch1, led;
    unsigned status_reads;
} S = { .led = 0x012u };

static struct {
    uint32_t ctrl, irq_status, job_desc, job_done_id, fault_info, cycles, st_cfg;
    uint32_t bias[12], rq_m[12], rq_sh[12], src[128], wgt[192], res[256];
    int busy, done, st_done, cfg_error;
    uint64_t done_at, done_clear_at, w1c_at;
    uint32_t w1c_mask;
    uint32_t pending_id, pending_cycles, pending_n_pix;
    unsigned last_n_pix, mac_any, rq_any;
} E;

static struct {
    uint32_t oscr, dll, dlm, lcr, ier, fcr;
    char out[1u << 20];
    size_t n;
    struct { uint32_t off, val; } wlog[16];
    unsigned nlog;
    int logging;
    const char *rx;
    unsigned rx_i;
} U = { .logging = 1 };

static struct {
    int      en;                        /* CTRL.CAM_EN (stored from bit 0 of every CTRL write) */
    uint64_t t0;                        /* core cycle at which the power sequencer (re)started */
    int      busy, done, captured;
    uint64_t cap_end;                   /* completion time of the running capture (UINT64_MAX: hung) */
    uint32_t meas, sum, count;
    uint16_t px[14400];                 /* the frame as captured (what the BUF window returns) */
    unsigned accesses, ctrl_bad, buf_early, arms;
} C = { .en = 1 };

/* ---------------------------------------------------------------- time ---- */

uint32_t eits_mock_cycles(void)
{
    g_cycles += 40u;
    return (uint32_t)g_cycles;
}

void eits_mock_wait_until(uint32_t deadline)
{
    uint32_t now = (uint32_t)g_cycles;
    if ((int32_t)(deadline - now) > 0)
        g_cycles += (uint32_t)(deadline - now);
}

int eits_host_stop(unsigned hb_count)
{
    return hb_count >= O.hb_limit;
}

/* --------------------------------------------------------- engine model ---- */

static void eng_raise_fault(uint32_t cause)
{
    /* source = 1 (current job), slot 5 (parent/sequencer), kind 0 (parent) */
    E.fault_info = cause | (1u << 8) | (5u << 10);
    E.irq_status |= 2u;
    E.busy = 0;
}

static void eng_apply_w1c(uint32_t mask)
{
    E.irq_status &= ~mask;
    if ((mask & 1u) && !O.sticky_done)
        E.done = 0;
}

static void eng_soft_reset(void)
{
    E.w1c_mask = 0u;
    E.busy = 0;
    E.done = 0;
    E.st_done = 0;
    E.done_clear_at = 0u;
    E.fault_info = 0u;
    E.cfg_error = 0;
    if (!O.reset_keeps_irq)
        E.irq_status = 0u;
    if (O.reset_clears_enable)
        E.ctrl &= ~1u;
}

static void eng_update(void)
{
    if (E.w1c_mask != 0u && g_cycles >= E.w1c_at) {
        eng_apply_w1c(E.w1c_mask);
        E.w1c_mask = 0u;
    }
    if (E.done_clear_at != 0u && g_cycles >= E.done_clear_at) {
        E.done = 0;
        E.done_clear_at = 0u;
    }
    if (E.busy && g_cycles >= E.done_at) {
        E.busy = 0;
        E.done = 1;
        E.st_done = 1;
        E.done_clear_at = 0u;
        if (!O.no_irq_latch)
            E.irq_status |= 1u;
        E.job_done_id = (E.pending_id == O.wrong_id_code) ? (E.pending_id ^ 0x40u) : E.pending_id;
        E.cycles = E.pending_cycles;
    }
}

static uint32_t eng_status(void)
{
    uint32_t st = 0u;
    if (E.busy)
        st |= 1u << 0;                                              /* BUSY */
    else
        st |= (1u << 1) | (1u << 2) | (1u << 3) | (1u << 4);        /* safe boundary when idle (V0) */
    if (E.fault_info)
        st |= 1u << 5;                                              /* GUARD_FAILED */
    if (E.ctrl & 1u)
        st |= 1u << 6;                                              /* ENABLED */
    if (E.done)
        st |= 1u << 7;                                              /* DONE */
    return st;
}

/* independent requant: 128-bit exact product, floor division, round half to even */
static void model_requant(int64_t acc, uint32_t m, unsigned sh, int relu,
                          int *rq8, int64_t *sc32, int *rq_err, int *s32_err)
{
    if (sh > 55u) {
        *rq8 = 0; *sc32 = 0; *rq_err = 1; *s32_err = 1;
        return;
    }
    __int128 p = (__int128)acc * (__int128)m;
    __int128 den = (__int128)1 << sh;
    __int128 q = p / den;
    __int128 rem = p % den;
    if (rem < 0) {                      /* C truncates toward zero: convert to floor */
        rem += den;
        q -= 1;
    }
    __int128 twice = rem * 2;
    if (twice > den || (twice == den && (q & 1)))
        q += 1;
    int64_t r = (int64_t)q;
    int64_t lo = relu ? 0 : -128;
    int64_t v = r < lo ? lo : (r > 127 ? 127 : r);
    int fits = (r >= -2147483648LL && r <= 2147483647LL);
    *rq8 = (int)v;
    *sc32 = fits ? r : 0;
    *rq_err = 0;
    *s32_err = fits ? 0 : 1;
}

static void eng_compute(unsigned n_pix, unsigned k, int relu, int skip)
{
    for (unsigned i = 0; i < 256u; i++)
        E.res[i] = 0xDEADBEEFu;                                     /* poison: pixels >= n_pix are never valid */
    E.mac_any = E.rq_any = 0u;
    for (unsigned pix = 0; pix < n_pix; pix++) {
        uint32_t *r = &E.res[pix * 32u];
        uint32_t fa = 0u, fb = 0u;
        for (unsigned i = 0; i < 32u; i++)
            r[i] = 0u;
        for (unsigned pe = 0; pe < 12u; pe++) {
            int64_t acc = (int32_t)E.bias[pe];
            int mac_err = 0;
            for (unsigned blk = 0; blk < k; blk++) {
                int64_t dot = 0;
                for (unsigned ch = 0; ch < 16u; ch++) {
                    uint32_t aw = E.src[(pix * 4u + blk) * 4u + ch / 4u];
                    uint32_t ww = E.wgt[(0xC0u * blk + 0x10u * pe) / 4u + ch / 4u];
                    int a = (int8_t)(aw >> (8u * (ch % 4u)));
                    int w = (int8_t)(ww >> (8u * (ch % 4u)));
                    dot += a * w;
                }
                acc += dot;
                if (acc > 2147483647LL || acc < -2147483648LL) {
                    mac_err = 1;
                    acc = (int32_t)(uint32_t)(uint64_t)acc;         /* wrap modulo 2^32 */
                }
            }
            r[pe] = (uint32_t)(int32_t)acc;                         /* ACC at +0x00 + 4*pe */
            fa |= (uint32_t)mac_err << pe;
            if (mac_err)
                E.mac_any = 1u;
            if (!skip) {
                int rq8, rq_err, s32_err;
                int64_t sc;
                model_requant(acc, E.rq_m[pe] & 0xFFFFFFu, E.rq_sh[pe] & 0x3Fu, relu, &rq8, &sc, &rq_err, &s32_err);
                r[12u + pe / 4u] |= ((uint32_t)rq8 & 0xFFu) << (8u * (pe % 4u));   /* RQ8 at +0x30 */
                r[16u + pe] = (uint32_t)(int32_t)sc;                               /* SCALED32 at +0x40 */
                fa |= (uint32_t)rq_err << (16u + pe);
                fb |= (uint32_t)s32_err << pe;
                if (rq_err)
                    E.rq_any = 1u;
            }
        }
        r[28] = fa;                                                 /* +0x70 FLAGS_A */
        r[29] = fb;                                                 /* +0x74 FLAGS_B */
    }
}

static void eng_inject(void)
{
    unsigned p = O.inj_pix, l = O.inj_lane;
    uint32_t *r = &E.res[p * 32u];
    const char *k = O.inj_kind;

    if (!strcmp(k, "acc"))            r[l] ^= 1u;
    else if (!strcmp(k, "rq8"))       r[12u + l / 4u] ^= 1u << (8u * (l % 4u));
    else if (!strcmp(k, "sc32"))      r[16u + l] ^= 0x100u;
    else if (!strcmp(k, "macerr"))    r[28] ^= 1u << l;
    else if (!strcmp(k, "rqerr"))     r[28] ^= 1u << (16u + l);
    else if (!strcmp(k, "s32err"))    r[29] ^= 1u << l;
    else if (!strcmp(k, "fa_rsvd"))   r[28] |= 1u << 31;
    else if (!strcmp(k, "fb_rsvd"))   r[29] |= 1u << 20;
    else if (!strcmp(k, "rsvd3c"))    r[15] = 1u;
    else if (!strcmp(k, "rsvd7c"))    r[31] = 0x55u;
    else if (!strcmp(k, "swap")) {                                  /* pixel p and p+1 swapped */
        for (unsigned i = 0; i < 32u; i++) {
            uint32_t t = E.res[p * 32u + i];
            E.res[p * 32u + i] = E.res[(p + 1u) * 32u + i];
            E.res[(p + 1u) * 32u + i] = t;
        }
    }
}

static void eng_submit(uint32_t code)
{
    if (code == 0u)
        return;                                                     /* the job code must be != 0 */
    eng_update();
    if (E.fault_info)
        return;                                                     /* sticky fault: nothing runs */
    if (E.busy) {
        eng_raise_fault(0x05u);                                     /* submit while BUSY */
        return;
    }
    unsigned n_pix = (E.st_cfg & 0xFu) + 1u;
    unsigned k = ((E.st_cfg >> 4) & 0x7u) + 1u;
    int relu = (int)((E.st_cfg >> 8) & 1u), skip = (int)((E.st_cfg >> 9) & 1u);

    if (!(E.ctrl & 1u) || n_pix > 8u || k > 4u) {
        E.cfg_error = 1;
        eng_raise_fault(0x03u);                                     /* bad config / submit while ENABLE=0 */
        return;
    }
    if (code == O.fault_code) {
        eng_raise_fault(0x01u);                                     /* spurious MAC coherence fault */
        return;
    }
    eng_compute(n_pix, k, relu, skip);
    if (code == O.inj_code && O.inj_kind[0] != '\0')
        eng_inject();

    E.last_n_pix = n_pix;
    E.pending_id = code;
    E.pending_cycles = 10u + 5u * n_pix * k;                        /* clk_neural cycles */
    E.pending_n_pix = n_pix;
    E.busy = 1;
    E.st_done = 0;
    E.done_at = g_cycles + (uint64_t)E.pending_cycles * (800u / O.neural_mhz) + 40u;
    for (unsigned i = 0; i < O.n_hang; i++)
        if (O.hang[i] == code)
            E.done_at = UINT64_MAX;                                 /* never completes */
    if (O.sticky_done && E.done)
        E.done_clear_at = g_cycles + 4000u;                         /* a stale DONE lingers for a while */
    else
        E.done = 0;
}

static uint32_t eng_rd(uint32_t off)
{
    eng_update();
    switch (off) {
    case 0x000: return 0x45495453u;
    case 0x004: return E.ctrl;
    case 0x008: return eng_status();
    case 0x00C: return E.irq_status;
    case 0x010: return E.job_desc;
    case 0x018: return E.job_done_id;
    case 0x01C: return E.fault_info;
    case 0x020: return E.cycles;
    case 0x024: return 0x00000001u;
    case 0x028: return 1u | (12u << 8) | (4u << 16) | (8u << 24);
    case 0x02C: return O.neural_mhz;
    case 0x030: return (uint32_t)(g_cycles * O.neural_mhz / 800u);
    case 0x040: return E.st_cfg;
    case 0x044: {
        uint32_t v = 0u;
        if (E.st_done) {
            v |= 1u;
            if (E.mac_any) v |= 2u;
            if (E.rq_any)  v |= 4u;
            v |= E.pending_n_pix << 8;
        }
        if (E.cfg_error)
            v |= 8u;
        return v;
    }
    default: break;
    }
    if (off >= 0x100u && off <= 0x12Cu) return E.bias[(off - 0x100u) / 4u];
    if (off >= 0x140u && off <= 0x16Cu) return E.rq_m[(off - 0x140u) / 4u];
    if (off >= 0x180u && off <= 0x1ACu) return E.rq_sh[(off - 0x180u) / 4u];
    if (off >= 0x200u && off <= 0x3FCu) return E.src[(off - 0x200u) / 4u];
    if (off >= 0x400u && off <= 0x6FCu) return E.wgt[(off - 0x400u) / 4u];      /* see WEIGHT note above */
    if (off >= 0x800u && off <= 0xBFCu) {
        if ((off - 0x800u) / 0x80u >= E.last_n_pix)
            g_res_beyond++;                                         /* the firmware must read only n_pix pixels */
        return E.res[(off - 0x800u) / 4u];
    }
    buserr("rd", ENG_BASE + off, "ENGINE undefined offset or write-only register");
    return 0u;
}

static void eng_wr(uint32_t off, uint32_t v)
{
    eng_update();
    switch (off) {
    case 0x004:
        E.ctrl = v & 0x5u;                                          /* ENABLE, IRQ_EN; SOFT_RESET self-clears */
        if (v & 0x2u)
            eng_soft_reset();
        return;
    case 0x00C:                                                     /* write 1 to clear */
        if (O.w1c_latency == 0u) {
            eng_apply_w1c(v);
        } else {
            E.w1c_mask |= v;
            E.w1c_at = g_cycles + O.w1c_latency;
        }
        return;
    case 0x010: E.job_desc = v & 0xFFFFFFE0u; return;
    case 0x014: eng_submit(v); return;
    case 0x040: E.st_cfg = v & 0x37Fu; return;
    default: break;
    }
    if (off >= 0x100u && off <= 0x12Cu) { E.bias[(off - 0x100u) / 4u] = v; return; }
    if (off >= 0x140u && off <= 0x16Cu) { E.rq_m[(off - 0x140u) / 4u] = v & 0xFFFFFFu; return; }
    if (off >= 0x180u && off <= 0x1ACu) { E.rq_sh[(off - 0x180u) / 4u] = v & 0x3Fu; return; }
    if (off >= 0x200u && off <= 0x3FCu) { E.src[(off - 0x200u) / 4u] = v; return; }
    if (off >= 0x400u && off <= 0x6FCu) { E.wgt[(off - 0x400u) / 4u] = v; return; }
    buserr("wr", ENG_BASE + off, "ENGINE read-only register or undefined offset");
}

/* V2A bitstream: rtl_bisect/eits_engine_stub.v behind the ENGINE slot: ID 0x45495453 at 0x000 and three scratch words
 * at 0x100 / 0x104 / 0x108; every other read ends in PSLVERR = AHB ERROR = a trap, the model also flags other writes. */
static uint32_t stub_s[3];

static uint32_t stub_rd(uint32_t off)
{
    if (off == 0x000u) return 0x45495453u;
    if (off == 0x100u || off == 0x104u || off == 0x108u) return stub_s[(off - 0x100u) / 4u];
    buserr("rd", ENG_BASE + off, "ENGINE stub (V2A): only ID and the three scratch words exist");
    return 0u;
}

static void stub_wr(uint32_t off, uint32_t v)
{
    if (off == 0x100u || off == 0x104u || off == 0x108u) { stub_s[(off - 0x100u) / 4u] = v; return; }
    buserr("wr", ENG_BASE + off, "ENGINE stub (V2A): only the three scratch words are writable");
}

/* ------------------------------------------------------------ CAM model ---- */

/* deterministic synthetic scene (x = 0..159, y = 0..89 of the STORED 160x90 image), RGB565:
 * colour gradients + a bright disc + a high-contrast texture patch + dark bars. tools/cam_model.py
 * has the same formulas in Python (independent expectation of every number the firmware prints). */
static uint16_t cam_pat(int x, int y)
{
    int r = (x * 31 + 79) / 159;
    int g = (y * 63 + 44) / 89;
    int b = ((x + y) * 31 + 124) / 248;
    int dx = x - 100, dy = y - 40, d2 = dx * dx + dy * dy;

    if (d2 < 400) {
        r = 31;
        g = 63;
        b = 31 - d2 / 20;
    } else if (x >= 56 && x < 96 && y >= 38 && y < 52) {
        int v = (x * 5 + y * y * 3) & 15;
        r = (v * 2) & 31;
        g = (v * 4) & 63;
        b = ((15 - v) * 2) & 31;
    } else if (y >= 70 && (x / 10) % 2 == 0) {
        r /= 8;
        g /= 8;
        b /= 8;
    }
    return (uint16_t)((r << 11) | (g << 5) | b);
}

/* sequencer timeline in ms relative to the start; NACK mode repeats it every 45 + cfg + 1000 ms (retry) */
static uint64_t cam_t_ms(void)
{
    uint64_t t = (g_cycles - C.t0) / MS_CYCLES;

    if (O.cam_mode == CAM_NACK)
        t %= 45u + O.cam_cfg_ms + 1000u;
    return t;
}

static unsigned cam_pstate(void)
{
    uint64_t t = cam_t_ms();

    if (!C.en || O.cam_mode == CAM_STUCK)
        return 0u;                                  /* never leaves PWDN (no XCLK) */
    return (t < 5u) ? 0u : (t < 25u) ? 1u : (t < 45u) ? 2u : 3u;
}

static int cam_cfg_done(void)   { return cam_pstate() == 3u && cam_t_ms() >= 45u + O.cam_cfg_ms; }
static int cam_cfg_error(void)  { return cam_cfg_done() && O.cam_mode == CAM_NACK; }
static int cam_streaming(void)  { return cam_cfg_done() && !cam_cfg_error() && O.cam_mode != CAM_NO_PCLK; }
static uint64_t cam_stream_t0(void)   /* PCLK is measured as alive 3 ms after the stream starts; frames start at the stream */
{
    return C.t0 + (45u + O.cam_cfg_ms) * MS_CYCLES;
}
static int cam_alive(void)
{
    return O.cam_present && cam_streaming() && cam_t_ms() >= 45u + O.cam_cfg_ms + 3u;
}

static uint32_t cam_frame_cnt(void)
{
    uint64_t t0 = cam_stream_t0();

    if (!cam_streaming() || g_cycles < t0)
        return 0u;
    return (uint32_t)((g_cycles - t0) / FRAME_T) + 1u;
}

static void cam_publish(void)
{
    uint32_t sum = 0u;

    for (int y = 0; y < 90; y++)
        for (int x = 0; x < 160; x++) {
            uint16_t v = cam_pat(x, y);
            C.px[y * 160 + x] = v;
            sum += v;
        }
    C.sum = sum;                                    /* the hardware sum covers what was stored ... */
    C.count = 14400u;
    C.meas = (720u << 16) | 1280u;
    if (O.cam_corrupt_k >= 0)
        C.px[2 * O.cam_corrupt_k] ^= 8u;            /* ... a later read-out error is NOT in it */
    C.done = 1;
    C.busy = 0;
    C.captured = 1;
}

static void cam_update(void)
{
    if (C.busy && g_cycles >= C.cap_end)
        cam_publish();
    if (C.busy && cam_pstate() != 3u)
        C.busy = 0;                                 /* capture aborted when the camera leaves RUN */
}

static void cam_restart(void)
{
    C.t0 = g_cycles;
    C.busy = 0;
}

static void cam_arm(void)
{
    uint64_t t0 = cam_stream_t0();
    uint64_t first;

    C.arms++;
    C.busy = 1;
    C.done = 0;
    if (O.cam_mode == CAM_CAP_HANG || !cam_streaming()) {
        C.cap_end = UINT64_MAX;                     /* no VSYNC: the capture never starts */
        return;
    }
    first = (g_cycles < t0) ? t0 : t0 + (((g_cycles - t0) / FRAME_T) + 1u) * FRAME_T;   /* next VSYNC rise */
    C.cap_end = first + FRAME_T;                    /* ... to the rise after it */
}

static uint32_t cam_status(void)
{
    uint32_t st = 0u;

    st |= cam_cfg_done() ? 1u : 0u;
    st |= cam_cfg_error() ? 2u : 0u;
    st |= cam_pstate() << 2;
    st |= cam_alive() ? (1u << 8) : 0u;
    st |= cam_alive() ? (1u << 9) : 0u;             /* VSYNC_SEEN */
    st |= C.busy ? (1u << 16) : 0u;
    st |= C.done ? (1u << 17) : 0u;
    return st;
}

static uint32_t cam_rd(uint32_t off)
{
    C.accesses++;
    cam_update();
    switch (off) {
    case 0x0000: return O.cam_bad_id ? 0x43414D32u : 0x43414D31u;
    case 0x0004: return C.en ? 1u : 0u;                          /* ARM / RESTART read back 0 */
    case 0x0008: return cam_status();
    case 0x000C: return cam_frame_cnt();
    case 0x0010: return C.meas;
    case 0x0014: return C.sum;
    case 0x0018: return (90u << 16) | 160u;
    case 0x001C: return cam_alive() ? 84028u : 0u;
    case 0x0020: return C.count;
    default: break;
    }
    if (off >= 0x1000u && off < 0x1000u + 4u * 7200u && !(off & 3u)) {
        unsigned k = (off - 0x1000u) / 4u;
        if (C.busy || !C.captured)
            C.buf_early++;                                       /* the buffer is only valid after CAP_DONE */
        return ((uint32_t)C.px[2u * k + 1u] << 16) | C.px[2u * k];
    }
    buserr("rd", CAM_BASE + off, "CAM undefined offset or window word k >= 7200");
    return 0u;
}

static void cam_wr(uint32_t off, uint32_t v)
{
    C.accesses++;
    cam_update();
    if (off != 0x0004u) {
        buserr("wr", CAM_BASE + off, "CAM write outside CTRL");
        return;
    }
    /* the firmware must write CTRL = 0x3 only: ARM without CAM_EN would clear CAM_EN, RESTART and CAM_EN = 0
     * are never wanted in the smoke test */
    if ((v & 0x7u) != 0x3u)
        C.ctrl_bad++;
    {
        int en_new = (int)(v & 1u);
        int run = (cam_pstate() == 3u);
        int arm_ok = (v & 2u) && (v & 1u) && !(v & 4u) && run && !C.busy &&
                     (O.cam_ignore_arm < 0 || (int)C.arms < O.cam_ignore_arm);

        if (en_new && !C.en)
            cam_restart();                                       /* CAM_EN 0 -> 1 restarts the sequence */
        C.en = en_new;
        if (v & 4u)
            cam_restart();
        if (arm_ok)
            cam_arm();
    }
}

/* ------------------------------------------------------------ VID model ---- */

/*
 * The V2 video block, from VID_CSR_V2.md (BRIEF section 4, a design draft outside the repo; VID_CSR_V2.md section 1 is
 * its copy) with its own numeric literals. Time is the simulated mcycle (g_cycles); the model is lazy: every access
 * first catches up with the display frame ticks (59.93 Hz) that happened since the previous one. Assumptions of THIS
 * model (the RTL may differ, the firmware must not depend on more than the contract):
 *   - shell timeline: PLL raw lock 2 ms, qualified 5 ms (2 ms rule), CORE_RELEASE 5..6 ms, CALIB_WAIT until
 *     run_ms - 1, COMMON_RELEASE one ms, RUN (state 7) at run_ms; TMDS lock qualified at 5 ms, DVI released at 6 ms,
 *     first display frame at 6 ms; T_LOCK / T_CALIB read 0 until their event;
 *   - at every frame tick: the select is sampled (SRC_MODE, AUTO rule), the VFB input frame is produced (PRBS every
 *     tick with a constant CRC, camera every second tick with a per-frame CRC, nothing for BARS), the VFB output shows
 *     the input of two ticks earlier (triple-buffer latency), VOUT counts every tick, the loop comparator (LOOP_EN,
 *     first 4 frames after RUN ignored) compares CRC_OUT with the CRC_IN of the same tick;
 *   - CTRL.CLR clears STICKY, VIN / VOUT and LOOP_CNT (not the CRCs, not T_LOCK / T_CALIB), but only 5 us after
 *     the write (clock-domain crossing + snapshot handshakes): a read right after the write still returns the
 *     old values, which a firmware that takes its baselines too early would turn into a wrapped frame delta;
 *   - the PERF window reads 0x00C0FFE0 + word index (CAPS.perf and MON_EN) once one performance window (200 ms here)
 *     has completed since RUN or since the last CLR (the monitor clears all statistics on CLR), otherwise 0;
 * Hygiene counters (printed in the MOCK-VID line): writes to a register other than CTRL, reads of unmapped
 * offsets, CTRL writes with reserved bits.
 */
#define VID_PRBS_CRC 0x5EED1234u                /* mock constant, not the RTL CRC */
#define VID_CLR_LAT  4000ull                    /* CLR reaches the counters 5 us after the write (clock-domain crossing) */
#define VID_PERF_WIN_MS 200u                    /* modelled PERF window; the RTL's is 2^26 dma_clk = 0.67 s, shortened so the
                                                 * ~0.5 s of simulated time before the V2 section covers one window */

static struct {
    uint32_t ctrl;                              /* stored: [1:0] SRC_MODE, [2] LOOP_EN, [4] MON_EN */
    unsigned active;                            /* STATUS.ACTIVE_SRC, refreshed at every frame tick */
    uint64_t next_tick;                         /* next display frame boundary (cycles); 0 = not started */
    uint32_t sticky, vin, vout, loop_match, loop_mism, crc_in, crc_out, fifo[3];
    unsigned since_run, cam_phase, cam_frames, cmp_since_clr, ticks_since_clr;
    uint64_t clr_at;                            /* pending CLR lands at this cycle (0 = none) */
    uint64_t perf_from;                         /* the PERF statistics restart here (RUN or the last CLR landing) */
    int      ev_cause, ev_leave, ev_at;         /* one-shot events already processed */
    unsigned accesses, ro_writes, unmapped_reads, bad_ctrl, clr_writes;
} V = { .ctrl = 0x10u };                        /* reset value: SRC_MODE = AUTO, LOOP_EN = 0, MON_EN = 1 */

static uint64_t vms(unsigned ms) { return (uint64_t)ms * MS_CYCLES; }

static unsigned vid_state(uint64_t t)
{
    uint64_t run = vms(O.vid_run_ms);

    if (O.vid_leave_ms >= 0) {
        uint64_t out = run + vms((unsigned)O.vid_leave_ms);

        if (t >= out && t < out + vms(O.vid_leave_hold_ms))
            return 9u;                          /* PLL_RESTART_HOLD */
    }
    if (O.vid_stuck_state >= 0 && t >= vms(8u))
        return (unsigned)O.vid_stuck_state;
    if (t < vms(1u)) return 1u;
    if (t < vms(5u)) return 2u;
    if (t < vms(6u)) return 4u;
    if (t < run - vms(1u)) return 5u;
    if (t < run) return 6u;
    return 7u;
}

static int vid_stuck_before(unsigned st) { return O.vid_stuck_state >= 0 && (unsigned)O.vid_stuck_state <= st; }

static uint32_t vid_cause(uint64_t t)           /* sticky shell cause: 0 while healthy */
{
    if (O.vid_leave_ms >= 0 && t >= vms(O.vid_run_ms) + vms((unsigned)O.vid_leave_ms))
        return 3u;                              /* PLL_LOSS */
    if (O.vid_stuck_state >= 0 && t >= vms(8u))
        return O.vid_stuck_cause & 0xFu;
    return 0u;
}

static uint32_t vid_detail(uint64_t t)
{
    if (O.vid_leave_ms >= 0 && t >= vms(O.vid_run_ms) + vms((unsigned)O.vid_leave_ms))
        return 0x11u;
    if (O.vid_stuck_state >= 0 && t >= vms(8u))
        return O.vid_stuck_detail & 0xFFu;
    return 0u;
}

static int vid_cam_up(void)                     /* the camera bits of VID.STATUS = the CAM block's outputs */
{
    return cam_cfg_done() && !cam_cfg_error();
}

static unsigned vid_select(uint64_t t)
{
    unsigned mode = V.ctrl & 3u;

    if (O.vid_src_stuck)
        return 0u;
    if (mode == 1u) return 0u;
    if (mode == 2u) return 1u;
    if (mode == 3u) return 2u;
    if (vid_state(t) != 7u) return 0u;          /* AUTO: no DDR3 -> bars */
    if (vid_cam_up() && cam_alive()) return 2u; /* AUTO: camera ready -> camera */
    return 1u;                                  /* AUTO: otherwise the PRBS self-test pattern */
}

static void vid_clear(void)
{
    V.sticky = 0u;
    V.vin = V.vout = V.loop_match = V.loop_mism = 0u;
}

static void vid_events(uint64_t t)
{
    if (V.clr_at != 0u && t >= V.clr_at) {      /* the pulse has crossed the clock domains */
        V.clr_at = 0u;
        V.perf_from = t;
        vid_clear();
    }
    if (!V.ev_cause && vid_cause(t) != 0u) {
        V.ev_cause = 1;
        V.sticky |= 0x10u;                      /* shell cause != 0 */
    }
    if (!V.ev_leave && O.vid_leave_ms >= 0 && t >= vms(O.vid_run_ms) + vms((unsigned)O.vid_leave_ms)) {
        V.ev_leave = 1;
        V.sticky |= 0x20u;                      /* left RUN after RUN */
    }
    if (!V.ev_at && O.vid_sticky_at_mask != 0u && t >= vms(O.vid_sticky_at_ms)) {
        V.ev_at = 1;
        V.sticky |= O.vid_sticky_at_mask;
    }
}

static void vid_tick(uint64_t t)
{
    V.ticks_since_clr++;
    V.active = vid_select(t);
    if (O.vid_sticky_mask != 0u && V.clr_writes != 0u && V.ticks_since_clr == O.vid_sticky_k)
        V.sticky |= O.vid_sticky_mask;
    if (vid_state(t) != 7u) {                   /* VFB held in reset / restarting */
        V.since_run = 0u;
        return;
    }
    V.since_run++;
    if (O.vid_no_frames)
        return;
    if (V.active == 1u) {
        V.vin = (V.vin + 1u) & 0xFFFFu;
        V.crc_in = VID_PRBS_CRC;
    } else if (V.active == 2u && cam_alive()) {
        V.cam_phase ^= 1u;
        if (V.cam_phase) {                      /* 30 fps camera against the 59.93 Hz display */
            V.vin = (V.vin + 1u) & 0xFFFFu;
            V.cam_frames++;
            V.crc_in = 0xCA000000u ^ (V.cam_frames * 0x9E3779B1u);
        }
    }
    V.fifo[2] = V.fifo[1];
    V.fifo[1] = V.fifo[0];
    V.fifo[0] = V.crc_in;
    V.crc_out = V.fifo[2];                      /* the output shows the input of two ticks earlier */
    V.vout = (V.vout + 1u) & 0xFFFFu;
    if ((V.ctrl & 4u) && V.since_run > 4u) {    /* LOOP_EN, first 4 frames after RUN ignored */
        V.cmp_since_clr++;
        if (O.vid_corrupt || (O.vid_flip_after_clr > 0 && V.cmp_since_clr == (unsigned)O.vid_flip_after_clr))
            V.crc_out ^= 1u;
        if (V.crc_out == V.crc_in) {
            V.loop_match = (V.loop_match + 1u) & 0xFFFFu;
        } else {
            V.loop_mism = (V.loop_mism + 1u) & 0xFFFFu;
            V.sticky |= 0x40u;                  /* loop mismatch */
        }
    }
}

static void vid_update(void)
{
    if (V.next_tick == 0u)
        V.next_tick = vms(6u);                  /* first display frame once TMDS is up */
    while (g_cycles >= V.next_tick) {           /* time-based events and frame ticks, in time order */
        vid_events(V.next_tick);
        vid_tick(V.next_tick);
        V.next_tick += VFRAME_T;
    }
    vid_events(g_cycles);
}

static uint32_t vid_status(void)
{
    unsigned st = vid_state(g_cycles);
    uint32_t v = 0u;

    if (g_cycles >= vms(2u) && !vid_stuck_before(2u))  v |= 1u << 0;     /* raw PLL lock */
    if (g_cycles >= vms(5u) && !vid_stuck_before(2u))  v |= 1u << 1;     /* qualified lock */
    if (st == 6u || st == 7u)                          v |= 1u << 2;     /* fresh_calib */
    if (st == 7u)                                      v |= 1u << 3;     /* shell_run */
    v |= (uint32_t)st << 4;
    if (g_cycles >= vms(5u))                           v |= 1u << 8;     /* tmds_lock_q */
    if (g_cycles >= vms(6u))                           v |= 1u << 9;     /* DVI released */
    if (vid_cam_up())                                  v |= 1u << 10;
    if (cam_alive())                                   v |= 1u << 11;
    v |= (uint32_t)V.active << 12;
    return v;
}

static uint32_t vid_rd_reg(uint32_t off)
{
    vid_update();
    V.accesses++;
    switch (off) {
    case 0x000: return O.vid_bad_id ? 0x56494432u : 0x56494431u;
    case 0x004: return O.vid_caps;
    case 0x008: return V.ctrl;
    case 0x00C: return vid_status();
    case 0x010: return V.sticky;
    case 0x014: return (vid_cause(g_cycles) << 8) | vid_detail(g_cycles);
    case 0x018: return (g_cycles >= vms(5u) && !vid_stuck_before(2u)) ? 5u * 50000u : 0u;
    case 0x01C: return (vid_state(g_cycles) == 6u || vid_state(g_cycles) == 7u) ? (O.vid_run_ms - 1u) * 50000u : 0u;
    case 0x020: return V.vin;
    case 0x024: return V.vout;
    case 0x028: return V.crc_in;
    case 0x02C: return V.crc_out;
    case 0x030: return (V.loop_mism << 16) | V.loop_match;
    default: break;
    }
    if (off >= 0x040u && off <= 0x07Cu) {
        uint64_t from = V.perf_from > vms(O.vid_run_ms) ? V.perf_from : vms(O.vid_run_ms);   /* statistics start at RUN */

        return ((O.vid_caps & 4u) && (V.ctrl & 0x10u) && g_cycles >= from + vms(VID_PERF_WIN_MS)) ? 0x00C0FFE0u + (off - 0x040u) / 4u : 0u;
    }
    V.unmapped_reads++;
    return 0u;
}

static void vid_wr_reg(uint32_t off, uint32_t v)
{
    vid_update();
    V.accesses++;
    if (off != 0x008u) {
        V.ro_writes++;                          /* ignored by the hardware, but the firmware must never do it */
        return;
    }
    if (v & ~0x1Fu)
        V.bad_ctrl++;                           /* reserved bits must be written as 0 */
    if (v & 8u) {
        V.clr_at = g_cycles + VID_CLR_LAT;
        V.cmp_since_clr = V.ticks_since_clr = 0u;
        V.clr_writes++;
    }
    V.ctrl = v & 0x17u;
}

/* ------------------------------------------------------------ SYS model ---- */

static uint32_t sys_rd(uint32_t off)
{
    switch (off) {
    case 0x00: return 0x53595331u;
    case 0x04: return 20261107u;
    case 0x08: return (50u << 16) | O.neural_mhz;
    case 0x0C:
        S.status_reads++;
        return 1u | ((S.status_reads > O.pll_late) ? 2u : 0u) | (cam_alive() ? 8u : 0u) |   /* bit 3: camera PCLK alive */
               ((O.vid_present && vid_state(g_cycles) == 7u) ? 4u : 0u);                  /* bit 2: DDR3 shell RUN (V2) */
    case 0x10: return S.scratch0;
    case 0x14: return S.scratch1;
    case 0x18: return S.led;
    case 0x1C: return (uint32_t)(g_cycles / 16u);                   /* 50 MHz counter */
    case 0x20: return (O.no_engine ? 0u : 1u) | (O.cam_present ? 4u : 0u) | (O.vid_present ? 0xAu : 0u);
                                                                    /* bit 0 engine slice, 1 DDR3, 2 camera, 3 HDMI */
    default: break;
    }
    buserr("rd", SYS_BASE + off, "SYS undefined offset");
    return 0u;
}

static void sys_wr(uint32_t off, uint32_t v)
{
    switch (off) {
    case 0x10: S.scratch0 = v; return;
    case 0x14: S.scratch1 = v; return;
    case 0x18: S.led = v & 0x11Fu; return;
    default: break;
    }
    buserr("wr", SYS_BASE + off, "SYS read-only register or undefined offset");
}

/* ----------------------------------------------------------- UART model ---- */

static uint32_t uart_rd(uint32_t off)
{
    int dlab = (U.lcr & 0x80u) != 0u;
    switch (off) {
    case 0x14: return U.oscr;
    case 0x20:
        if (dlab)
            return U.dll;
        if (U.rx[U.rx_i] != '\0')
            return (uint8_t)U.rx[U.rx_i++];
        return 0u;
    case 0x24: return dlab ? U.dlm : U.ier;
    case 0x28: return 0x01u;                                        /* IIR: no interrupt pending */
    case 0x2C: return U.lcr;
    case 0x34: return 0x60u | ((U.rx[U.rx_i] != '\0') ? 1u : 0u);   /* THRE | TEMP | DR */
    default: break;
    }
    buserr("rd", UART_BASE + off, "UART undefined offset");
    return 0u;
}

static void uart_wr(uint32_t off, uint32_t v)
{
    int dlab = (U.lcr & 0x80u) != 0u;

    if (off == 0x20u && !dlab) {                                    /* THR */
        U.logging = 0;
        if (U.n < sizeof U.out)
            U.out[U.n++] = (char)v;
        return;
    }
    if (U.logging && U.nlog < 16u) {
        U.wlog[U.nlog].off = off;
        U.wlog[U.nlog].val = v;
        U.nlog++;
    }
    switch (off) {
    case 0x14: U.oscr = v; return;
    case 0x20: U.dll = v; return;                                   /* DLAB = 1 */
    case 0x24:
        if (dlab) U.dlm = v; else U.ier = v;
        return;
    case 0x28: U.fcr = v; return;
    case 0x2C: U.lcr = v; return;
    default: break;
    }
    buserr("wr", UART_BASE + off, "UART undefined offset");
}

/* ------------------------------------------------------------ dispatch ---- */

uint32_t eits_mock_rd32(uint32_t a)
{
    g_cycles += 100u;
    g_reads++;
    if (a & 3u) { buserr("rd", a, "unaligned"); return 0u; }
    if (a >= ENG_BASE && a < ENG_BASE + SLOT_SIZE)  return O.no_engine ? stub_rd(a - ENG_BASE) : eng_rd(a - ENG_BASE);
    if (a >= SYS_BASE && a < SYS_BASE + SLOT_SIZE)  return sys_rd(a - SYS_BASE);
    if (a >= CAM_BASE && a < CAM_BASE + SLOT_SIZE) {
        if (!O.cam_present) { buserr("rd", a, "CAM slot of a bitstream without the camera"); return 0u; }
        return cam_rd(a - CAM_BASE);
    }
    if (a >= VID_BASE && a < VID_BASE + SLOT_SIZE) {
        if (!O.vid_present) { buserr("rd", a, "VID slot of a bitstream without the V2 video block"); return 0u; }
        return vid_rd_reg(a - VID_BASE);
    }
    if (a >= UART_BASE && a < UART_BASE + 0x100u)   return uart_rd(a - UART_BASE);
    buserr("rd", a, "outside every mapped slot");
    return 0u;
}

void eits_mock_wr32(uint32_t a, uint32_t v)
{
    g_cycles += 60u;
    g_writes++;
    if (a & 3u) { buserr("wr", a, "unaligned"); return; }
    if (a >= ENG_BASE && a < ENG_BASE + SLOT_SIZE)  { if (O.no_engine) stub_wr(a - ENG_BASE, v); else eng_wr(a - ENG_BASE, v); return; }
    if (a >= SYS_BASE && a < SYS_BASE + SLOT_SIZE)  { sys_wr(a - SYS_BASE, v); return; }
    if (a >= CAM_BASE && a < CAM_BASE + SLOT_SIZE) {
        if (!O.cam_present) { buserr("wr", a, "CAM slot of a bitstream without the camera"); return; }
        cam_wr(a - CAM_BASE, v);
        return;
    }
    if (a >= VID_BASE && a < VID_BASE + SLOT_SIZE) {
        if (!O.vid_present) { buserr("wr", a, "VID slot of a bitstream without the V2 video block"); return; }
        vid_wr_reg(a - VID_BASE, v);
        return;
    }
    if (a >= UART_BASE && a < UART_BASE + 0x100u)   { uart_wr(a - UART_BASE, v); return; }
    buserr("wr", a, "outside every mapped slot");
}

/* ----------------------------------------------------------------- main ---- */

static void usage(void)
{
    puts("usage: mock_run [--hb N] [--rx STR] [--neural-mhz 25|50|80|100]\n"
         "                [--inject KIND:CODE:PIX:LANE] [--hang CODE[,CODE...]] [--fault CODE] [--wrong-id CODE]\n"
         "                [--reset-clears-enable] [--reset-keeps-irq] [--sticky-done] [--no-irq-latch] [--pll-late N]\n"
         "                [--w1c-latency CYCLES]\n"
         "                [--cam | --no-cam] [--cam-nack | --cam-stuck | --cam-no-pclk | --cam-cap-hang] [--cam-cfg-ms N]\n"
         "                [--cam-corrupt K] [--cam-bad-id] [--cam-ignore-arm N]\n"
         "                (camera model: CAM slot 0xE8020000, default on with EITS_V1_CAMERA)\n"
         "                [--vid | --no-vid] [--no-engine] [--vid-run-ms N] [--vid-shell-stuck STATE:CAUSE:DETAIL]\n"
         "                [--vid-leave-run MS] [--vid-leave-hold MS] [--vid-no-frames] [--vid-corrupt] [--vid-flip-after-clr K]\n"
         "                [--vid-sticky-after-clr MASK:K] [--vid-sticky-at MASK:MS] [--vid-src-stuck]\n"
         "                [--vid-bad-id] [--vid-caps VALUE]\n"
         "                (VID model: slot 0xE8030000, default on with EITS_V2_VID; --no-engine = V2A stub engine)\n"
         "  KIND: acc rq8 sc32 macerr rqerr s32err fa_rsvd fb_rsvd rsvd3c rsvd7c swap; CODE = job code (job number)");
}

int main(int argc, char **argv)
{
    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
        if (!strcmp(a, "--hb") && i + 1 < argc)                O.hb_limit = (unsigned)atoi(argv[++i]);
        else if (!strcmp(a, "--rx") && i + 1 < argc)           O.rx = argv[++i];
        else if (!strcmp(a, "--neural-mhz") && i + 1 < argc)   O.neural_mhz = (unsigned)atoi(argv[++i]);
        else if (!strcmp(a, "--inject") && i + 1 < argc) {
            char buf[64];
            strncpy(buf, argv[++i], sizeof buf - 1);
            buf[sizeof buf - 1] = '\0';
            char *kind = strtok(buf, ":"), *code = strtok(NULL, ":"), *pix = strtok(NULL, ":"), *lane = strtok(NULL, ":");
            if (!kind || !code || !pix || !lane) { usage(); return 2; }
            strncpy(O.inj_kind, kind, sizeof O.inj_kind - 1);
            O.inj_code = (uint32_t)strtoul(code, NULL, 0);
            O.inj_pix = (uint32_t)strtoul(pix, NULL, 0);
            O.inj_lane = (uint32_t)strtoul(lane, NULL, 0);
        }
        else if (!strcmp(a, "--hang") && i + 1 < argc) {
            char buf[64];
            strncpy(buf, argv[++i], sizeof buf - 1);
            buf[sizeof buf - 1] = '\0';
            for (char *t = strtok(buf, ","); t && O.n_hang < 8u; t = strtok(NULL, ","))
                O.hang[O.n_hang++] = (uint32_t)strtoul(t, NULL, 0);
        }
        else if (!strcmp(a, "--fault") && i + 1 < argc)        O.fault_code = (uint32_t)strtoul(argv[++i], NULL, 0);
        else if (!strcmp(a, "--wrong-id") && i + 1 < argc)     O.wrong_id_code = (uint32_t)strtoul(argv[++i], NULL, 0);
        else if (!strcmp(a, "--reset-clears-enable"))          O.reset_clears_enable = 1;
        else if (!strcmp(a, "--reset-keeps-irq"))              O.reset_keeps_irq = 1;
        else if (!strcmp(a, "--sticky-done"))                  O.sticky_done = 1;
        else if (!strcmp(a, "--no-irq-latch"))                 O.no_irq_latch = 1;
        else if (!strcmp(a, "--pll-late") && i + 1 < argc)     O.pll_late = (unsigned)atoi(argv[++i]);
        else if (!strcmp(a, "--w1c-latency") && i + 1 < argc)  O.w1c_latency = (unsigned)atoi(argv[++i]);
        else if (!strcmp(a, "--cam"))                          O.cam_present = 1;
        else if (!strcmp(a, "--no-cam"))                       O.cam_present = 0;
        else if (!strcmp(a, "--cam-nack"))                     O.cam_mode = CAM_NACK;
        else if (!strcmp(a, "--cam-stuck"))                    O.cam_mode = CAM_STUCK;
        else if (!strcmp(a, "--cam-no-pclk"))                  O.cam_mode = CAM_NO_PCLK;
        else if (!strcmp(a, "--cam-cap-hang"))                 O.cam_mode = CAM_CAP_HANG;
        else if (!strcmp(a, "--cam-cfg-ms") && i + 1 < argc)   O.cam_cfg_ms = (unsigned)atoi(argv[++i]);
        else if (!strcmp(a, "--cam-corrupt") && i + 1 < argc)  O.cam_corrupt_k = atoi(argv[++i]);
        else if (!strcmp(a, "--cam-bad-id"))                   O.cam_bad_id = 1;
        else if (!strcmp(a, "--cam-ignore-arm") && i + 1 < argc) O.cam_ignore_arm = atoi(argv[++i]);
        else if (!strcmp(a, "--vid"))                          O.vid_present = 1;
        else if (!strcmp(a, "--no-vid"))                       O.vid_present = 0;
        else if (!strcmp(a, "--no-engine"))                    O.no_engine = 1;
        else if (!strcmp(a, "--vid-run-ms") && i + 1 < argc) {
            O.vid_run_ms = (unsigned)atoi(argv[++i]);
            if (O.vid_run_ms < 8u)
                O.vid_run_ms = 8u;
        }
        else if (!strcmp(a, "--vid-shell-stuck") && i + 1 < argc) {
            char buf[64];
            strncpy(buf, argv[++i], sizeof buf - 1);
            buf[sizeof buf - 1] = '\0';
            char *st = strtok(buf, ":"), *ca = strtok(NULL, ":"), *de = strtok(NULL, ":");
            if (!st || !ca || !de) { usage(); return 2; }
            O.vid_stuck_state = (int)strtoul(st, NULL, 0);
            O.vid_stuck_cause = (unsigned)strtoul(ca, NULL, 0);
            O.vid_stuck_detail = (unsigned)strtoul(de, NULL, 0);
        }
        else if (!strcmp(a, "--vid-leave-run") && i + 1 < argc) O.vid_leave_ms = atoi(argv[++i]);
        else if (!strcmp(a, "--vid-leave-hold") && i + 1 < argc) O.vid_leave_hold_ms = (unsigned)atoi(argv[++i]);
        else if (!strcmp(a, "--vid-no-frames"))                O.vid_no_frames = 1;
        else if (!strcmp(a, "--vid-corrupt"))                  O.vid_corrupt = 1;
        else if (!strcmp(a, "--vid-flip-after-clr") && i + 1 < argc) O.vid_flip_after_clr = atoi(argv[++i]);
        else if (!strcmp(a, "--vid-sticky-after-clr") && i + 1 < argc) {
            char buf[64];
            strncpy(buf, argv[++i], sizeof buf - 1);
            buf[sizeof buf - 1] = '\0';
            char *m = strtok(buf, ":"), *k = strtok(NULL, ":");
            if (!m || !k) { usage(); return 2; }
            O.vid_sticky_mask = (uint32_t)strtoul(m, NULL, 0);
            O.vid_sticky_k = (unsigned)strtoul(k, NULL, 0);
        }
        else if (!strcmp(a, "--vid-sticky-at") && i + 1 < argc) {
            char buf[64];
            strncpy(buf, argv[++i], sizeof buf - 1);
            buf[sizeof buf - 1] = '\0';
            char *m = strtok(buf, ":"), *t = strtok(NULL, ":");
            if (!m || !t) { usage(); return 2; }
            O.vid_sticky_at_mask = (uint32_t)strtoul(m, NULL, 0);
            O.vid_sticky_at_ms = (unsigned)strtoul(t, NULL, 0);
        }
        else if (!strcmp(a, "--vid-src-stuck"))                O.vid_src_stuck = 1;
        else if (!strcmp(a, "--vid-bad-id"))                   O.vid_bad_id = 1;
        else if (!strcmp(a, "--vid-caps") && i + 1 < argc) {
            O.vid_caps = (uint32_t)strtoul(argv[++i], NULL, 0);
            O.vid_caps_set = 1;
        }
        else { usage(); return 2; }
    }
    if (O.neural_mhz != 25u && O.neural_mhz != 50u && O.neural_mhz != 80u && O.neural_mhz != 100u) { usage(); return 2; }
    if (!O.vid_caps_set)
        O.vid_caps = (O.no_engine ? 0u : 1u) | 4u;      /* [0] engine present, [2] perf monitor; SHELL sequencer, no cascade */
    U.rx = O.rx;

    eits_smoke_main();

    fwrite(U.out, 1, U.n, stdout);

    /* UART init check: exact register sequence of the proven predecessor driver for 50 MHz / 115200 */
    static const struct { uint32_t off, val; } expect[6] = {
        { 0x14, 14 }, { 0x2C, 0x80 }, { 0x20, 31 }, { 0x24, 0 }, { 0x2C, 0x03 }, { 0x28, 0x07 } };
    int seq_ok = (U.nlog == 6u);
    for (unsigned i = 0; seq_ok && i < 6u; i++)
        seq_ok = (U.wlog[i].off == expect[i].off && U.wlog[i].val == expect[i].val);
    uint32_t div = (U.dlm << 8) | U.dll;
    uint32_t baud = (U.oscr && div) ? (uint32_t)(50000000u / (U.oscr * div)) : 0u;
    printf("MOCK: bus_errors=%u res_reads_beyond_npix=%u reads=%u writes=%u uart_init=%s uart_baud=%u led=0x%03x"
           " cam_accesses=%u cam_ctrl_bad=%u cam_buf_early=%u cam_arms=%u\n",
           g_buserr, g_res_beyond, g_reads, g_writes, seq_ok ? "OK" : "BAD", baud, S.led,
           C.accesses, C.ctrl_bad, C.buf_early, C.arms);
#if defined(EITS_V2_VID) && (EITS_V2_VID + 0 != 0)
    vid_update();
    printf("MOCK-VID: accesses=%u ro_writes=%u unmapped_reads=%u bad_ctrl=%u clr=%u ctrl=0x%02x active=%u"
           " vin=%u vout=%u loop=%u/%u sticky=0x%03x state=%u engine_stub=%d\n",
           V.accesses, V.ro_writes, V.unmapped_reads, V.bad_ctrl, V.clr_writes, V.ctrl, V.active,
           V.vin, V.vout, V.loop_match, V.loop_mism, V.sticky, vid_state(g_cycles), O.no_engine);
#endif
    return 0;
}
