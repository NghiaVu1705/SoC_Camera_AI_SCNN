/*
 * main.c - EITS V0 smoke test for the Andes AE350 core on the Tang Mega 138K Pro.
 *
 * Everything is printed on UART2 (115200 8N1) as plain ASCII lines that start
 * with a tag, so a host can grep them:
 *   EITS-SMOKE V0 / FW / UART / SYS / SCRATCH / LED / CLK-MEAS / ENGINE /
 *   WINDOWS / JOB n / MISMATCH / RESULT / PERF / FAULT / FAULT-TEST / SMOKE / HB n
 *   and, with -DEITS_V1_CAMERA=1:  CAM / CAM-CAP / CAM-SUM / CAM-GRAY / CAM-ART /
 *   CAM-FILTERS / CAM-ENGINE / CAM-OUT / CAM-RESULT
 *   and, with -DEITS_V2_VID=1 (V2A / V2B bitstreams; implies the camera):  ENGINE: SKIP (V2A) /
 *   VID-ID / VID-SHELL / VID-LOOP / VID-RESULT / VID (one status line per second) / VID-PERF / VID-SRC
 *
 * Flow: SYS block + scratch patterns + LED walk -> clock cross-check ->
 * ENGINE identification, CTRL.ENABLE, SOFT_RESET -> CSR window read-back ->
 * table of self-test jobs compared lane by lane with the C golden model ->
 * fault injection and recovery -> [V1 camera: bring-up, one frame, sum check, gray
 * statistics, ASCII preview, frame -> engine filter-bank job] -> summary ->
 * heartbeat forever. Press 'r' on the UART to run everything again without a reset.
 *
 * Polling only (no PLIC, no interrupts), D-cache off. All register accesses are
 * 32-bit words (see ae350_soc.h). The numeric reference is src/eits_golden.c,
 * tested on the host against the Python oracle (make host-test).
 *
 * UNVERIFIED on hardware (no board was available when this was written): see
 * README.md "Assumptions".
 */
#include <stdint.h>

#include "ae350_soc.h"
#include "uart.h"
#include "console.h"
#include "eits_regs.h"
#include "eits_engine.h"
#include "eits_golden.h"
#include "eits_jobs.h"
#include "eits_cam.h"
#include "vid.h"

#define SMOKE_VERSION      "V0"
#define FIRST_MISMATCHES   8u               /* detailed MISMATCH lines printed */
#define MAX_INFRA_FAILS    3u               /* abort the job table after this many in a row */
#define FAULT_JOB_ID       0x77u
#define RECHECK_JOB_ID     0x78u
#define SUMMARY_EVERY_HB   10u

/* Host test build: main() becomes eits_smoke_main() and the heartbeat loop can end. */
#ifdef HOST_TEST
#define SMOKE_MAIN eits_smoke_main
extern int eits_host_stop(unsigned hb_count);
#define HB_STOP(n) eits_host_stop(n)
#else
#define SMOKE_MAIN main
#define HB_STOP(n) 0
#endif

typedef struct {
    int      sys_ok, ident_ok, windows_ok, jobs_ok, fault_ok;
#if EITS_WITH_CAMERA
    int      cam_ok;
#endif
#if EITS_WITH_VID
    int      vid_ok;
    int      vid_present;                   /* SYS.FEATURES says the VID slot exists */
    int      has_engine;                    /* the engine slot may be touched (V2B); V2A has a stub there */
#endif
    unsigned jobs_total, jobs_run, jobs_failed, jobs_skipped, lanes;
    unsigned mism_total, mism_printed, notes;
    uint32_t macs_total, cycles_total, neural_mhz;
    unsigned cur_job;                       /* number shown in MISMATCH lines */
} smoke_t;

static smoke_t g_smoke;
static eits_job_t g_job;
static eits_result_t g_hw, g_exp;

/* ------------------------------------------------------------ helpers ---- */

static const char *pf(int ok)
{
    return ok ? "PASS" : "FAIL";
}

/* Print "<tag>: FAIL <what>" when `cond` is false; returns cond. */
static int chk(int cond, const char *tag, const char *what)
{
    if (!cond)
        con_printf("%s: FAIL %s\n", tag, what);
    return cond;
}

static uint32_t sys_rd(uint32_t off)
{
    return mmio_rd32(EITS_SYS_BASE + off);
}

static void sys_wr(uint32_t off, uint32_t v)
{
    mmio_wr32(EITS_SYS_BASE + off, v);
}

/* ---------------------------------------------------------------- SYS ---- */

/* The neural PLL may lock a little after the CPU starts: wait up to 200 ms. */
static uint32_t sys_wait_pll(void)
{
    const uint32_t both = EITS_SYS_STATUS_PLL_AE350_LOCK | EITS_SYS_STATUS_PLL_NEURAL_LOCK;
    uint32_t t0 = cpu_cycles();
    uint32_t st = sys_rd(EITS_SYS_STATUS);

    for (uint32_t n = 0; n < 1000000u && (st & both) != both; n++) {
        if ((uint32_t)(cpu_cycles() - t0) > AE350_CPU_CLK_HZ / 5u)
            break;
        st = sys_rd(EITS_SYS_STATUS);
    }
    return st;
}

/* Write a pair into SCRATCH0/SCRATCH1, read both back; returns mismatching reads. */
static unsigned scratch_pair(uint32_t a, uint32_t b, unsigned *printed)
{
    unsigned errs = 0u;

    sys_wr(EITS_SYS_SCRATCH0, a);
    sys_wr(EITS_SYS_SCRATCH1, b);
    uint32_t ra = sys_rd(EITS_SYS_SCRATCH0);
    uint32_t rb = sys_rd(EITS_SYS_SCRATCH1);

    if (ra != a) {
        errs++;
        if ((*printed)++ < 4u)
            con_printf("SCRATCH: FAIL SCRATCH0 wrote=0x%08x read=0x%08x (SCRATCH1 held 0x%08x)\n", PU(a), PU(ra), PU(b));
    }
    if (rb != b) {
        errs++;
        if ((*printed)++ < 4u)
            con_printf("SCRATCH: FAIL SCRATCH1 wrote=0x%08x read=0x%08x (SCRATCH0 held 0x%08x)\n", PU(b), PU(rb), PU(a));
    }
    return errs;
}

/* patterns + walking 1 + walking 0, each with a different value in the neighbour register */
static unsigned scratch_test(unsigned *pairs)
{
    const uint32_t s0 = sys_rd(EITS_SYS_SCRATCH0);
    const uint32_t s1 = sys_rd(EITS_SYS_SCRATCH1);
    unsigned errs = 0u, printed = 0u, n = 0u;

    static const uint32_t PAT[4] = { 0x00000000u, 0xFFFFFFFFu, 0xA5A5A5A5u, 0x5A5A5A5Au };
    for (unsigned i = 0; i < 4u; i++) {
        errs += scratch_pair(PAT[i], ~PAT[i], &printed);
        errs += scratch_pair(~PAT[i], PAT[i], &printed);
        n += 2u;
    }
    errs += scratch_pair(0x00000000u, 0x00000000u, &printed);
    errs += scratch_pair(0xFFFFFFFFu, 0xFFFFFFFFu, &printed);
    n += 2u;
    for (unsigned b = 0; b < 32u; b++) {
        errs += scratch_pair(1u << b, 1u << (31u - b), &printed);           /* walking 1 */
        errs += scratch_pair(~(1u << b), ~(1u << (31u - b)), &printed);     /* walking 0 */
        n += 2u;
    }
    sys_wr(EITS_SYS_SCRATCH0, s0);
    sys_wr(EITS_SYS_SCRATCH1, s1);
    *pairs = n;
    return errs;
}

static void sys_test(smoke_t *s)
{
    int ok = 1;
    uint32_t id = sys_rd(EITS_SYS_ID);
    uint32_t build = sys_rd(EITS_SYS_BUILD);
    uint32_t clk = sys_rd(EITS_SYS_CLK_INFO);
    uint32_t feat = sys_rd(EITS_SYS_FEATURES);
    uint32_t st = sys_wait_pll();
    uint32_t neural = clk & EITS_SYS_CLK_INFO_NEURAL_MASK;
    uint32_t ahb = (clk & EITS_SYS_CLK_INFO_AHB_MASK) >> EITS_SYS_CLK_INFO_AHB_SHIFT;

    con_printf("SYS: ID=0x%08x BUILD=%u CLK_INFO=0x%08x STATUS=0x%08x FEATURES=0x%08x\n",
               PU(id), PU(build), PU(clk), PU(st), PU(feat));
    con_printf("SYS: ahb_apb=%uMHz neural=%uMHz pll_ae350=%u pll_neural=%u ddr_calib=%u camera=%u"
               " feat_engine=%u ddr3=%u camera_f=%u hdmi=%u\n",
               PU(ahb), PU(neural),
               PU(st & EITS_SYS_STATUS_PLL_AE350_LOCK), PU((st & EITS_SYS_STATUS_PLL_NEURAL_LOCK) != 0u),
               PU((st & EITS_SYS_STATUS_DDR_CALIB) != 0u), PU((st & EITS_SYS_STATUS_CAMERA_ALIVE) != 0u),
               PU((feat & EITS_SYS_FEATURES_ENGINE_SLICE) != 0u), PU((feat & EITS_SYS_FEATURES_DDR3) != 0u),
               PU((feat & EITS_SYS_FEATURES_CAMERA) != 0u), PU((feat & EITS_SYS_FEATURES_HDMI) != 0u));

    ok &= chk(id == EITS_SYS_ID_VALUE, "SYS", "ID != 0x53595331");
    ok &= chk(ahb == EITS_SYS_AHB_MHZ, "SYS", "CLK_INFO[31:16] (AHB/APB MHz) != 50");
#if EITS_WITH_VID
    s->vid_present = vid_slot_present(feat);
    s->has_engine = vid_has_engine(feat);               /* V2A: the engine slot is a stub, it is never touched */
    if (s->has_engine)
        ok &= chk(neural == 100u || neural == 80u || neural == 50u || neural == 25u, "SYS",
                  "CLK_INFO[15:0] (neural MHz) not 100/80/50/25");
#else
    ok &= chk(neural == 100u || neural == 50u || neural == 25u, "SYS", "CLK_INFO[15:0] (neural MHz) not 100/50/25");
#endif
    ok &= chk((st & EITS_SYS_STATUS_PLL_AE350_LOCK) != 0u, "SYS", "PLL AE350 not locked");
    ok &= chk((st & EITS_SYS_STATUS_PLL_NEURAL_LOCK) != 0u, "SYS", "PLL neural not locked");
#if !EITS_WITH_VID
    ok &= chk((feat & EITS_SYS_FEATURES_ENGINE_SLICE) != 0u, "SYS", "FEATURES.engine_slice = 0");
#endif
    if (!(build >= 20260101u && build <= 20991231u)) {
        s->notes++;
        con_printf("NOTE: SYS.BUILD=%u is not a decimal yyyymmdd date\n", PU(build));
    }

    unsigned pairs = 0u;
    unsigned errs = scratch_test(&pairs);
    con_printf("SCRATCH: %s pairs=%u errors=%u (0/FFFFFFFF/A5A5A5A5/5A5A5A5A + walking 1 + walking 0)\n",
               pf(errs == 0u), PU(pairs), PU(errs));
    ok &= (errs == 0u);

    s->neural_mhz = neural;
    s->sys_ok = ok;
}

static void led_walk(smoke_t *s)
{
    const uint32_t saved = sys_rd(EITS_SYS_LED);
    unsigned errs = 0u;

    for (unsigned step = 0; step < 8u; step++) {
        unsigned idx = (step < 5u) ? step : (8u - step);                    /* 0 1 2 3 4 3 2 1 */
        uint32_t v = EITS_SYS_LED_OVERRIDE | (1u << idx);
        sys_wr(EITS_SYS_LED, v);
        if ((sys_rd(EITS_SYS_LED) & EITS_SYS_LED_RW_MASK) != v)
            errs++;
        cpu_wait_cycles(AE350_CPU_CLK_HZ / 12u);                            /* ~83 ms */
    }
    sys_wr(EITS_SYS_LED, saved);
    uint32_t back = sys_rd(EITS_SYS_LED) & EITS_SYS_LED_RW_MASK;
    int ok = (errs == 0u) && (back == (saved & EITS_SYS_LED_RW_MASK));
    con_printf("LED: %s walk=8 steps saved=0x%03x restored=0x%03x errors=%u\n",
               pf(ok), PU(saved & EITS_SYS_LED_RW_MASK), PU(back), PU(errs));
    s->sys_ok &= ok;
}

/*
 * Cross-check the three clocks over a ~2 ms window of the 50 MHz SYS.UPTIME:
 * mcycle (core, expect 800 MHz) and ENGINE.CYCLE_CNT (clk_neural vs CLK_INFO).
 * Informational: a deviation prints WARN but does not fail the smoke test.
 */
static void clock_measure(smoke_t *s)
{
    uint32_t u0 = sys_rd(EITS_SYS_UPTIME);
    uint32_t c0 = cpu_cycles();
    uint32_t n0 = eits_rd(EITS_ENG_CYCLE_CNT);
    uint32_t u1 = u0;

    for (uint32_t n = 0; n < 200000u; n++) {
        u1 = sys_rd(EITS_SYS_UPTIME);
        if ((uint32_t)(u1 - u0) >= 100000u)                                 /* 2 ms at 50 MHz */
            break;
    }
    uint32_t c1 = cpu_cycles();
    uint32_t n1 = eits_rd(EITS_ENG_CYCLE_CNT);
    uint32_t du = u1 - u0, dc = c1 - c0, dn = n1 - n0;

    if (du < 1000u) {                                                       /* UPTIME did not advance */
        con_printf("CLK-MEAS: WARN SYS.UPTIME did not advance (du=%u dc=%u dn=%u)\n", PU(du), PU(dc), PU(dn));
        return;
    }
    uint32_t cpu_mhz = (dc / du) * 50u + ((dc % du) * 50u) / du;            /* dc * 50 / du without overflow */
    uint32_t neu_mhz = (dn / du) * 50u + ((dn % du) * 50u) / du;
    int cpu_ok = (cpu_mhz >= 720u && cpu_mhz <= 880u);
    int neu_ok = (s->neural_mhz != 0u) && (neu_mhz * 100u >= s->neural_mhz * 95u) &&
                 (neu_mhz * 100u <= s->neural_mhz * 105u);
    con_printf("CLK-MEAS: %s cpu=%uMHz (expect 800) neural=%uMHz (CLK_INFO %u) window=%u ticks of 50 MHz\n",
               (cpu_ok && neu_ok) ? "OK" : "WARN", PU(cpu_mhz), PU(neu_mhz), PU(s->neural_mhz), PU(du));
}

#if EITS_WITH_VID
/*
 * V2A bitstream: SYS.FEATURES.engine_slice = 0 and the ENGINE slot is a register-only stub that answers
 * AHB ERROR to almost every offset (a load fault stops the core in trap.c), so not one access is made. The
 * engine flags count as passed because there is nothing to run (the summary prints them as SKIP); the CPU
 * clock is still cross-checked against SYS.UPTIME.
 */
static void engine_skip(smoke_t *s)
{
    uint32_t u0 = sys_rd(EITS_SYS_UPTIME);
    uint32_t c0 = cpu_cycles();
    uint32_t u1 = u0;

    con_printf("ENGINE: SKIP no-engine SYS.FEATURES=0x%08x (V2A bitstream: the engine slot is a stub that answers AHB ERROR, "
               "it is not touched)\n", PU(sys_rd(EITS_SYS_FEATURES)));
    for (uint32_t n = 0; n < 200000u; n++) {
        u1 = sys_rd(EITS_SYS_UPTIME);
        if ((uint32_t)(u1 - u0) >= 100000u)                                 /* 2 ms at 50 MHz */
            break;
    }
    uint32_t dc = (uint32_t)(cpu_cycles() - c0), du = u1 - u0;

    if (du < 1000u) {
        con_printf("CLK-MEAS: WARN SYS.UPTIME did not advance (du=%u dc=%u)\n", PU(du), PU(dc));
    } else {
        uint32_t cpu_mhz = (dc / du) * 50u + ((dc % du) * 50u) / du;
        con_printf("CLK-MEAS: %s cpu=%uMHz (expect 800) neural=n/a (no engine) window=%u ticks of 50 MHz\n",
                   (cpu_mhz >= 720u && cpu_mhz <= 880u) ? "OK" : "WARN", PU(cpu_mhz), PU(du));
    }
    s->ident_ok = s->windows_ok = s->jobs_ok = s->fault_ok = 1;
}
#endif

/* ------------------------------------------------------------- ENGINE ---- */

static void engine_ident(smoke_t *s)
{
    int ok = 1;
    uint32_t id = eits_rd(EITS_ENG_ID);
    uint32_t ver = eits_rd(EITS_ENG_VERSION);
    uint32_t caps = eits_rd(EITS_ENG_CAPS);
    uint32_t clk = eits_rd(EITS_ENG_CLK_INFO);
    uint32_t st0 = eits_rd(EITS_ENG_STATUS);
    uint32_t mhz = clk & EITS_ENG_CLK_INFO_MHZ_MASK;

    con_printf("ENGINE: ID=0x%08x VERSION=0x%08x CAPS=0x%08x CLK_INFO=0x%08x (%uMHz) STATUS0=0x%08x\n",
               PU(id), PU(ver), PU(caps), PU(clk), PU(mhz), PU(st0));
    con_printf("ENGINE: caps selftest_slice=%u dma_seq=%u full_graph=%u n_pe=%u k_max=%u pix_max=%u\n",
               PU(caps & EITS_ENG_CAPS_SELFTEST_SLICE), PU((caps & EITS_ENG_CAPS_DMA_SEQ) != 0u),
               PU((caps & EITS_ENG_CAPS_FULL_GRAPH) != 0u),
               PU((caps & EITS_ENG_CAPS_N_PE_MASK) >> EITS_ENG_CAPS_N_PE_SHIFT),
               PU((caps & EITS_ENG_CAPS_K_MAX_MASK) >> EITS_ENG_CAPS_K_MAX_SHIFT),
               PU((caps & EITS_ENG_CAPS_PIX_MAX_MASK) >> EITS_ENG_CAPS_PIX_MAX_SHIFT));

    ok &= chk(id == EITS_ENG_ID_VALUE, "ENGINE", "ID != 0x45495453");
    ok &= chk(ver == EITS_ENG_VERSION_V0, "ENGINE", "VERSION != 1");
    ok &= chk((caps & EITS_ENG_CAPS_SELFTEST_SLICE) != 0u, "ENGINE", "CAPS.selftest_slice = 0");
    ok &= chk((caps & EITS_ENG_CAPS_N_PE_MASK) == (EITS_N_PE << EITS_ENG_CAPS_N_PE_SHIFT), "ENGINE", "CAPS.n_pe != 12");
    ok &= chk((caps & EITS_ENG_CAPS_K_MAX_MASK) == (EITS_K_MAX << EITS_ENG_CAPS_K_MAX_SHIFT), "ENGINE", "CAPS.k_max != 4");
    ok &= chk((caps & EITS_ENG_CAPS_PIX_MAX_MASK) == (EITS_PIX_MAX << EITS_ENG_CAPS_PIX_MAX_SHIFT), "ENGINE", "CAPS.pix_max != 8");
#if EITS_WITH_VID
    ok &= chk(mhz == 100u || mhz == 80u || mhz == 50u || mhz == 25u, "ENGINE", "CLK_INFO not 100/80/50/25 MHz");
#else
    ok &= chk(mhz == 100u || mhz == 50u || mhz == 25u, "ENGINE", "CLK_INFO not 100/50/25 MHz");
#endif
    ok &= chk(mhz == s->neural_mhz, "ENGINE", "CLK_INFO differs from SYS.CLK_INFO[15:0]");
    if (mhz != 0u)
        s->neural_mhz = mhz;
    if (s->neural_mhz == 0u)
        s->neural_mhz = 100u;                       /* only used for the MAC/s print */

    /* JOB_DESC: RW, only [31:5] are specified */
    uint32_t jd_a = 0xA5A5A5A0u, jd_b = 0x5A5A5A40u;
    eits_wr(EITS_ENG_JOB_DESC, jd_a);
    uint32_t ra = eits_rd(EITS_ENG_JOB_DESC) & EITS_ENG_JOB_DESC_ADDR_MASK;
    eits_wr(EITS_ENG_JOB_DESC, jd_b);
    uint32_t rb = eits_rd(EITS_ENG_JOB_DESC) & EITS_ENG_JOB_DESC_ADDR_MASK;
    eits_wr(EITS_ENG_JOB_DESC, 0u);
    ok &= chk(ra == (jd_a & EITS_ENG_JOB_DESC_ADDR_MASK) && rb == (jd_b & EITS_ENG_JOB_DESC_ADDR_MASK),
              "ENGINE", "JOB_DESC[31:5] read-back");

    /* enable, then soft reset (the order the bring-up asked for) */
    int rc = eits_enable();
    ok &= chk(rc == EITS_OK, "ENGINE", "STATUS.ENABLED did not rise after CTRL.ENABLE");
    uint32_t ctrl_after = 0u;
    rc = eits_soft_reset(&ctrl_after);
    uint32_t st1 = eits_rd(EITS_ENG_STATUS);
    con_printf("ENGINE: enable+soft_reset rc=%d CTRL_after_reset=0x%08x STATUS=0x%08x (safe_boundary=%u)\n",
               rc, PU(ctrl_after), PU(st1), PU((st1 & EITS_ENG_STATUS_SAFE_MASK) == EITS_ENG_STATUS_SAFE_MASK));
    ok &= chk(rc == EITS_OK, "ENGINE", "SOFT_RESET did not return to an idle, enabled engine");

    con_printf("ENGINE-ID: %s\n", pf(ok));
    s->ident_ok = ok;
}

/* Read-back of every writable window, address-dependent data, two passes (value and complement). */
static unsigned window_pass(uint32_t salt, unsigned *printed)
{
    static const struct {
        const char *name;
        uint32_t    off;
        unsigned    words;
        uint32_t    mask;
    } W[] = {
        { "BIAS",   EITS_ENG_BIAS_BASE,   EITS_N_PE,               0xFFFFFFFFu },
        { "RQ_M",   EITS_ENG_RQ_M_BASE,   EITS_N_PE,               EITS_M_MASK },
        { "RQ_SH",  EITS_ENG_RQ_SH_BASE,  EITS_N_PE,               EITS_SH_MASK },
        { "SRC",    EITS_ENG_SRC_BASE,    EITS_PIX_MAX * 4u * 4u,  0xFFFFFFFFu },
        { "WEIGHT", EITS_ENG_WEIGHT_BASE, EITS_K_MAX * EITS_N_PE * 4u, 0xFFFFFFFFu },
    };
    unsigned errs = 0u;

    for (unsigned k = 0; k < sizeof W / sizeof W[0]; k++)
        for (unsigned i = 0; i < W[k].words; i++)
            eits_wr(W[k].off + 4u * i, (((W[k].off + 4u * i) * 0x9E3779B1u) ^ salt ^ (i * 0x01010101u)) & W[k].mask);
    for (unsigned k = 0; k < sizeof W / sizeof W[0]; k++)
        for (unsigned i = 0; i < W[k].words; i++) {
            uint32_t want = (((W[k].off + 4u * i) * 0x9E3779B1u) ^ salt ^ (i * 0x01010101u)) & W[k].mask;
            uint32_t got = eits_rd(W[k].off + 4u * i) & W[k].mask;
            if (got != want) {
                errs++;
                if ((*printed)++ < 4u)
                    con_printf("WINDOWS: FAIL %s[%u] off=0x%03x wrote=0x%08x read=0x%08x\n",
                               W[k].name, PU(i), PU(W[k].off + 4u * i), PU(want), PU(got));
            }
        }
    return errs;
}

static void window_test(smoke_t *s)
{
    unsigned printed = 0u;
    unsigned errs = window_pass(0xA5C3E1F7u, &printed);
    errs += window_pass(0x5A3C1E08u, &printed);

    /* ST_CFG: only legal combinations (a cfg fault is checked at submit time, see FAULT-TEST) */
    static const uint32_t CFG[4] = { 0x337u, 0x000u, 0x225u, 0x112u };
    for (unsigned i = 0; i < 4u; i++) {
        eits_wr(EITS_ENG_ST_CFG, CFG[i]);
        uint32_t got = eits_rd(EITS_ENG_ST_CFG) & EITS_ENG_ST_CFG_RW_MASK;
        if (got != CFG[i]) {
            errs++;
            if (printed++ < 4u)
                con_printf("WINDOWS: FAIL ST_CFG wrote=0x%08x read=0x%08x\n", PU(CFG[i]), PU(got));
        }
    }
    con_printf("WINDOWS: %s errors=%u (BIAS, RQ_M, RQ_SH, SRC, WEIGHT, ST_CFG read-back)\n", pf(errs == 0u), PU(errs));
    s->windows_ok = (errs == 0u);
}

/* ---------------------------------------------------------- job table ---- */

static void diff_cb(void *ctx, unsigned pix, unsigned lane, const char *field, uint32_t hw, uint32_t exp)
{
    smoke_t *s = (smoke_t *)ctx;

    s->mism_total++;
    if (s->mism_printed >= FIRST_MISMATCHES)
        return;
    s->mism_printed++;
    if (lane == EITS_LANE_NA)
        con_printf("MISMATCH job=%u pix=%u lane=- field=%s hw=0x%08x exp=0x%08x\n",
                   s->cur_job, pix, field, PU(hw), PU(exp));
    else
        con_printf("MISMATCH job=%u pix=%u lane=%u field=%s hw=0x%08x(%d) exp=0x%08x(%d)\n",
                   s->cur_job, pix, lane, field, PU(hw), PD(hw), PU(exp), PD(exp));
}

typedef struct {
    int      pass;
    int      infra;         /* timeout / not idle / fault: the engine did not run the job */
    uint32_t cycles;
    unsigned lanes;
    uint32_t macs;
} job_out_t;

/* how a job is called in the log: "JOB 7", "JOB 1-recheck", "CAM-ENGINE" */
typedef struct {
    const char *tag;
    unsigned    no;         /* 0: print only the tag */
    const char *suffix;
} job_label_t;

static void put_label(const job_label_t *l)
{
    if (l->no != 0u)
        con_printf("%s %u%s", l->tag, PU(l->no), l->suffix);
    else
        con_puts(l->tag);
}

static void put_note_label(const job_label_t *l)
{
    if (l->no != 0u)
        con_printf("job %u%s", PU(l->no), l->suffix);
    else
        con_puts(l->tag);
}

typedef struct {
    int      infra;         /* the engine did not run the job */
    int      ctl_ok;        /* JOB_DONE_ID, FAULT_INFO and ST_STATUS as the doc says */
    unsigned mism;          /* mismatching result fields against the golden model */
    uint32_t cycles, done_id, fault, stst;
} run_info_t;

/*
 * Run the job that sits in g_job on the engine with code `id` and compare the result with g_exp
 * (golden result of the same job). Prints the failure line when the engine does not run the job
 * (ri->infra = 1) and the NOTE lines for tolerated deviations; the caller prints the result line.
 */
static void run_prepared(smoke_t *s, const job_label_t *lab, uint32_t id, const char *name, run_info_t *ri)
{
    ri->infra = 0;
    ri->ctl_ok = 0;
    ri->mism = 0u;
    ri->cycles = ri->done_id = ri->fault = ri->stst = 0u;

    const unsigned n_pix = g_job.n_pix;
    const unsigned k = g_job.k_blocks;

    /* idle, with the JOB_DONE latch cleared (and the clear landed), before the submit */
    uint32_t irq0 = eits_rd(EITS_ENG_IRQ_STATUS);
    if (irq0 & EITS_ENG_IRQ_STATUS_JOB_DONE)
        (void)eits_clear_irq_wait(EITS_ENG_IRQ_STATUS_JOB_DONE, EITS_TIMEOUT_SHORT_CYCLES);
    uint32_t st0 = eits_rd(EITS_ENG_STATUS);
    irq0 = eits_rd(EITS_ENG_IRQ_STATUS);
    if ((st0 & (EITS_ENG_STATUS_BUSY | EITS_ENG_STATUS_GUARD_FAILED)) ||
        (irq0 & (EITS_ENG_IRQ_STATUS_JOB_DONE | EITS_ENG_IRQ_STATUS_FAULT))) {
        put_label(lab);
        con_printf(": FAIL not-idle STATUS=0x%08x IRQ_STATUS=0x%08x FAULT_INFO=0x%08x name=%s\n",
                   PU(st0), PU(irq0), PU(eits_rd(EITS_ENG_FAULT_INFO)), name);
        ri->infra = 1;
        return;
    }

    if (eits_load_job(&g_job) != EITS_OK) {
        put_label(lab);
        con_printf(": FAIL bad-geometry n_pix=%u k=%u name=%s\n", n_pix, k, name);
        ri->infra = 1;
        return;
    }

    /* a STATUS.DONE that is already 1 here is a leftover: only the JOB_DONE latch can announce this job */
    const int stale_done = (st0 & EITS_ENG_STATUS_DONE) != 0u;
    eits_submit(id);

    eits_wait_t w;
    int rc = eits_wait_done(&w, EITS_TIMEOUT_JOB_CYCLES, stale_done);
    if (rc != EITS_OK) {
        put_label(lab);
        con_printf(": FAIL %s STATUS=0x%08x IRQ_STATUS=0x%08x FAULT_INFO=0x%08x ST_STATUS=0x%08x polls=%u%s name=%s\n",
                   (rc == EITS_E_FAULT) ? "fault" : "timeout",
                   PU(w.status), PU(w.irq), PU(eits_rd(EITS_ENG_FAULT_INFO)), PU(eits_rd(EITS_ENG_ST_STATUS)),
                   PU(w.polls), stale_done ? " (STATUS.DONE was already set before the submit)" : "", name);
        ri->infra = 1;
        return;
    }
    if (!w.latch || (!w.done_bit && !stale_done)) {
        s->notes++;
        con_puts("NOTE: ");
        put_note_label(lab);
        con_printf(" completed with %s\n", w.latch ? "IRQ_STATUS.JOB_DONE but STATUS.DONE clear"
                                                   : "STATUS.DONE but no IRQ_STATUS.JOB_DONE latch");
    }

    ri->cycles = eits_rd(EITS_ENG_CYCLES);
    ri->done_id = eits_rd(EITS_ENG_JOB_DONE_ID);
    ri->fault = eits_rd(EITS_ENG_FAULT_INFO);
    ri->stst = eits_rd(EITS_ENG_ST_STATUS);
    eits_read_results(n_pix, &g_hw);
    eits_clear_irq(EITS_ENG_IRQ_STATUS_JOB_DONE);

    ri->mism = eits_result_diff(&g_hw, &g_exp, n_pix, diff_cb, s);

    ri->ctl_ok = (ri->done_id == id) && ((ri->fault & EITS_ENG_FAULT_INFO_CAUSE_MASK) == 0u) &&
                 (ri->stst & EITS_ENG_ST_STATUS_DONE) && !(ri->stst & EITS_ENG_ST_STATUS_CFG_ERROR);

    /* informational: ST_STATUS any-flags and pix_done (semantics only loosely specified) */
    uint32_t mac_any = 0u, rq_any = 0u;
    for (unsigned p = 0; p < n_pix; p++) {
        mac_any |= g_exp.pix[p].flags_a & EITS_RES_LANE_MASK;
        rq_any |= (g_exp.pix[p].flags_a >> EITS_RES_FLAGS_A_RQ_SHIFT) & EITS_RES_LANE_MASK;
    }
    uint32_t pd = (ri->stst & EITS_ENG_ST_STATUS_PIX_DONE_MASK) >> EITS_ENG_ST_STATUS_PIX_DONE_SHIFT;
    if (((ri->stst & EITS_ENG_ST_STATUS_MAC_ERR_ANY) != 0u) != (mac_any != 0u) ||
        ((ri->stst & EITS_ENG_ST_STATUS_RQ_ERR_ANY) != 0u) != (rq_any != 0u) ||
        !(pd == n_pix || pd == ((1u << n_pix) - 1u))) {
        s->notes++;
        con_puts("NOTE: ");
        put_note_label(lab);
        con_printf(" ST_STATUS=0x%08x differs from the expected any-flags/pix_done (mac_any=%u rq_any=%u n_pix=%u)\n",
                   PU(ri->stst), PU(mac_any != 0u), PU(rq_any != 0u), n_pix);
    }
}

/* "<label>: PASS|FAIL cycles=.. macs=.. rate=..MMAC/s name=.. k=.. n=.." (+ details on a failure) */
static void print_result_line(const job_label_t *lab, const run_info_t *ri, int pass, uint32_t id,
                              const char *name, uint32_t neural_mhz)
{
    const unsigned n_pix = g_job.n_pix;
    const unsigned k = g_job.k_blocks;
    const uint32_t macs = (uint32_t)n_pix * k * EITS_N_PE * EITS_VEC_LEN;
    uint32_t mmacs = (ri->cycles != 0u) ? (macs * neural_mhz) / ri->cycles : 0u;   /* MMAC/s */

    put_label(lab);
    con_printf(": %s cycles=%u macs=%u rate=%uMMAC/s name=%s k=%u n=%u", pf(pass),
               PU(ri->cycles), PU(macs), PU(mmacs), name, k, n_pix);
    if (!ri->ctl_ok)
        con_printf(" ctl: done_id=0x%x(want 0x%x) fault=0x%08x ST_STATUS=0x%08x", PU(ri->done_id), PU(id),
                   PU(ri->fault), PU(ri->stst));
    if (ri->mism != 0u)
        con_printf(" mismatches=%u", PU(ri->mism));
    con_puts("\n");
}

/*
 * Build job `idx`, run it on the engine with code `id`, compare with the golden
 * model and print one "JOB <no><suffix>: ..." line. Does not touch the global counters.
 */
static void execute_job(smoke_t *s, unsigned idx, uint32_t id, unsigned no, const char *suffix, job_out_t *out)
{
    out->pass = 0;
    out->infra = 0;
    out->cycles = 0u;
    out->lanes = 0u;
    out->macs = 0u;

    const char *name = eits_job_name(idx);
    eits_job_build(idx, &g_job);
    eits_golden_run(&g_job, &g_exp);

    const job_label_t lab = { "JOB", no, suffix };
    run_info_t ri;
    run_prepared(s, &lab, id, name, &ri);
    if (ri.infra) {
        out->infra = 1;
        return;
    }

    out->pass = (ri.mism == 0u) && ri.ctl_ok;
    out->cycles = ri.cycles;
    out->lanes = (unsigned)g_job.n_pix * EITS_N_PE;
    out->macs = (uint32_t)g_job.n_pix * g_job.k_blocks * EITS_N_PE * EITS_VEC_LEN;
    print_result_line(&lab, &ri, out->pass, id, name, s->neural_mhz);
}

static void run_table(smoke_t *s)
{
    const unsigned n = eits_jobs_count();
    unsigned infra_in_row = 0u;

    s->jobs_total = n;
    for (unsigned i = 0; i < n; i++) {
        if (infra_in_row >= MAX_INFRA_FAILS) {
            s->jobs_skipped = n - i;
            con_printf("RESULT: ABORT after %u consecutive engine failures, %u jobs skipped\n",
                       PU(infra_in_row), PU(s->jobs_skipped));
            break;
        }
        s->cur_job = i + 1u;

        job_out_t o;
        execute_job(s, i, i + 1u, i + 1u, "", &o);          /* job code = job number (1..N, fits 8 bits) */
        s->jobs_run++;
        if (!o.pass)
            s->jobs_failed++;
        s->lanes += o.lanes;
        s->macs_total += o.macs;
        s->cycles_total += o.cycles;
        if (o.infra) {
            infra_in_row++;
            uint32_t ctrl = 0u;                             /* try to bring the engine back */
            int rc = eits_soft_reset(&ctrl);
            con_printf("ENGINE: recovery soft_reset rc=%d STATUS=0x%08x\n", rc, PU(eits_rd(EITS_ENG_STATUS)));
        } else {
            infra_in_row = 0u;
        }
    }

    s->jobs_ok = (s->jobs_run == s->jobs_total) && (s->jobs_failed == 0u) && (s->mism_total == 0u);
    if (s->jobs_ok)
        con_printf("RESULT: PASS (jobs=%u, lanes=%u)\n", PU(s->jobs_run), PU(s->lanes));
    else
        con_printf("RESULT: FAIL (jobs=%u, run=%u, failed=%u, skipped=%u, mismatches=%u, lanes=%u)\n",
                   PU(s->jobs_total), PU(s->jobs_run), PU(s->jobs_failed), PU(s->jobs_skipped),
                   PU(s->mism_total), PU(s->lanes));

    if (s->cycles_total != 0u) {
        uint32_t avg = (s->macs_total * s->neural_mhz) / s->cycles_total;         /* MMAC/s */
        uint32_t peak = EITS_N_PE * EITS_VEC_LEN * s->neural_mhz;                 /* MMAC/s */
        con_printf("PERF: total_macs=%u total_cycles=%u clk_neural=%uMHz effective=%uMMAC/s peak=%uMMAC/s (%u MAC/cycle)\n",
                   PU(s->macs_total), PU(s->cycles_total), PU(s->neural_mhz), PU(avg), PU(peak),
                   PU(EITS_N_PE * EITS_VEC_LEN));
    }
}

/* ---------------------------------------------------------- fault test ---- */

static void fault_test(smoke_t *s)
{
    int ok = 1;
    eits_wait_t w;

    /* 1. valid job in the windows, then K_BLOCKS-1 = 5 in ST_CFG (illegal: K is 1..4) */
    eits_job_build(0u, &g_job);
    int rc = eits_load_job(&g_job);
    ok &= chk(rc == EITS_OK, "FAULT", "could not load the job");
    uint32_t bad_cfg = (eits_st_cfg_word(&g_job) & ~EITS_ENG_ST_CFG_KBLK_M1_MASK) |
                       (5u << EITS_ENG_ST_CFG_KBLK_M1_SHIFT);
    eits_wr(EITS_ENG_ST_CFG, bad_cfg);

    uint32_t st_pre = eits_rd(EITS_ENG_STATUS);
    uint32_t irq_pre = eits_rd(EITS_ENG_IRQ_STATUS);
    ok &= chk(!(st_pre & EITS_ENG_STATUS_GUARD_FAILED) && !(irq_pre & EITS_ENG_IRQ_STATUS_FAULT),
              "FAULT", "fault already latched before the injection");
    if (irq_pre & EITS_ENG_IRQ_STATUS_JOB_DONE)
        (void)eits_clear_irq_wait(EITS_ENG_IRQ_STATUS_JOB_DONE, EITS_TIMEOUT_SHORT_CYCLES);

    eits_submit(FAULT_JOB_ID);
    rc = eits_wait_fault(&w, EITS_TIMEOUT_JOB_CYCLES);
    uint32_t fi = eits_rd(EITS_ENG_FAULT_INFO);
    uint32_t st = eits_rd(EITS_ENG_STATUS);
    uint32_t irq = eits_rd(EITS_ENG_IRQ_STATUS);
    con_printf("FAULT: injected ST_CFG=0x%08x (K_BLOCKS-1=5) -> rc=%d FAULT_INFO=0x%08x cause=0x%02x source=%u slot=%u kind=%u"
               " STATUS=0x%08x IRQ_STATUS=0x%08x\n",
               PU(bad_cfg), rc, PU(fi), PU(fi & EITS_ENG_FAULT_INFO_CAUSE_MASK),
               PU((fi & EITS_ENG_FAULT_INFO_SOURCE_MASK) >> EITS_ENG_FAULT_INFO_SOURCE_SHIFT),
               PU((fi & EITS_ENG_FAULT_INFO_SLOT_MASK) >> EITS_ENG_FAULT_INFO_SLOT_SHIFT),
               PU((fi & EITS_ENG_FAULT_INFO_KIND_MASK) >> EITS_ENG_FAULT_INFO_KIND_SHIFT),
               PU(st), PU(irq));
    ok &= chk(rc == EITS_OK, "FAULT", "no fault was raised for K_BLOCKS-1=5");
    ok &= chk((fi & EITS_ENG_FAULT_INFO_CAUSE_MASK) == EITS_FAULT_CFG, "FAULT", "FAULT_INFO[7:0] != 0x03");
    ok &= chk((st & EITS_ENG_STATUS_GUARD_FAILED) != 0u, "FAULT", "STATUS.GUARD_FAILED not set");
    ok &= chk((irq & EITS_ENG_IRQ_STATUS_FAULT) != 0u, "FAULT", "IRQ_STATUS[1] not set");
    ok &= chk(!(irq & EITS_ENG_IRQ_STATUS_JOB_DONE), "FAULT", "IRQ_STATUS.JOB_DONE set although the job must stop");

    /* 2. SOFT_RESET clears the sticky fault */
    uint32_t ctrl_after = 0u;
    rc = eits_soft_reset(&ctrl_after);
    uint32_t fi2 = eits_rd(EITS_ENG_FAULT_INFO);
    uint32_t st2 = eits_rd(EITS_ENG_STATUS);
    uint32_t irq2 = eits_rd(EITS_ENG_IRQ_STATUS);
    ok &= chk(rc == EITS_OK, "FAULT", "SOFT_RESET did not give an idle engine after the fault");
    ok &= chk((fi2 & EITS_ENG_FAULT_INFO_CAUSE_MASK) == EITS_FAULT_NONE, "FAULT", "FAULT_INFO not cleared by SOFT_RESET");
    ok &= chk(!(st2 & EITS_ENG_STATUS_GUARD_FAILED), "FAULT", "STATUS.GUARD_FAILED not cleared by SOFT_RESET");
    if (irq2 != 0u)
        (void)eits_clear_irq_wait(irq2, EITS_TIMEOUT_SHORT_CYCLES); /* IRQ_STATUS is W1C */
    uint32_t irq3 = eits_rd(EITS_ENG_IRQ_STATUS);
    ok &= chk(irq3 == 0u, "FAULT", "IRQ_STATUS not 0 after W1C");
    con_printf("FAULT: after SOFT_RESET rc=%d FAULT_INFO=0x%08x STATUS=0x%08x IRQ_STATUS=0x%08x (before W1C) 0x%08x (after)\n",
               rc, PU(fi2), PU(st2), PU(irq2), PU(irq3));

    /* 3. job (a) again: the engine must have recovered */
    job_out_t o;
    execute_job(s, 0u, RECHECK_JOB_ID, 1u, "-recheck", &o);
    ok &= chk(o.pass, "FAULT", "job (a) failed after the recovery");

    con_printf("FAULT-TEST: %s\n", pf(ok));
    s->fault_ok = ok;
}

/* -------------------------------------------------------- V1 camera test ---- */

#if EITS_WITH_CAMERA

#define CAM_MISMATCH_JOB 1000u              /* "MISMATCH job=1000" = the camera engine job */

static const char *cam_state_name(uint32_t st)
{
    static const char *const n[4] = { "PWDN", "RESET", "SETTLE", "RUN" };

    return n[(st & EITS_CAM_STATUS_POWER_STATE_MASK) >> EITS_CAM_STATUS_POWER_STATE_SHIFT];
}

/* a step that did not run (because an earlier one failed) is reported as SKIP and counts as a failure */
static void cam_result(smoke_t *s, int bring, int cap, int sum, int eng, int ran_cap, int ran_sum, int ran_eng)
{
    s->cam_ok = bring && cap && sum && eng;
    con_printf("CAM-RESULT: %s (bringup=%s capture=%s sum=%s engine=%s)\n", pf(s->cam_ok), pf(bring),
               ran_cap ? pf(cap) : "SKIP", ran_sum ? pf(sum) : "SKIP", ran_eng ? pf(eng) : "SKIP");
}

/*
 * Camera: bring-up (CAM.ID, CFG_DONE without CFG_ERROR, PCLK_ALIVE, bounded), one frame, the
 * 7200-word buffer read-back with the 32-bit sum check, gray statistics, ASCII preview, optional
 * PGM dump, and one engine job that filters 8 adjacent 4x4 windows of the frame with the
 * 12-kernel bank of eits_cam.c, compared lane by lane with the golden model.
 * Never blocks for more than the bounded waits; a missing sensor ends in "CAM: FAIL no-sensor".
 */
static void cam_test(smoke_t *s)
{
    int bring = 0, cap_ok = 0, sum_ok = 0, eng_ok = 0;

    s->cam_ok = 0;

    uint32_t feat = sys_rd(EITS_SYS_FEATURES);
    if (!(feat & EITS_SYS_FEATURES_CAMERA)) {
        con_printf("CAM: FAIL no-camera SYS.FEATURES=0x%08x (this bitstream has no V1 camera front-end; "
                   "the CAM slot is not touched)\n", PU(feat));
        cam_result(s, 0, 0, 0, 0, 0, 0, 0);
        return;
    }

    /* ---- 1. bring-up ---- */
    cam_up_t up;
    int rc = cam_bringup(&up);
    uint32_t sys_alive = (sys_rd(EITS_SYS_STATUS) & EITS_SYS_STATUS_CAMERA_ALIVE) != 0u;

    con_printf("CAM: ID=0x%08x%s\n", PU(up.id), (up.id == EITS_CAM_ID_VALUE) ? " (CAM1)" : " (expected 0x43414d31)");
    if (rc == CAM_E_ID) {
        con_printf("CAM: FAIL bad-id (CAM.ID != 0x43414d31, wrong slot or bitstream)\n");
        cam_result(s, 0, 0, 0, 0, 0, 0, 0);
        return;
    }
    con_printf("CAM: state=%s cfg_done=%u cfg_error=%u pclk_alive=%u vsync_seen=%u pclk_khz=%u frame_cnt=%u"
               " cfg_ms=%u pclk_ms=%u waited_ms=%u sys_cam_alive=%u\n",
               cam_state_name(up.status), PU((up.status & EITS_CAM_STATUS_CFG_DONE) != 0u),
               PU((up.status & EITS_CAM_STATUS_CFG_ERROR) != 0u), PU((up.status & EITS_CAM_STATUS_PCLK_ALIVE) != 0u),
               PU((up.status & EITS_CAM_STATUS_VSYNC_SEEN) != 0u), PU(up.pclk_khz), PU(up.frame_cnt),
               PU(up.cfg_ms), PU(up.pclk_ms), PU(up.waited_ms), PU(sys_alive));
    if (rc != CAM_OK) {
        con_printf("CAM: FAIL no-sensor reason=%s status=0x%08x state=%s cfg_error_seen=%u waited_ms=%u"
                   " (SCCB not ACKed, or no XCLK / PCLK: check the sensor module and the J17/PMOD wiring)\n",
                   cam_err_name(rc), PU(up.status), cam_state_name(up.status), PU(up.cfg_error_seen), PU(up.waited_ms));
        cam_result(s, 0, 0, 0, 0, 0, 0, 0);
        return;
    }
    bring = 1;
    if (!sys_alive) {
        s->notes++;
        con_printf("NOTE: CAM.STATUS.PCLK_ALIVE is set but SYS.STATUS.camera_alive (bit 3) is not\n");
    }

    /* ---- 2. one frame ---- */
    cam_cap_t cap;
    rc = cam_capture(&cap);
    if (rc != CAM_OK) {
        con_printf("CAM: FAIL %s arm_status=0x%08x status=0x%08x frame_cnt=%u cap_ms=%u"
                   " (ARM needs CAM_EN|ARM in one write, RUN state and an idle capture; a frame needs VSYNC)\n",
                   cam_err_name(rc), PU(cap.arm_status), PU(cap.status), PU(cap.frame_cnt), PU(cap.cap_ms));
        cam_result(s, bring, 0, 0, 0, 1, 0, 0);
        return;
    }
    const uint32_t maxpix = cap.meas & EITS_CAM_MEAS_MAXPIX_MASK;
    const uint32_t lines = (cap.meas & EITS_CAM_MEAS_LINES_MASK) >> EITS_CAM_MEAS_LINES_SHIFT;
    const uint32_t dim_w = cap.dim & EITS_CAM_CAP_DIM_W_MASK;
    const uint32_t dim_h = (cap.dim & EITS_CAM_CAP_DIM_H_MASK) >> EITS_CAM_CAP_DIM_H_SHIFT;
    cap_ok = (cap.count == EITS_CAM_PIXELS) && (dim_w == EITS_CAM_W) && (dim_h == EITS_CAM_H) &&
             (maxpix == EITS_CAM_SENSOR_W) && (lines == EITS_CAM_SENSOR_H);
    con_printf("CAM-CAP: %s meas=%ux%u count=%u dim=%ux%u sum=0x%08x cap_ms=%u frame_cnt=%u status=0x%08x\n",
               pf(cap_ok), PU(maxpix), PU(lines), PU(cap.count), PU(dim_w), PU(dim_h), PU(cap.sum_hw),
               PU(cap.cap_ms), PU(cap.frame_cnt), PU(cap.status));
    if (!cap_ok)
        con_printf("CAM-CAP: expected meas=%ux%u (1280x720 sensor mode) count=%u dim=%ux%u\n", PU(EITS_CAM_SENSOR_W),
                   PU(EITS_CAM_SENSOR_H), PU(EITS_CAM_PIXELS), PU(EITS_CAM_W), PU(EITS_CAM_H));

    /* ---- 3. read the buffer, sum check, statistics, preview ---- */
    cam_read_frame(&cap);
    sum_ok = (cap.sum_fw == cap.sum_hw);
    con_printf("CAM-SUM: %s hw=0x%08x fw=0x%08x (%u words of the BUF window)\n", pf(sum_ok), PU(cap.sum_hw),
               PU(cap.sum_fw), PU(EITS_CAM_BUF_WORDS));

    uint32_t gmin, gmax, gmean;
    cam_gray_stats(cam_gray(), &gmin, &gmax, &gmean);
    con_printf("CAM-GRAY: min=%u max=%u mean=%u n=%u\n", PU(gmin), PU(gmax), PU(gmean), PU(EITS_CAM_PIXELS));

    con_printf("CAM-ART: %ux%u preview of the %ux%u gray image, ramp [%s] dark->bright\n", PU(CAM_ART_W), PU(CAM_ART_H),
               PU(EITS_CAM_W), PU(EITS_CAM_H), CAM_ART_RAMP);
    for (unsigned row = 0; row < CAM_ART_H; row++) {
        char line[CAM_ART_W + 1u];
        cam_ascii_row(cam_gray(), row, line);
        con_printf("CAM-ART %02u |%s|\n", PU(row), line);
    }
#if EITS_CAM_DUMP
    con_printf("@@EITS-CAM-PGM-BEGIN@@ w=%u h=%u bytes=%u\n", PU(EITS_CAM_W), PU(EITS_CAM_H), PU(EITS_CAM_PIXELS));
    cam_pgm_dump(cam_gray());
    con_printf("\n@@EITS-CAM-PGM-END@@\n");
#endif

#if EITS_WITH_VID
    if (!s->has_engine) {                       /* V2A: nothing to run the filter bank on */
        con_puts("CAM-ENGINE: SKIP no-engine (V2A bitstream)\n");
        s->cam_ok = bring && cap_ok && sum_ok;
        con_printf("CAM-RESULT: %s (bringup=%s capture=%s sum=%s engine=N/A)\n", pf(s->cam_ok), pf(bring), pf(cap_ok),
                   pf(sum_ok));
        return;
    }
#endif
    /* ---- 4. frame -> engine: 12 filters x 8 adjacent 4x4 windows ---- */
    con_puts("CAM-FILTERS:");
    for (unsigned f = 0; f < CAM_N_FILTERS; f++)
        con_printf(" %s", cam_filter(f)->name);
    con_printf("\nCAM-FILTERS: windows x=%u+4*i (i=0..7) y=%u..%u, input = gray-128, K=1 block, N=8 pixels\n",
               PU(CAM_WIN_X0), PU(CAM_WIN_Y0), PU(CAM_WIN_Y0 + CAM_WIN - 1u));

    cam_build_job(cam_gray(), &g_job);
    eits_golden_run(&g_job, &g_exp);
    s->cur_job = CAM_MISMATCH_JOB;
    s->mism_printed = 0u;                   /* the first 8 mismatches of THIS job are shown */
    const job_label_t lab = { "CAM-ENGINE", 0u, "" };
    run_info_t ri;
    run_prepared(s, &lab, CAM_JOB_CODE, "cam_filters", &ri);
    if (!ri.infra) {
        eng_ok = (ri.mism == 0u) && ri.ctl_ok;
        print_result_line(&lab, &ri, eng_ok, CAM_JOB_CODE, "cam_filters", s->neural_mhz);

        con_puts("CAM-OUT: pix0");
        for (unsigned f = 0; f < CAM_N_FILTERS; f++)
            con_printf(" %s=%d", cam_filter(f)->name, PD(g_hw.pix[0].rq8[f]));
        con_puts("\n");
        int32_t total = 0;
        for (unsigned p = 0; p < g_job.n_pix; p++)
            for (unsigned f = 0; f < EITS_N_PE; f++)
                total += g_hw.pix[p].rq8[f];
        con_printf("CAM-OUT: sum8x12=%d\n", PD(total));
    }
    cam_result(s, bring, cap_ok, sum_ok, eng_ok, 1, 1, 1);
}

#endif /* EITS_WITH_CAMERA */

/* ----------------------------------------------------------- top level ---- */

static int all_ok(const smoke_t *s)
{
    int all = s->sys_ok && s->ident_ok && s->windows_ok && s->jobs_ok && s->fault_ok;
#if EITS_WITH_CAMERA
    all = all && s->cam_ok;
#endif
#if EITS_WITH_VID
    all = all && s->vid_ok;
#endif
    return all;
}

#if EITS_WITH_VID
/* SYS.LED of a V2 image (override on): bit0 firmware heartbeat, 1 DDR3 shell RUN, 2 HDMI up, 3 camera up,
 * 4 error; the same meaning as the hardware diagnostic LEDs, refreshed once per second. A V2 firmware on a
 * bitstream without the VID block keeps the V0 map (1 sys, 2 jobs, 3 fault test pass, 4 any fail). */
static uint32_t v2_leds(const smoke_t *s, unsigned hb)
{
    if (!s->vid_present)
        return EITS_SYS_LED_OVERRIDE | (hb & 1u) | (s->sys_ok ? 2u : 0u) | (s->jobs_ok ? 4u : 0u) |
               (s->fault_ok ? 8u : 0u) | (all_ok(s) ? 0u : 16u);
    return vid_led_word(vid_rd(EITS_VID_STATUS), vid_rd(EITS_VID_STICKY), !all_ok(s), hb);
}
#endif

/* V2A has no engine: its flags print as SKIP */
#if EITS_WITH_VID
#define EPF(ok) (s->has_engine ? pf(ok) : "SKIP")
#else
#define EPF(ok) pf(ok)
#endif

static void print_summary(const char *tag, const smoke_t *s)
{
    con_printf("%s: %s (sys=%s engine=%s windows=%s jobs=%s fault=%s", tag, pf(all_ok(s)), pf(s->sys_ok),
               EPF(s->ident_ok), EPF(s->windows_ok), EPF(s->jobs_ok), EPF(s->fault_ok));
#if EITS_WITH_CAMERA
    con_printf(" cam=%s", pf(s->cam_ok));
#endif
#if EITS_WITH_VID
    con_printf(" vid=%s", pf(s->vid_ok));
#endif
    con_puts(")");
    if (s->notes != 0u)
        con_printf(" notes=%u", PU(s->notes));
    con_puts("\n");
}

static void run_all(smoke_t *s)
{
    s->sys_ok = s->ident_ok = s->windows_ok = s->jobs_ok = s->fault_ok = 0;
#if EITS_WITH_CAMERA
    s->cam_ok = 0;
#endif
#if EITS_WITH_VID
    s->vid_ok = s->vid_present = s->has_engine = 0;
#endif
    s->jobs_total = s->jobs_run = s->jobs_failed = s->jobs_skipped = s->lanes = 0u;
    s->mism_total = s->mism_printed = s->notes = 0u;
    s->macs_total = s->cycles_total = 0u;
    s->cur_job = 0u;
    s->neural_mhz = 0u;

    sys_test(s);
    led_walk(s);
    con_printf("SYS-TEST: %s\n", pf(s->sys_ok));
#if EITS_WITH_VID
    if (!s->has_engine) {
        engine_skip(s);                     /* V2A: stub engine, no engine access at all */
    } else {
        engine_ident(s);
        clock_measure(s);
        window_test(s);
        run_table(s);
        fault_test(s);
    }
#else
    engine_ident(s);
    clock_measure(s);
    window_test(s);
    run_table(s);
    fault_test(s);
#endif
#if EITS_WITH_CAMERA
    cam_test(s);                            /* after the V0 engine tests, which run first and unchanged */
#endif
#if EITS_WITH_VID
    s->vid_ok = vid_section(sys_rd(EITS_SYS_FEATURES), &s->notes);     /* after the V0 / V1 sections */
#endif
    if (s->notes != 0u)
        con_printf("NOTE: %u informational notes above (documented-semantics deviations, not counted as failures)\n",
                   PU(s->notes));
    print_summary("SMOKE", s);

#if EITS_WITH_VID
    sys_wr(EITS_SYS_LED, v2_leds(s, 0u));       /* bit0 heartbeat; 1 shell RUN, 2 HDMI up, 3 camera up, 4 error */
#else
    uint32_t leds = EITS_SYS_LED_OVERRIDE | (s->sys_ok ? 2u : 0u) | (s->jobs_ok ? 4u : 0u) |
                    (s->fault_ok ? 8u : 0u) | (all_ok(s) ? 0u : 16u);
    sys_wr(EITS_SYS_LED, leds);                 /* bit0 is the heartbeat; 1..3 = sys/jobs/fault pass, 4 = any fail */
#endif
}

int SMOKE_MAIN(void)
{
    smoke_t *s = &g_smoke;
    unsigned run_no = 1u;

    uart_init(EITS_UART_UCLK_HZ, EITS_UART_BAUD);
    con_puts("\n");
    con_printf("EITS-SMOKE %s\n", SMOKE_VERSION);
    {
        const uart_cfg_t *u = uart_config();
        con_printf("FW: ae350_smoke %s jobs=%u cpu=%uMHz ahb_apb=%uMHz polling=1 dcache=off", SMOKE_VERSION,
                   PU(eits_jobs_count()), PU(AE350_CPU_CLK_HZ / 1000000u), PU(AE350_AHB_CLK_HZ / 1000000u));
#if EITS_WITH_CAMERA
        con_printf(" camera=v1-lite cam_dump=%u cam_cfg_timeout_ms=%u", PU(EITS_CAM_DUMP), PU(EITS_CAM_CFG_TIMEOUT_MS));
#endif
#if EITS_WITH_VID
        con_printf(" vid=v2 vid_shell_timeout_ms=%u vid_loop_frames=%u", PU(EITS_VID_SHELL_TIMEOUT_MS), PU(EITS_VID_LOOP_FRAMES));
#endif
        con_puts("\n");
        con_printf("UART: uclk=%u baud=%u osc=%u div=%u actual=%u err_ppm=%d\n", PU(u->uclk_hz), PU(u->baud),
                   PU(u->osc), PU(u->div), PU(u->actual_hz), PD(u->err_ppm));
    }

    run_all(s);

    /* heartbeat: "HB n" once per second (mcycle), LED0 toggles; 'r' on the UART re-runs the test
     * (V2: also the "VID: ..." status line every second and the 'v' source demo key) */
    uint32_t next = cpu_cycles();
#if !EITS_WITH_VID
    uint32_t leds = sys_rd(EITS_SYS_LED);
#endif
    for (unsigned n = 1u;; n++) {
        next += AE350_CPU_CLK_HZ;                                   /* 800e6 < 2^31: signed difference is safe */
#if EITS_WITH_VID
        sys_wr(EITS_SYS_LED, v2_leds(s, n));                        /* live LEDs + firmware heartbeat on bit0 */
#else
        leds ^= 1u;
        sys_wr(EITS_SYS_LED, leds);
#endif
        con_printf("HB %u\n", PU(n));
#if EITS_WITH_VID
        if (s->vid_present)
            vid_print_status();
#endif
        if (n % SUMMARY_EVERY_HB == 0u)
            print_summary("SMOKE-AGAIN", s);
#if EITS_WITH_VID
        if (n % SUMMARY_EVERY_HB == 0u && s->vid_present)
            vid_print_perf("live");
#endif
        if (HB_STOP(n))
            return 0;

        int rerun = 0;
        uint8_t ch;
#if EITS_WITH_VID
        unsigned vkeys = 0u;
#endif
#ifdef HOST_TEST
#if EITS_WITH_VID
        if (uart_getc_nb(&ch)) {
            if (ch == 'r' || ch == 'R')
                rerun = 1;
            else if (ch == 'v' || ch == 'V')
                vkeys++;
        }
#else
        if (uart_getc_nb(&ch) && (ch == 'r' || ch == 'R'))
            rerun = 1;
#endif
        cpu_wait_until(next);                                       /* the mock jumps its clock */
#else
        /* wait for the next second, polling the UART; the pass cap (a pass costs >= 16 cycles) keeps the
         * heartbeat alive at a slower pace even if mcycle were frozen */
        for (uint32_t pass = AE350_CPU_CLK_HZ / 16u; pass != 0u && (int32_t)(cpu_cycles() - next) < 0; pass--) {
#if EITS_WITH_VID
            if (uart_getc_nb(&ch)) {
                if (ch == 'r' || ch == 'R')
                    rerun = 1;
                else if (ch == 'v' || ch == 'V')
                    vkeys++;
            }
#else
            if (uart_getc_nb(&ch) && (ch == 'r' || ch == 'R'))
                rerun = 1;
#endif
        }
#endif
        if (rerun) {
            run_no++;
            con_printf("SMOKE-RERUN: run=%u\n", PU(run_no));
            run_all(s);
#if !EITS_WITH_VID
            leds = sys_rd(EITS_SYS_LED);
#endif
            next = cpu_cycles();                                    /* re-anchor the 1 s grid after the long run */
        }
#if EITS_WITH_VID
        if (vkeys != 0u) {                                          /* one demo step per 'v' (at most one full cycle) */
            if (!s->vid_present)
                con_puts("VID-SRC: FAIL reason=no-vid (this bitstream has no V2 video block)\n");
            else
                for (unsigned k = (vkeys > 4u) ? 4u : vkeys; k != 0u; k--)
                    (void)vid_demo_step();
            next = cpu_cycles();                                    /* a step takes a fraction of a second: re-anchor */
        }
#endif
    }
}
