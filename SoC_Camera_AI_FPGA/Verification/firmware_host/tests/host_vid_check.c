/*
 * host_vid_check.c - tests of the V2 firmware (src/vid.c and the V2 parts of src/main.c). Built with
 * -DEITS_V2_VID=1 -DEITS_V1_CAMERA=1, linked with src/vid.c only (the bus and the console are stubbed here):
 *
 *   A. pure helpers of vid.c (names, decode, AUTO rule, LED map, the two verdict judges) against expressions
 *      written again from the specification, exhaustively where the input space is small;
 *   B. driver functions against a SCRIPTED register file with a FROZEN mcycle: every wait must end by its
 *      iteration bound, the exact text of the status line, bus hygiene (what is read / written);
 *   C. the register map of src/eits_regs.h against independent literals (BRIEF section 4, a design draft that is not in
 *      the repository: VID_CSR_V2.md section 1 is its copy) and against the markdown contract
 *      hardware/fpga/soc/VID_CSR_V2.md (offsets, every bit field, ID, reset value, the shell_state and cause tables);
 *   D. the whole firmware (tests/mock_hw.c built with the same flags) in many scenarios: the process is run, its
 *      UART log is matched line by line, the MOCK / MOCK-VID hygiene counters are checked.
 *
 * usage: host_vid_check --exe <mock_run_v2> --md <VID_CSR_V2.md>      exit 0 = all checks passed
 */
#include <regex.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#include "vid.h"

#if !EITS_WITH_VID
#error "host_vid_check.c needs -DEITS_V2_VID=1 -DEITS_V1_CAMERA=1"
#endif

/* the scenario table leaves the lists it does not need out */
#pragma GCC diagnostic ignored "-Wmissing-field-initializers"

static unsigned g_checks, g_fail;
static unsigned n_a, n_b, n_c, n_d, n_scn;

#define CHECK(group, cond, ...)                                                      \
    do {                                                                             \
        g_checks++;                                                                  \
        (group)++;                                                                   \
        if (!(cond)) {                                                               \
            g_fail++;                                                                \
            printf("VID-TESTS: FAIL ");                                              \
            printf(__VA_ARGS__);                                                     \
            printf("\n");                                                            \
        }                                                                            \
    } while (0)

/* ------------------------------------------------------------------ stubs ---- */

/* console: the text is captured so the exact output of the print functions can be compared */
static char g_con[32768];
static size_t g_con_n;

static void con_reset(void)
{
    g_con_n = 0u;
    g_con[0] = '\0';
}

void con_putc(char c)
{
    if (g_con_n + 1u < sizeof g_con) {
        g_con[g_con_n++] = c;
        g_con[g_con_n] = '\0';
    }
}

void con_puts(const char *s)
{
    while (*s)
        con_putc(*s++);
}

void con_printf(const char *fmt, ...)
{
    char tmp[2048];
    va_list ap;

    va_start(ap, fmt);
    vsnprintf(tmp, sizeof tmp, fmt, ap);
    va_end(ap);
    con_puts(tmp);
}

/* bus: a scripted VID register file; mcycle is FROZEN, so a wait can only end by its iteration bound */
static uint32_t g_vr[0x80 / 4];
static uint32_t g_sys_status;                   /* SYS.STATUS as the section reads it for the DDR_CALIB cross-check */
static unsigned g_vid_reads, g_vid_writes, g_other_access, g_sys_status_reads;
static uint32_t g_last_wr_val;

uint32_t eits_mock_rd32(uint32_t a)
{
    if (a >= EITS_VID_BASE && a < EITS_VID_BASE + 0x80u) {
        g_vid_reads++;
        return g_vr[(a - EITS_VID_BASE) / 4u];
    }
    if (a == EITS_SYS_BASE + EITS_SYS_STATUS) {
        g_sys_status_reads++;
        return g_sys_status;
    }
    g_other_access++;
    return 0u;
}

void eits_mock_wr32(uint32_t a, uint32_t v)
{
    if (a == EITS_VID_BASE + EITS_VID_CTRL) {
        g_vid_writes++;
        g_last_wr_val = v;
        g_vr[EITS_VID_CTRL / 4u] = v & 0x17u;       /* CLR reads 0 */
        return;
    }
    g_other_access++;
}

uint32_t eits_mock_cycles(void) { return 0u; }
void eits_mock_wait_until(uint32_t deadline) { (void)deadline; }

static void regs_reset(void)
{
    memset(g_vr, 0, sizeof g_vr);
    g_sys_status = 0x0Fu;                       /* both PLLs locked, DDR calibrated (shell RUN), camera alive */
    g_vid_reads = g_vid_writes = g_other_access = g_sys_status_reads = 0u;
    con_reset();
}

/* ------------------------------------------------------- A. pure helpers ---- */

static const char *ref_state[10] = { "SYSTEM_HOLD", "PLL_RESET_HOLD", "PLL_LOCK_WAIT", "CORE_RESET_HOLD", "CORE_RELEASE_WAIT",
                                     "CALIB_WAIT", "COMMON_RELEASE", "RUN", "CORE_RESTART_HOLD", "PLL_RESTART_HOLD" };
static const char *ref_cause[13] = { "NONE", "MANUAL_RESTART", "PLL_LOCK_TIMEOUT", "PLL_LOSS", "DDR_START_TIMEOUT",
                                     "CALIB_TIMEOUT", "GENERATED_DDR_RST", "CALIB_LOSS", "ADAPTER_FAULT", "FABRIC_WATCHDOG",
                                     "ILLEGAL_STATE", "MEMORY_CLOCK_STOP", "DDR_HEARTBEAT_TIMEOUT" };

static void test_helpers(void)
{
    /* the VID slot exists iff FEATURES[1] (DDR3) and [3] (HDMI) are both set: V0 0001, V1 0101, V2A 1110, V2B 1111 */
    for (uint32_t f = 0; f < 16u; f++)
        CHECK(n_a, vid_slot_present(f) == (((f >> 1) & 1u) && ((f >> 3) & 1u)), "vid_slot_present(0x%x)", (unsigned)f);
    CHECK(n_a, !vid_slot_present(0x1u) && !vid_slot_present(0x5u) && vid_slot_present(0xEu) && vid_slot_present(0xFu),
          "slot presence of the four known bitstreams");
    CHECK(n_a, vid_slot_present(0xFFFFFFF0u | 0xAu), "upper FEATURES bits do not matter");

    for (uint32_t i = 0; i < 10u; i++)
        CHECK(n_a, !strcmp(vid_state_name(i), ref_state[i]), "state name %u", (unsigned)i);
    for (uint32_t i = 10u; i < 16u; i++)
        CHECK(n_a, !strcmp(vid_state_name(i), "?"), "state %u is unknown", (unsigned)i);
    for (uint32_t i = 0; i < 13u; i++)
        CHECK(n_a, !strcmp(vid_cause_name(i), ref_cause[i]), "cause name %u", (unsigned)i);
    for (uint32_t i = 13u; i < 16u; i++)
        CHECK(n_a, !strcmp(vid_cause_name(i), "?"), "cause %u is unknown", (unsigned)i);
    CHECK(n_a, !strcmp(vid_active_name(0), "BARS") && !strcmp(vid_active_name(1), "PRBS") &&
               !strcmp(vid_active_name(2), "CAMERA") && !strcmp(vid_active_name(3), "?"), "active source names");
    CHECK(n_a, !strcmp(vid_mode_name(0), "AUTO") && !strcmp(vid_mode_name(1), "BARS") && !strcmp(vid_mode_name(2), "PRBS") &&
               !strcmp(vid_mode_name(3), "CAMERA") && !strcmp(vid_mode_name(4), "AUTO"), "mode names (only [1:0] count)");

    /* every reason has its own word, 0 is "ok", unknown is "?" */
    for (int a = 0; a <= 15; a++) {
        const char *na = vid_why_name(a);
        CHECK(n_a, strcmp(na, "?") != 0 && strlen(na) > 1u, "reason %d has a name", a);
        for (int b = a + 1; b <= 15; b++)
            CHECK(n_a, strcmp(na, vid_why_name(b)) != 0, "reasons %d and %d have different names", a, b);
    }
    CHECK(n_a, !strcmp(vid_why_name(VID_OK), "ok") && !strcmp(vid_why_name(16), "?") && !strcmp(vid_why_name(-1), "?"),
          "reason 0 is ok, unknown is ?");

    /* AUTO rule, all eight combinations: !run -> BARS; run & cam_cfg & pclk -> CAMERA; else PRBS */
    for (unsigned m = 0; m < 8u; m++) {
        int run = (int)(m & 1u), cfg = (int)((m >> 1) & 1u), alive = (int)((m >> 2) & 1u);
        uint32_t st = (run ? 8u : 0u) | (cfg ? (1u << 10) : 0u) | (alive ? (1u << 11) : 0u);
        uint32_t want = !run ? 0u : (cfg && alive) ? 2u : 1u;

        CHECK(n_a, vid_auto_active(st) == want, "AUTO rule run=%d cfg=%d alive=%d", run, cfg, alive);
        CHECK(n_a, vid_active_for_mode(0u, st) == want, "mode AUTO follows the rule (%u)", m);
        CHECK(n_a, vid_active_for_mode(1u, st) == 0u && vid_active_for_mode(2u, st) == 1u && vid_active_for_mode(3u, st) == 2u,
              "explicit modes ignore the status (%u)", m);
    }

    CHECK(n_a, vid_ms_x100(0u) == 0u && vid_ms_x100(499u) == 0u && vid_ms_x100(500u) == 1u && vid_ms_x100(50000u) == 100u &&
               vid_ms_x100(250000u) == 500u && vid_ms_x100(9950000u) == 19900u && vid_ms_x100(0xFFFFFFFFu) == 8589934u,
          "50 MHz ticks to hundredths of a millisecond");

    /* LED map over every combination of its inputs (independent recomputation) */
    for (unsigned m = 0; m < 256u; m++) {
        int run = (int)(m & 1u), tm = (int)((m >> 1) & 1u), dvi = (int)((m >> 2) & 1u), cfg = (int)((m >> 3) & 1u);
        int alive = (int)((m >> 4) & 1u), serr = (int)((m >> 5) & 1u), fail = (int)((m >> 6) & 1u), hb = (int)((m >> 7) & 1u);
        uint32_t st = (run ? (1u << 3) : 0u) | (tm ? (1u << 8) : 0u) | (dvi ? (1u << 9) : 0u) | (cfg ? (1u << 10) : 0u) |
                      (alive ? (1u << 11) : 0u);
        uint32_t want = 0x100u + (uint32_t)hb + (run ? 2u : 0u) + ((tm && dvi) ? 4u : 0u) + ((cfg && alive) ? 8u : 0u) +
                        ((serr || fail) ? 16u : 0u);

        CHECK(n_a, vid_led_word(st, serr ? 0x40u : 0u, fail, (unsigned)hb) == want, "LED word run=%d tmds=%d dvi=%d cfg=%d alive=%d err=%d fail=%d hb=%d",
              run, tm, dvi, cfg, alive, serr, fail, hb);
    }
    CHECK(n_a, vid_led_word(0u, 0x300u, 0, 0u) == 0x100u, "observation bits [9:8] do not light the error LED");
    CHECK(n_a, vid_led_word(0u, 0x080u, 0, 0u) == 0x110u && vid_led_word(0u, 0x001u, 0, 0u) == 0x110u, "error bits [7:0] light it");
    CHECK(n_a, vid_led_word(0u, 0u, 0, 2u) == 0x100u && vid_led_word(0u, 0u, 0, 3u) == 0x101u, "only bit 0 of the heartbeat counts");
}

static vid_win_t good_win(void)
{
    vid_win_t w = { 0 };

    w.vin_d = 8u;
    w.vout_d = 8u;
    w.matches = 7u;
    w.crc_in = w.crc_out = 0x5eed1234u;
    w.status = (1u << 3) | (1u << 8) | (1u << 9) | (1u << 10) | (1u << 11) | (2u << 12);
    return w;
}

static void test_judges(void)
{
    vid_win_t w = good_win();

    CHECK(n_a, vid_loop_judge(&w, 8u) == VID_OK, "a clean window passes");
    w.vout_d = 7u;
    CHECK(n_a, vid_loop_judge(&w, 8u) == VID_E_NO_FRAMES, "7 of 8 frames");
    w = good_win(); w.vout_d = 0u;
    CHECK(n_a, vid_loop_judge(&w, 8u) == VID_E_NO_FRAMES, "no frames");
    w = good_win(); w.vout_d = 9u;
    CHECK(n_a, vid_loop_judge(&w, 8u) == VID_OK, "more frames than asked is fine");
    w = good_win(); w.mismatches = 1u;
    CHECK(n_a, vid_loop_judge(&w, 8u) == VID_E_MISMATCH, "ONE mismatch fails");
    w = good_win(); w.mismatches = 0x8000u;
    CHECK(n_a, vid_loop_judge(&w, 8u) == VID_E_MISMATCH, "a big mismatch count fails");
    w = good_win(); w.matches = 0u;
    CHECK(n_a, vid_loop_judge(&w, 8u) == VID_E_NO_MATCH, "no match fails");
    w = good_win(); w.matches = 1u;
    CHECK(n_a, vid_loop_judge(&w, 8u) == VID_OK, "one match is enough (matches > 0)");
    w = good_win(); w.vin_d = 0u;
    CHECK(n_a, vid_loop_judge(&w, 8u) == VID_E_NO_INPUT, "no input frames fails");
    w = good_win(); w.crc_out ^= 0x80000000u;
    CHECK(n_a, vid_loop_judge(&w, 8u) == VID_E_CRC, "CRC_IN != CRC_OUT fails");
    for (unsigned b = 0; b < 8u; b++) {
        w = good_win(); w.sticky = 1u << b;
        CHECK(n_a, vid_loop_judge(&w, 8u) == VID_E_STICKY, "sticky error bit %u fails", b);
    }
    for (unsigned b = 8u; b < 10u; b++) {
        w = good_win(); w.sticky = 1u << b;
        CHECK(n_a, vid_loop_judge(&w, 8u) == VID_OK, "sticky observation bit %u does not fail", b);
    }
    w = good_win(); w.sticky_before = 0x3FFu;
    CHECK(n_a, vid_loop_judge(&w, 8u) == VID_OK, "what happened BEFORE the window (sticky_before) is not judged");
    /* priority: nothing else matters without frames; a mismatch outranks a sticky bit */
    w = good_win(); w.vout_d = 0u; w.mismatches = 3u; w.sticky = 0x4u;
    CHECK(n_a, vid_loop_judge(&w, 8u) == VID_E_NO_FRAMES, "no-frames outranks the rest");
    w = good_win(); w.mismatches = 3u; w.sticky = 0x4u;
    CHECK(n_a, vid_loop_judge(&w, 8u) == VID_E_MISMATCH, "mismatches outrank sticky");
    w = good_win(); w.mismatches = 3u; w.matches = 0u;
    CHECK(n_a, vid_loop_judge(&w, 8u) == VID_E_MISMATCH, "mismatches outrank no-matches");
    w = good_win(); w.sticky = 0x4u; w.crc_out = 0u;
    CHECK(n_a, vid_loop_judge(&w, 8u) == VID_E_STICKY, "sticky outranks crc");

    /* CAMERA window */
    w = good_win();
    CHECK(n_a, vid_cam_judge(&w, 8u) == VID_OK, "a clean camera window passes");
    w = good_win(); w.status &= ~(1u << 10);
    CHECK(n_a, vid_cam_judge(&w, 8u) == VID_E_CAM_DOWN, "camera not configured");
    w = good_win(); w.status &= ~(1u << 11);
    CHECK(n_a, vid_cam_judge(&w, 8u) == VID_E_CAM_DOWN, "camera without PCLK");
    w = good_win(); w.status = (w.status & ~(3u << 12)) | (1u << 12);
    CHECK(n_a, vid_cam_judge(&w, 8u) == VID_E_WRONG_SRC, "camera selected but PRBS active");
    w = good_win(); w.vout_d = 3u;
    CHECK(n_a, vid_cam_judge(&w, 8u) == VID_E_NO_FRAMES, "camera window without frames");
    w = good_win(); w.vin_d = 0u;
    CHECK(n_a, vid_cam_judge(&w, 8u) == VID_E_NO_INPUT, "camera frames never arrived");
    w = good_win(); w.sticky = 0x4u;
    CHECK(n_a, vid_cam_judge(&w, 8u) == VID_E_STICKY, "bridge line_bad in the camera window");
    w = good_win(); w.mismatches = 99u; w.matches = 0u; w.crc_out = 0u;
    CHECK(n_a, vid_cam_judge(&w, 8u) == VID_OK, "the loop comparator is not part of the camera verdict");
    w = good_win(); w.sticky = 0x300u;
    CHECK(n_a, vid_cam_judge(&w, 8u) == VID_OK, "observation bits do not fail the camera window either");
}

/* ------------------------------------- B. drivers against a scripted bus ---- */

static void script_healthy(void)
{
    regs_reset();
    g_vr[EITS_VID_ID / 4u] = 0x56494431u;
    g_vr[EITS_VID_CAPS / 4u] = 0x5u;
    g_vr[EITS_VID_CTRL / 4u] = 0x10u;
    g_vr[EITS_VID_STATUS / 4u] = 0x2f7fu;                       /* RUN, tmds, dvi, camera up, active CAMERA */
    g_vr[EITS_VID_T_LOCK / 4u] = 250000u;
    g_vr[EITS_VID_T_CALIB / 4u] = 9950000u;
}

static void test_scripted(void)
{
    vid_regs_t r;
    char want[1024];

    /* vid_read masks the 16-bit counters and returns each register */
    script_healthy();
    g_vr[EITS_VID_STICKY / 4u] = 0x300u;
    g_vr[EITS_VID_SHELL_DIAG / 4u] = 0x52au;
    g_vr[EITS_VID_VIN_FRAMES / 4u] = 0xABCD0003u;
    g_vr[EITS_VID_VOUT_FRAMES / 4u] = 0xFFFF7FFFu;
    g_vr[EITS_VID_CRC_IN / 4u] = 0x11223344u;
    g_vr[EITS_VID_CRC_OUT / 4u] = 0x55667788u;
    g_vr[EITS_VID_LOOP_CNT / 4u] = (2u << 16) | 7u;
    vid_read(&r);
    CHECK(n_b, r.id == 0x56494431u && r.caps == 5u && r.ctrl == 0x10u && r.status == 0x2f7fu && r.sticky == 0x300u &&
               r.diag == 0x52au && r.t_lock == 250000u && r.t_calib == 9950000u, "vid_read plain registers");
    CHECK(n_b, r.vin == 3u && r.vout == 0x7FFFu, "vid_read masks the frame counters to 16 bits");
    CHECK(n_b, r.crc_in == 0x11223344u && r.crc_out == 0x55667788u && r.loop == ((2u << 16) | 7u), "vid_read crc and loop");
    CHECK(n_b, g_vid_reads == 13u && g_vid_writes == 0u && g_other_access == 0u, "vid_read reads exactly the 13 registers, writes nothing");

    /* the per-second status line, exact text */
    con_reset();
    vid_print_status();
    snprintf(want, sizeof want,
             "VID: id=0x56494431 caps=0x00000005 status=0x00002f7f sticky=0x00000300 vin=3 vout=32767 crcin=0x11223344 "
             "crcout=0x55667788 loop=7/2 tlock=250000 tcalib=9950000 shell=RUN src=CAMERA mode=AUTO\n");
    CHECK(n_b, !strcmp(g_con, want), "status line text:\n  got  %s  want %s", g_con, want);
    g_vr[EITS_VID_CTRL / 4u] = 0x16u;
    g_vr[EITS_VID_STATUS / 4u] = 0x1055u;                       /* state 5, no RUN, PRBS active */
    con_reset();
    vid_print_status();
    CHECK(n_b, strstr(g_con, " shell=CALIB_WAIT src=PRBS mode=PRBS\n") != NULL, "status line shell / src / mode names: %s", g_con);
    CHECK(n_b, strstr(g_con, "status=0x00001055 ") != NULL, "status line carries the raw status");

    /* PERF line: 16 raw words, only when CAPS.perf */
    script_healthy();
    for (unsigned i = 0; i < 16u; i++)
        g_vr[(EITS_VID_PERF_BASE / 4u) + i] = 0xA0u + i;
    con_reset();
    vid_print_perf("live");
    snprintf(want, sizeof want,
             "VID-PERF: when=live 040=0x000000a0 044=0x000000a1 048=0x000000a2 04c=0x000000a3 050=0x000000a4 054=0x000000a5 "
             "058=0x000000a6 05c=0x000000a7 060=0x000000a8 064=0x000000a9 068=0x000000aa 06c=0x000000ab "
             "070=0x000000ac 074=0x000000ad 078=0x000000ae 07c=0x000000af\n");
    CHECK(n_b, !strcmp(g_con, want), "perf line text:\n  got  %s  want %s", g_con, want);
    g_vr[EITS_VID_CAPS / 4u] = 0x1u;
    con_reset();
    vid_print_perf("live");
    CHECK(n_b, g_con_n == 0u, "no perf monitor: nothing is printed");

    /* the engine slot may be touched only when FEATURES and CAPS agree */
    script_healthy();
    CHECK(n_b, vid_has_engine(0xFu) == 1 && g_vid_reads == 1u, "V2B: FEATURES[0] and CAPS.engine -> engine usable (CAPS read once)");
    g_vr[EITS_VID_CAPS / 4u] = 0x4u;
    CHECK(n_b, vid_has_engine(0xFu) == 0, "FEATURES says engine, CAPS says stub: do not touch it");
    g_vr[EITS_VID_CAPS / 4u] = 0x5u;
    CHECK(n_b, vid_has_engine(0xEu) == 0, "FEATURES says no engine, CAPS says engine: do not touch it");
    g_vid_reads = 0u;
    CHECK(n_b, vid_has_engine(0x1u) == 1 && vid_has_engine(0x5u) == 1 && g_vid_reads == 0u,
          "V0 / V1 bitstream: engine usable, the VID slot is NOT read");
    CHECK(n_b, vid_has_engine(0x0u) == 0 && vid_has_engine(0x4u) == 0 && g_vid_reads == 0u, "no engine bit: not usable, VID not read");

    /* bounded waits with a frozen mcycle: they must return by their iteration bound */
    script_healthy();
    g_vr[EITS_VID_STATUS / 4u] = 0x1055u;                       /* never RUN */
    vid_shell_t sh;
    CHECK(n_b, vid_wait_shell(&sh) == 0 && sh.ok == 0 && sh.r.status == 0x1055u, "wait_shell gives up (frozen clock) and reports the last status");
    CHECK(n_b, g_vid_reads >= EITS_VID_SHELL_TIMEOUT_MS && g_vid_reads <= EITS_VID_SHELL_TIMEOUT_MS + 20u, "wait_shell polled once per millisecond step: %u reads", g_vid_reads);
    g_vr[EITS_VID_STATUS / 4u] = 0x1f7fu;
    CHECK(n_b, vid_wait_shell(&sh) == 1 && sh.ok == 1, "wait_shell sees RUN at once");

    /* vid_section: no VID block -> the slot is never touched */
    regs_reset();
    CHECK(n_b, vid_section(0x1u, &(unsigned){ 0 }) == 0 && g_vid_reads == 0u && g_vid_writes == 0u && g_other_access == 0u,
          "section on a V0 bitstream touches nothing");
    CHECK(n_b, strstr(g_con, "VID-ID: FAIL reason=no-vid SYS.FEATURES=0x00000001 ") == g_con &&
               strstr(g_con, "VID-RESULT: FAIL (id=FAIL shell=SKIP loop=SKIP)\n") != NULL, "no-vid text: %s", g_con);
    /* bad id: nothing but the register snapshot is read, nothing is written */
    script_healthy();
    g_vr[EITS_VID_ID / 4u] = 0x12345678u;
    CHECK(n_b, vid_section(0xFu, &(unsigned){ 0 }) == 0 && g_vid_writes == 0u && g_vid_reads == 13u, "bad id: snapshot only, no CTRL write");
    CHECK(n_b, strstr(g_con, "VID-ID: FAIL reason=bad-id id=0x12345678 (expected 0x56494431) ") != NULL &&
               strstr(g_con, "VID-RESULT: FAIL (id=FAIL shell=SKIP loop=SKIP)") != NULL && !strstr(g_con, "VID-SHELL"), "bad-id text: %s", g_con);
    /* CAPS / FEATURES disagree */
    script_healthy();
    g_vr[EITS_VID_CAPS / 4u] = 0x4u;
    CHECK(n_b, vid_section(0xFu, &(unsigned){ 0 }) == 0 && g_vid_writes == 0u, "caps mismatch: no CTRL write");
    CHECK(n_b, strstr(g_con, "VID-ID: FAIL reason=caps-mismatch ") != NULL &&
               strstr(g_con, "VID.CAPS.engine=0 but SYS.FEATURES.engine_slice=1") != NULL, "caps-mismatch text: %s", g_con);
    /* shell never RUN with a frozen clock: bounded, FAIL, loop SKIP, CTRL untouched */
    script_healthy();
    g_vr[EITS_VID_STATUS / 4u] = 0x3155u;                       /* state 5, calibrating, no RUN */
    g_vr[EITS_VID_SHELL_DIAG / 4u] = 0x52au;                    /* cause 5 CALIB_TIMEOUT, detail 0x2a */
    CHECK(n_b, vid_section(0xFu, &(unsigned){ 0 }) == 0 && g_vid_writes == 0u, "shell timeout: no CTRL write (nothing changed)");
    CHECK(n_b, strstr(g_con, "VID-SHELL: FAIL reason=shell-timeout state=CALIB_WAIT(5) cause=CALIB_TIMEOUT(5) detail=0x2a ") != NULL &&
               strstr(g_con, "VID-LOOP: SKIP") != NULL && strstr(g_con, "VID-RESULT: FAIL (id=PASS shell=FAIL loop=SKIP)") != NULL,
          "shell timeout text: %s", g_con);
    /* RUN but the active source never follows (frozen register file): no-switch, then AUTO is restored */
    script_healthy();
    g_vr[EITS_VID_STATUS / 4u] = 0x0f7fu;                       /* RUN, tmds, dvi, active BARS and it never changes */
    unsigned notes = 0u;
    CHECK(n_b, vid_section(0xFu, &notes) == 0, "stuck source: the section fails");
    CHECK(n_b, strstr(g_con, "VID-LOOP: FAIL reason=no-switch ") != NULL && strstr(g_con, "(src restored to AUTO, loop_en off)") != NULL,
          "no-switch text: %s", g_con);
    CHECK(n_b, g_vid_writes == 2u && g_vr[EITS_VID_CTRL / 4u] == 0x10u, "CTRL: PRBS selected, then restored to the reset value (%u writes, ctrl=0x%x)",
          g_vid_writes, (unsigned)g_vr[EITS_VID_CTRL / 4u]);
    /* RUN, PRBS active, frames frozen: no-frames after the settle wait; AUTO restored; never a CLR */
    script_healthy();
    g_vr[EITS_VID_STATUS / 4u] = 0x1f7fu;                       /* RUN, PRBS active */
    CHECK(n_b, vid_section(0xFu, &notes) == 0, "frozen frames: the section fails");
    CHECK(n_b, strstr(g_con, "VID-LOOP: FAIL reason=no-frames ") != NULL, "no-frames text: %s", g_con);
    CHECK(n_b, g_vid_writes == 2u && g_last_wr_val == 0x10u, "settle never ended: no CLR written, AUTO restored (last write 0x%x)", (unsigned)g_last_wr_val);
    CHECK(n_b, g_other_access == 0u && g_sys_status_reads == 1u, "the section touched only the VID slot and read SYS.STATUS once (%u other, %u SYS.STATUS)",
          g_other_access, g_sys_status_reads);
    /* a SYS.STATUS that disagrees with VID.STATUS.shell_run is reported as a NOTE, not as a failure */
    script_healthy();
    g_vr[EITS_VID_STATUS / 4u] = 0x0f7fu;
    g_sys_status = 0x0Bu;                       /* DDR_CALIB clear while the VID block says RUN */
    notes = 0u;
    (void)vid_section(0xFu, &notes);
    CHECK(n_b, notes >= 1u && strstr(g_con, "NOTE: SYS.STATUS.ddr_calib (bit 2) = 0 but VID.STATUS.shell_run = 1\n") != NULL,
          "SYS / VID shell_run disagreement is a NOTE: %s", g_con);
}

/* --------------------------------------- C. register map vs literals vs md ---- */

typedef struct { unsigned hi, lo; char name[32]; } md_field_t;
typedef struct {
    char name[40];
    unsigned long lo, hi;
    int range;
    int nf;
    md_field_t f[16];
    char cell3[1024];
} md_reg_t;

static md_reg_t g_md[40];
static int g_md_n;

static char *slurp(const char *path)
{
    FILE *f = fopen(path, "rb");
    long n;
    char *b;
    size_t got;

    if (!f)
        return NULL;
    fseek(f, 0, SEEK_END);
    n = ftell(f);
    fseek(f, 0, SEEK_SET);
    b = malloc((size_t)n + 1u);
    if (!b) {
        fclose(f);
        return NULL;
    }
    got = fread(b, 1u, (size_t)n, f);
    fclose(f);
    b[got] = '\0';
    return b;
}

static int split_cells(char *line, char **cells, int max)
{
    int n = 0;
    char *p = line;

    if (*p == '|')
        p++;
    while (n < max && *p) {
        char *q = strchr(p, '|');

        cells[n++] = p;
        if (!q)
            break;
        *q = '\0';
        p = q + 1;
    }
    return n;
}

static void md_fields(md_reg_t *r, const char *s)
{
    for (; *s; s++) {
        if (*s == '[' && s[1] >= '0' && s[1] <= '9') {
            char *e;
            unsigned hi = (unsigned)strtoul(s + 1, &e, 10), lo = hi;
            size_t k = 0u;

            if (*e == ':')
                lo = (unsigned)strtoul(e + 1, &e, 10);
            if (*e != ']')
                continue;
            e++;
            while (*e == ' ')
                e++;
            if (r->nf < 16) {
                md_field_t *f = &r->f[r->nf];

                while (((*e >= 'A' && *e <= 'Z') || (*e >= '0' && *e <= '9') || *e == '_') && k + 1u < sizeof f->name)
                    f->name[k++] = *e++;
                f->name[k] = '\0';
                f->hi = hi;
                f->lo = lo;
                r->nf++;
            }
            s = e - 1;
        }
    }
}

/* every table row that starts with "| 0x": offset, name, access, fields */
static void md_parse_regs(char *text)
{
    char *line = text;

    while (line && *line) {
        char *nl = strchr(line, '\n');
        char *cells[8];

        if (nl)
            *nl = '\0';
        if (!strncmp(line, "| 0x", 4) && g_md_n < 40 && split_cells(line, cells, 8) >= 4) {
            md_reg_t *r = &g_md[g_md_n];
            char *e;
            const char *c = cells[0];
            const char *hex = strstr(c, "0x");
            const char *nm = cells[1];
            size_t k = 0u;

            memset(r, 0, sizeof *r);
            r->lo = strtoul(hex + 2, &e, 16);
            r->hi = r->lo;
            if ((hex = strstr(e, "0x")) != NULL) {              /* a range written with the ellipsis character or three dots */
                r->hi = strtoul(hex + 2, &e, 16);
                r->range = 1;
            }
            while (*nm && !(*nm >= 'A' && *nm <= 'Z'))
                nm++;
            while (((*nm >= 'A' && *nm <= 'Z') || (*nm >= '0' && *nm <= '9') || *nm == '_') && k + 1u < sizeof r->name)
                r->name[k++] = *nm++;
            snprintf(r->cell3, sizeof r->cell3, "%s", cells[3]);
            md_fields(r, cells[3]);
            g_md_n++;
        }
        line = nl ? nl + 1 : NULL;
    }
}

static const md_reg_t *md_find(const char *name)
{
    for (int i = 0; i < g_md_n; i++)
        if (!strcmp(g_md[i].name, name))
            return &g_md[i];
    return NULL;
}

/* the rows "| <number> | <NAME> | ..." that follow <!-- table:<marker> --> */
static int md_table(const char *text, const char *marker, char names[][40], int max)
{
    char key[64];
    const char *p;
    int n = 0;

    snprintf(key, sizeof key, "<!-- table:%s -->", marker);
    p = strstr(text, key);
    if (!p)
        return -1;
    p = strchr(p, '\n');
    while (p && *p) {
        p++;
        if (*p != '|')
            break;
        if (p[1] == ' ' && p[2] >= '0' && p[2] <= '9') {
            char *e;
            unsigned long code = strtoul(p + 2, &e, 10);
            size_t k = 0u;

            while (*e == ' ' || *e == '|')
                e++;
            if (code < (unsigned long)max) {
                while (((*e >= 'A' && *e <= 'Z') || (*e >= '0' && *e <= '9') || *e == '_') && k + 1u < 40u)
                    names[code][k++] = *e++;
                names[code][k] = '\0';
                if ((int)code + 1 > n)
                    n = (int)code + 1;
            }
        }
        p = strchr(p, '\n');
    }
    return n;
}

static const struct { const char *name; uint32_t lit; uint32_t macro; } REGS[] = {
    { "ID",          0x000u, EITS_VID_ID },          { "CAPS",        0x004u, EITS_VID_CAPS },
    { "CTRL",        0x008u, EITS_VID_CTRL },        { "STATUS",      0x00Cu, EITS_VID_STATUS },
    { "STICKY",      0x010u, EITS_VID_STICKY },      { "SHELL_DIAG",  0x014u, EITS_VID_SHELL_DIAG },
    { "T_LOCK",      0x018u, EITS_VID_T_LOCK },      { "T_CALIB",     0x01Cu, EITS_VID_T_CALIB },
    { "VIN_FRAMES",  0x020u, EITS_VID_VIN_FRAMES },  { "VOUT_FRAMES", 0x024u, EITS_VID_VOUT_FRAMES },
    { "CRC_IN",      0x028u, EITS_VID_CRC_IN },      { "CRC_OUT",     0x02Cu, EITS_VID_CRC_OUT },
    { "LOOP_CNT",    0x030u, EITS_VID_LOOP_CNT },    { "PERF",        0x040u, EITS_VID_PERF_BASE },
};

/* (register, field name in the markdown, mask written out from BRIEF section 4 [design draft, not in the repo], macro) */
static const struct { const char *reg, *field; uint32_t lit; uint32_t macro; } FIELDS[] = {
    { "CAPS", "ENGINE", 0x1u, EITS_VID_CAPS_ENGINE },   { "CAPS", "SEQ_MIN", 0x2u, EITS_VID_CAPS_SEQ_MIN },
    { "CAPS", "PERF", 0x4u, EITS_VID_CAPS_PERF },       { "CAPS", "CASCADE", 0x8u, EITS_VID_CAPS_CASCADE },
    { "CTRL", "SRC_MODE", 0x3u, EITS_VID_CTRL_SRC_MODE_MASK }, { "CTRL", "LOOP_EN", 0x4u, EITS_VID_CTRL_LOOP_EN },
    { "CTRL", "CLR", 0x8u, EITS_VID_CTRL_CLR },         { "CTRL", "MON_EN", 0x10u, EITS_VID_CTRL_MON_EN },
    { "STATUS", "RAW_LOCK", 0x1u, EITS_VID_STATUS_RAW_LOCK },       { "STATUS", "QUAL_LOCK", 0x2u, EITS_VID_STATUS_QUAL_LOCK },
    { "STATUS", "FRESH_CALIB", 0x4u, EITS_VID_STATUS_FRESH_CALIB }, { "STATUS", "SHELL_RUN", 0x8u, EITS_VID_STATUS_SHELL_RUN },
    { "STATUS", "SHELL_STATE", 0xF0u, EITS_VID_STATUS_SHELL_STATE_MASK },
    { "STATUS", "TMDS_LOCK_Q", 0x100u, EITS_VID_STATUS_TMDS_LOCK_Q }, { "STATUS", "DVI_RELEASED", 0x200u, EITS_VID_STATUS_DVI_RELEASED },
    { "STATUS", "CAM_CFG_DONE", 0x400u, EITS_VID_STATUS_CAM_CFG_DONE }, { "STATUS", "CAM_PCLK_ALIVE", 0x800u, EITS_VID_STATUS_CAM_PCLK_ALIVE },
    { "STATUS", "ACTIVE_SRC", 0x3000u, EITS_VID_STATUS_ACTIVE_MASK },
    { "STICKY", "VIN_FIFO_FULL", 0x1u, EITS_VID_STICKY_VIN_FIFO_FULL }, { "STICKY", "VOUT_FIFO_EMPTY", 0x2u, EITS_VID_STICKY_VOUT_FIFO_EMPTY },
    { "STICKY", "LINE_BAD", 0x4u, EITS_VID_STICKY_LINE_BAD },           { "STICKY", "OVERFLOW", 0x8u, EITS_VID_STICKY_OVERFLOW },
    { "STICKY", "SHELL_CAUSE", 0x10u, EITS_VID_STICKY_SHELL_CAUSE },    { "STICKY", "LEFT_RUN", 0x20u, EITS_VID_STICKY_LEFT_RUN },
    { "STICKY", "LOOP_MISMATCH", 0x40u, EITS_VID_STICKY_LOOP_MISMATCH }, { "STICKY", "RAW_UI", 0x80u, EITS_VID_STICKY_RAW_UI },
    { "STICKY", "DDR_RST", 0x100u, EITS_VID_STICKY_DDR_RST },           { "STICKY", "PLL_STOP", 0x200u, EITS_VID_STICKY_PLL_STOP },
    { "SHELL_DIAG", "CAUSE", 0xF00u, EITS_VID_SHELL_DIAG_CAUSE_MASK },  { "SHELL_DIAG", "DETAIL", 0xFFu, EITS_VID_SHELL_DIAG_DETAIL_MASK },
    { "VIN_FRAMES", "FRAMES", 0xFFFFu, EITS_VID_FRAMES_MASK },          { "VOUT_FRAMES", "FRAMES", 0xFFFFu, EITS_VID_FRAMES_MASK },
    { "LOOP_CNT", "MATCHES", 0xFFFFu, EITS_VID_LOOP_MATCH_MASK },       { "LOOP_CNT", "MISMATCHES", 0xFFFF0000u, EITS_VID_LOOP_MISMATCH_MASK },
};

static void test_map(const char *md_path)
{
    /* ---- the firmware macros against literals typed from BRIEF section 4 (design draft, not in the repository) ---- */
    CHECK(n_c, EITS_VID_BASE == 0xE8030000u, "VID base 0x%08x", (unsigned)EITS_VID_BASE);
    CHECK(n_c, EITS_VID_ID_VALUE == 0x56494431u && EITS_VID_ID_VALUE == (('V' << 24) | ('I' << 16) | ('D' << 8) | '1'), "ID is \"VID1\"");
    for (unsigned i = 0; i < sizeof REGS / sizeof REGS[0]; i++)
        CHECK(n_c, REGS[i].lit == REGS[i].macro, "offset of %s: literal 0x%03x, firmware 0x%03x", REGS[i].name, (unsigned)REGS[i].lit, (unsigned)REGS[i].macro);
    CHECK(n_c, EITS_VID_PERF_WORDS == 16u && EITS_VID_PERF(0) == 0x040u && EITS_VID_PERF(15) == 0x07Cu, "PERF window 0x040..0x07C is 16 words");
    for (unsigned i = 0; i < sizeof FIELDS / sizeof FIELDS[0]; i++)
        CHECK(n_c, FIELDS[i].lit == FIELDS[i].macro, "mask %s.%s: literal 0x%x, firmware 0x%x", FIELDS[i].reg, FIELDS[i].field,
              (unsigned)FIELDS[i].lit, (unsigned)FIELDS[i].macro);
    CHECK(n_c, EITS_VID_CTRL_RESET_VALUE == 0x10u && EITS_VID_CTRL_RW_MASK == 0x1Fu && EITS_VID_CTRL_SRC_MODE_SHIFT == 0u, "CTRL reset value and mask");
    CHECK(n_c, EITS_VID_SRC_AUTO == 0u && EITS_VID_SRC_BARS == 1u && EITS_VID_SRC_PRBS == 2u && EITS_VID_SRC_CAMERA == 3u, "SRC_MODE codes");
    CHECK(n_c, EITS_VID_ACT_BARS == 0u && EITS_VID_ACT_PRBS == 1u && EITS_VID_ACT_CAMERA == 2u, "ACTIVE_SRC codes");
    CHECK(n_c, EITS_VID_STATUS_SHELL_STATE_SHIFT == 4u && EITS_VID_STATUS_ACTIVE_SHIFT == 12u && EITS_VID_SHELL_DIAG_CAUSE_SHIFT == 8u &&
               EITS_VID_LOOP_MISMATCH_SHIFT == 16u && EITS_VID_SHELL_STATE_RUN == 7u, "field shifts");
    CHECK(n_c, EITS_VID_STICKY_ERR_MASK == 0xFFu && EITS_VID_STICKY_INFO_MASK == 0x300u &&
               (EITS_VID_STICKY_ERR_MASK | EITS_VID_STICKY_INFO_MASK) == 0x3FFu, "sticky policy masks cover bits 9..0 without overlap");
    CHECK(n_c, EITS_VID_FEATURES_REQ == 0xAu, "VID present = FEATURES[1] and [3]");
    CHECK(n_c, EITS_SYS_STATUS_DDR_CALIB == 4u && EITS_SYS_STATUS_CAMERA_ALIVE == 8u, "SYS.STATUS[2] is the shell RUN bit and [3] camera alive");

    /* ---- the markdown contract ---- */
    char *text = slurp(md_path);

    CHECK(n_c, text != NULL, "cannot read %s", md_path);
    if (!text)
        return;
    char *copy = strdup(text);

    md_parse_regs(copy);
    free(copy);
    CHECK(n_c, g_md_n == (int)(sizeof REGS / sizeof REGS[0]), "the markdown has %d register rows, expected %u", g_md_n, (unsigned)(sizeof REGS / sizeof REGS[0]));
    {
        unsigned long base = 0u;
        const char *s = strstr(text, "Slot `0x");

        if (s)
            for (const char *p = s + 8; (*p >= '0' && *p <= '9') || (*p >= 'A' && *p <= 'F') || *p == '_'; p++)
                if (*p != '_')
                    base = (base << 4) | (unsigned long)((*p <= '9') ? *p - '0' : *p - 'A' + 10);
        CHECK(n_c, s != NULL && base == EITS_VID_BASE, "markdown slot base 0x%lx != firmware 0x%08x", base, (unsigned)EITS_VID_BASE);
        CHECK(n_c, strstr(text, "(64 KiB)") != NULL, "markdown says the slot is 64 KiB");
    }
    for (unsigned i = 0; i < sizeof REGS / sizeof REGS[0]; i++) {
        const md_reg_t *r = md_find(REGS[i].name);

        CHECK(n_c, r != NULL, "register %s is missing in the markdown", REGS[i].name);
        if (!r)
            continue;
        CHECK(n_c, r->lo == REGS[i].macro, "markdown offset of %s = 0x%lx, firmware 0x%x", REGS[i].name, r->lo, (unsigned)REGS[i].macro);
        if (!strcmp(REGS[i].name, "PERF"))
            CHECK(n_c, r->range && r->hi == 0x07Cu, "PERF row is the range 0x040..0x07C (hi = 0x%lx)", r->hi);
        else
            CHECK(n_c, !r->range, "%s is a single register", REGS[i].name);
    }
    /* every documented field is known, and every known field is documented, with the same bits */
    for (int i = 0; i < g_md_n; i++)
        for (int k = 0; k < g_md[i].nf; k++) {
            int found = 0;
            uint32_t span = (uint32_t)(((g_md[i].f[k].hi - g_md[i].f[k].lo) >= 31u) ? 0xFFFFFFFFu : (((1u << (g_md[i].f[k].hi - g_md[i].f[k].lo + 1u)) - 1u)))
                            << g_md[i].f[k].lo;

            for (unsigned j = 0; j < sizeof FIELDS / sizeof FIELDS[0]; j++)
                if (!strcmp(FIELDS[j].reg, g_md[i].name) && !strcmp(FIELDS[j].field, g_md[i].f[k].name)) {
                    found = 1;
                    CHECK(n_c, span == FIELDS[j].macro, "markdown %s.%s = bits [%u:%u] (0x%x) but firmware mask 0x%x", g_md[i].name,
                          g_md[i].f[k].name, g_md[i].f[k].hi, g_md[i].f[k].lo, (unsigned)span, (unsigned)FIELDS[j].macro);
                }
            CHECK(n_c, found, "markdown field %s.%s [%u:%u] is not known to the test", g_md[i].name, g_md[i].f[k].name, g_md[i].f[k].hi, g_md[i].f[k].lo);
        }
    for (unsigned j = 0; j < sizeof FIELDS / sizeof FIELDS[0]; j++) {
        const md_reg_t *r = md_find(FIELDS[j].reg);
        int found = 0;

        for (int k = 0; r && k < r->nf; k++)
            if (!strcmp(r->f[k].name, FIELDS[j].field))
                found++;
        CHECK(n_c, found == 1, "firmware field %s.%s appears %d times in the markdown (expected 1)", FIELDS[j].reg, FIELDS[j].field, found);
    }
    {
        const md_reg_t *id = md_find("ID"), *ctrl = md_find("CTRL");

        CHECK(n_c, id && strstr(id->cell3, "0x5649_4431") != NULL, "markdown ID value 0x5649_4431");
        CHECK(n_c, ctrl && strstr(ctrl->cell3, "0x0000_0010") != NULL, "markdown CTRL reset value 0x0000_0010");
        CHECK(n_c, ctrl && strstr(ctrl->cell3, "0 AUTO, 1 BARS, 2 PRBS, 3 CAMERA") != NULL, "markdown SRC_MODE codes");
    }
    {   /* the name tables: the firmware prints exactly these words */
        static char st[16][40], ca[16][40];
        int ns = md_table(text, "shell_state", st, 16), nc = md_table(text, "cause", ca, 16);

        CHECK(n_c, ns == 10, "markdown shell_state table has %d rows, expected 10", ns);
        for (int i = 0; i < 10 && ns == 10; i++)
            CHECK(n_c, !strcmp(st[i], vid_state_name((uint32_t)i)), "shell_state %d: markdown '%s', firmware '%s'", i, st[i], vid_state_name((uint32_t)i));
        CHECK(n_c, nc == 13, "markdown cause table has %d rows, expected 13", nc);
        for (int i = 0; i < 13 && nc == 13; i++)
            CHECK(n_c, !strcmp(ca[i], vid_cause_name((uint32_t)i)), "cause %d: markdown '%s', firmware '%s'", i, ca[i], vid_cause_name((uint32_t)i));
    }
    free(text);
}

/* ------------------------------------------- D. whole firmware scenarios ---- */

#define F_BUSERR 1u         /* bus errors are expected (the MOCK line may show them) */

#define MAXMUST 30
#define MAXNOT  12
#define MAXORD  14
#define MAXCNT  8

typedef struct {
    const char *name;
    const char *args;
    unsigned flags;
    const char *must[MAXMUST];     /* ERE patterns that must match some line */
    const char *must_not[MAXNOT];  /* ... that must match none */
    const char *order[MAXORD];     /* must match lines in this order (one after the other) */
    struct { const char *pat; int n; } count[MAXCNT];     /* exactly n lines match */
} scn_t;

static char g_out[1 << 21];
static size_t g_out_n;
static const char *g_exe;
static int g_exit;

static int run_exe(const char *args)
{
    int pfd[2];
    pid_t pid;
    char buf[1024], *argv[64];
    int argc = 0, st = 0;

    snprintf(buf, sizeof buf, "%s", args);
    argv[argc++] = (char *)g_exe;
    for (char *t = strtok(buf, " "); t && argc < 62; t = strtok(NULL, " "))
        argv[argc++] = t;
    argv[argc] = NULL;
    if (pipe(pfd) != 0)
        return -1;
    pid = fork();
    if (pid < 0)
        return -1;
    if (pid == 0) {
        close(pfd[0]);
        dup2(pfd[1], 1);
        dup2(pfd[1], 2);
        close(pfd[1]);
        alarm(180);                                     /* a scenario that never ends is killed, not waited for */
        execv(g_exe, argv);
        _exit(127);
    }
    close(pfd[1]);
    g_out_n = 0u;
    for (;;) {
        ssize_t n = read(pfd[0], g_out + g_out_n, sizeof g_out - 1u - g_out_n);

        if (n <= 0)
            break;
        g_out_n += (size_t)n;
        if (g_out_n + 1u >= sizeof g_out)
            break;
    }
    close(pfd[0]);
    waitpid(pid, &st, 0);
    g_exit = WIFEXITED(st) ? WEXITSTATUS(st) : 1000 + (WIFSIGNALED(st) ? WTERMSIG(st) : 0);
    /* drop the carriage returns of the console */
    size_t o = 0u;
    for (size_t i = 0; i < g_out_n; i++)
        if (g_out[i] != '\r')
            g_out[o++] = g_out[i];
    g_out_n = o;
    g_out[g_out_n] = '\0';
    return 0;
}

static int re_find(const char *pat, const char *text)
{
    regex_t re;
    int rc = regcomp(&re, pat, REG_EXTENDED | REG_NEWLINE | REG_NOSUB);

    if (rc != 0) {
        printf("VID-TESTS: FAIL bad pattern %s\n", pat);
        g_fail++;
        return 0;
    }
    rc = regexec(&re, text, 0, NULL, 0);
    regfree(&re);
    return rc == 0;
}

static int count_lines(const char *pat)
{
    regex_t re;
    int n = 0;

    if (regcomp(&re, pat, REG_EXTENDED | REG_NOSUB) != 0) {
        printf("VID-TESTS: FAIL bad pattern %s\n", pat);
        g_fail++;
        return -1;
    }
    for (char *p = g_out; *p;) {
        char *nl = strchr(p, '\n');

        if (nl)
            *nl = '\0';
        if (regexec(&re, p, 0, NULL, 0) == 0)
            n++;
        if (!nl)
            break;
        *nl = '\n';
        p = nl + 1;
    }
    regfree(&re);
    return n;
}

/* the line index (0-based) of the first line after `from` that matches, or -1 */
static int find_line_after(const char *pat, int from)
{
    regex_t re;
    int idx = 0, hit = -1;

    if (regcomp(&re, pat, REG_EXTENDED | REG_NOSUB) != 0)
        return -1;
    for (char *p = g_out; *p;) {
        char *nl = strchr(p, '\n');

        if (nl)
            *nl = '\0';
        if (idx > from && regexec(&re, p, 0, NULL, 0) == 0) {
            hit = idx;
            if (nl)
                *nl = '\n';
            break;
        }
        idx++;
        if (!nl)
            break;
        *nl = '\n';
        p = nl + 1;
    }
    regfree(&re);
    return hit;
}

static void run_scenario(const scn_t *s)
{
    unsigned before = g_fail;

    n_scn++;
    if (run_exe(s->args) != 0) {
        CHECK(n_d, 0, "[%s] cannot run %s", s->name, g_exe);
        return;
    }
    CHECK(n_d, g_exit == 0, "[%s] exit status %d", s->name, g_exit);
    for (int i = 0; i < MAXMUST && s->must[i]; i++)
        CHECK(n_d, re_find(s->must[i], g_out), "[%s] missing: %s", s->name, s->must[i]);
    for (int i = 0; i < MAXNOT && s->must_not[i]; i++)
        CHECK(n_d, !re_find(s->must_not[i], g_out), "[%s] unexpected: %s", s->name, s->must_not[i]);
    int at = -1;
    for (int i = 0; i < MAXORD && s->order[i]; i++) {
        int hit = find_line_after(s->order[i], at);

        CHECK(n_d, hit > at, "[%s] out of order or missing (#%d): %s", s->name, i, s->order[i]);
        if (hit > at)
            at = hit;
    }
    for (int i = 0; i < MAXCNT && s->count[i].pat; i++) {
        int n = count_lines(s->count[i].pat);

        CHECK(n_d, n == s->count[i].n, "[%s] %d lines match %s, expected %d", s->name, n, s->count[i].pat, s->count[i].n);
    }
    /* hygiene of every scenario: no trap, the bus counters, the VID hygiene counters */
    CHECK(n_d, !re_find("^TRAP", g_out), "[%s] the core trapped", s->name);
    CHECK(n_d, re_find("^MOCK-VID: accesses=[0-9]+ ro_writes=0 unmapped_reads=0 bad_ctrl=0 ", g_out),
          "[%s] VID hygiene (RO write / unmapped read / reserved CTRL bit) in: %s", s->name, strstr(g_out, "MOCK-VID:") ? strstr(g_out, "MOCK-VID:") : "(no MOCK-VID line)");
    if (!(s->flags & F_BUSERR)) {
        CHECK(n_d, re_find("^MOCK: bus_errors=0 res_reads_beyond_npix=0 ", g_out), "[%s] bus errors / out-of-range reads", s->name);
        CHECK(n_d, !re_find("MOCK-BUSERR", g_out), "[%s] MOCK-BUSERR on stderr", s->name);
    }
    if (g_fail != before)
        printf("VID-TESTS: scenario '%s' (%s) FAILED; log tail:\n%.1500s\n", s->name, s->args, g_out_n > 1500u ? g_out + g_out_n - 1500u : g_out);
    else
        printf("VID-TESTS: ok   %s\n", s->name);
}

/* patterns shared by the scenarios */
#define FW_LINE      "^FW: ae350_smoke V0 jobs=35 cpu=800MHz ahb_apb=50MHz polling=1 dcache=off camera=v1-lite cam_dump=0 cam_cfg_timeout_ms=3000 vid=v2 vid_shell_timeout_ms=3000 vid_loop_frames=8$"
#define V0_PASS      "^SYS-TEST: PASS$", "^ENGINE-ID: PASS$", "^WINDOWS: PASS errors=0", "^RESULT: PASS \\(jobs=35, lanes=1596\\)$", "^FAULT-TEST: PASS$"
#define CAM_PASS     "^CAM-RESULT: PASS \\(bringup=PASS capture=PASS sum=PASS engine=PASS\\)$"
#define VID_ID_V2B   "^VID-ID: PASS id=0x56494431 \\(VID1\\) caps=0x00000005 engine=1 seq=SHELL perf=1 cascade=0 ctrl=0x00000010 sys_features=0x0000000f$"
#define VID_SHELL_OK "^VID-SHELL: PASS state=RUN\\(7\\) cause=NONE\\(0\\) detail=0x00 waited_ms=[0-9]+ raw_lock=1 qual_lock=1 fresh_calib=1 tmds=1 dvi=1 tlock=250000\\(5\\.00ms\\) tcalib=9950000\\(199\\.00ms\\) status=0x[0-9a-f]{8} sticky=0x[0-9a-f]{8}$"
/* "before clear 0x00000000": the comparator is switched on only after the settle time, so the frames of the
 * previous source draining out of the VFB are never counted (the model flags them as a loop mismatch if they are) */
#define VID_LOOP_OK  "^VID-LOOP: PASS vin=\\+[1-9][0-9]* vout=\\+[0-9]+ matches=[1-9][0-9]* mismatches=0 sticky=0x00000000 \\(before clear 0x00000000\\) crcin=0x5eed1234 crcout=0x5eed1234 \\(src restored to AUTO, loop_en off\\)$"
/* PERF: before the CLR the statistics since RUN; right after the window the monitor has restarted (0.67 s windows) */
#define VID_PERF_PRE  "^VID-PERF: when=pre-clear 040=0x00c0ffe0 044=0x00c0ffe1 048=0x00c0ffe2 04c=0x00c0ffe3 050=0x00c0ffe4 054=0x00c0ffe5 058=0x00c0ffe6 05c=0x00c0ffe7 060=0x00c0ffe8 064=0x00c0ffe9 068=0x00c0ffea 06c=0x00c0ffeb 070=0x00c0ffec 074=0x00c0ffed 078=0x00c0ffee 07c=0x00c0ffef$"
#define VID_PERF_POST "^VID-PERF: when=post-window 040=0x00000000 044=0x00000000 048=0x00000000 04c=0x00000000 050=0x00000000 054=0x00000000 058=0x00000000 05c=0x00000000 060=0x00000000 064=0x00000000 068=0x00000000 06c=0x00000000 070=0x00000000 074=0x00000000 078=0x00000000 07c=0x00000000$"
#define VID_PERF_LIVE "^VID-PERF: when=live 040=0x00c0ffe0 044=0x00c0ffe1 048=0x00c0ffe2 04c=0x00c0ffe3 050=0x00c0ffe4 054=0x00c0ffe5 058=0x00c0ffe6 05c=0x00c0ffe7 060=0x00c0ffe8 064=0x00c0ffe9 068=0x00c0ffea 06c=0x00c0ffeb 070=0x00c0ffec 074=0x00c0ffed 078=0x00c0ffee 07c=0x00c0ffef$"
#define VID_RES_OK   "^VID-RESULT: PASS \\(id=PASS shell=PASS loop=PASS\\)$"
#define STATUS_LINE  "^VID: id=0x[0-9a-f]{8} caps=0x[0-9a-f]{8} status=0x[0-9a-f]{8} sticky=0x[0-9a-f]{8} vin=[0-9]+ vout=[0-9]+ crcin=0x[0-9a-f]{8} crcout=0x[0-9a-f]{8} loop=[0-9]+/[0-9]+ tlock=[0-9]+ tcalib=[0-9]+ shell=[A-Z_]+ src=(BARS|PRBS|CAMERA) mode=(AUTO|BARS|PRBS|CAMERA)$"
#define NO_BAD       "FAIL", "MISMATCH", "WARN", "^NOTE", "ABORT"

static const scn_t SCN[] = {
    { "V2B healthy: V0 + V1 sections, then VID-ID / SHELL / LOOP / RESULT, a status line per second",
      "--hb 3", 0u,
      { FW_LINE, V0_PASS, CAM_PASS, VID_ID_V2B, VID_SHELL_OK, VID_LOOP_OK, VID_PERF_PRE, VID_PERF_POST, VID_RES_OK,
        "^SMOKE: PASS \\(sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS cam=PASS vid=PASS\\)$", "^HB 3$",
        "^MOCK-VID: .* clr=1 ctrl=0x10 ",                   /* AUTO restored, LOOP_EN off, MON_EN kept, exactly one CLR */
        "^MOCK: .* led=0x10f " },                           /* heartbeat, RUN, HDMI, camera, no error */
      { NO_BAD },
      { "^SMOKE: PASS", "^HB 1$", "^HB 2$", "^HB 3$" },
      { { "^VID-ID:", 1 }, { "^VID-SHELL:", 1 }, { "^VID-LOOP:", 1 }, { STATUS_LINE, 4 }, { "^HB [0-9]+$", 3 },
        { "^VID-PERF:", 2 } } },
    { "V2B: the V2 section comes after the V0 and V1 sections",
      "--hb 1", 0u,
      { "^SMOKE: PASS" }, { NO_BAD },
      { "^SYS-TEST: PASS$", "^FAULT-TEST: PASS$", "^CAM-RESULT: PASS", "^VID-ID: PASS", "^VID-SHELL: PASS",
        "^VID-PERF: when=pre-clear ", "^VID-LOOP: PASS", "^VID-PERF: when=post-window ",   /* the history is read BEFORE the CLR erases it */
        "^VID-RESULT: PASS", "^SMOKE: PASS", "^HB 1$" } },
    { "every status line carries all the documented fields, in order",
      "--hb 2", 0u,
      { STATUS_LINE }, { NO_BAD }, { 0 },
      { { "^VID: id=0x56494431 caps=0x00000005 status=0x[0-9a-f]{8} sticky=0x00000000 vin=[0-9]+ vout=[0-9]+ crcin=0x[0-9a-f]{8} crcout=0x[0-9a-f]{8} loop=[0-9]+/0 tlock=250000 tcalib=9950000 shell=RUN src=(BARS|PRBS|CAMERA) mode=AUTO$", 3 } } },
    { "V2B at 80 MHz (ENGINE_MHZ=80) is accepted: clk_neural 80 MHz",
      "--neural-mhz 80 --hb 1", 0u,
      { V0_PASS, "clk_neural=80MHz", "^CLK-MEAS: OK .*neural=(79|80|81)MHz \\(CLK_INFO 80\\)", "^SYS: ahb_apb=50MHz neural=80MHz ", VID_RES_OK,
        "^SMOKE: PASS \\(sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS cam=PASS vid=PASS\\)$" }, { NO_BAD } },
    { "V2B at 25 MHz is still accepted (50 MHz is exercised only by the --no-vid scenarios below; the accepted-clock check is the same with or without the VID block)",
      "--neural-mhz 25 --hb 1", 0u,
      { V0_PASS, "clk_neural=25MHz", "^SMOKE: PASS .* vid=PASS\\)$" }, { NO_BAD } },
    { "V2A (no engine, stub): ENGINE and CAM-ENGINE are SKIPped, the slot is never touched, the rest PASSes",
      "--no-engine --neural-mhz 25 --hb 3", 0u,
      { "^SYS-TEST: PASS$", "^SYS: .* feat_engine=0 ddr3=1 camera_f=1 hdmi=1$", "^SYS: ID=0x53595331 .* FEATURES=0x0000000e$",
        "^ENGINE: SKIP no-engine SYS.FEATURES=0x0000000e ", "^CLK-MEAS: OK cpu=[0-9]+MHz \\(expect 800\\) neural=n/a \\(no engine\\) ",
        "^CAM-ENGINE: SKIP no-engine", "^CAM-RESULT: PASS \\(bringup=PASS capture=PASS sum=PASS engine=N/A\\)$",
        "^VID-ID: PASS id=0x56494431 \\(VID1\\) caps=0x00000004 engine=0 seq=SHELL perf=1 cascade=0 ctrl=0x00000010 sys_features=0x0000000e$",
        VID_SHELL_OK, "^VID-LOOP: PASS ", VID_RES_OK,
        "^SMOKE: PASS \\(sys=PASS engine=SKIP windows=SKIP jobs=SKIP fault=SKIP cam=PASS vid=PASS\\)$",
        "^MOCK: bus_errors=0 ", "^MOCK-VID: .* engine_stub=1$", "^MOCK: .* led=0x10f " },
      { "FAIL", "MISMATCH", "WARN", "^NOTE", "ABORT", "^JOB ", "^ENGINE: ID", "^RESULT:", "^PERF:", "^FAULT", "^WINDOWS" },
      { 0 }, { { STATUS_LINE, 4 } } },
    { "V2A: a late-locking neural PLL does not matter (no engine to wait for)",
      "--no-engine --neural-mhz 25 --pll-late 40 --hb 1", 0u,
      { "^SMOKE: PASS \\(sys=PASS engine=SKIP " }, { NO_BAD } },
    { "DDR3 shell reaches RUN late (2500 ms): the bounded wait sees it",
      "--vid-run-ms 2500 --hb 2", 0u,
      { "^VID-SHELL: PASS state=RUN\\(7\\) .* waited_ms=([1-9][0-9]{2}|1[0-9]{3}|2[0-9]{3}) .*tcalib=124950000\\(2499\\.00ms\\) ",
        "^VID-LOOP: PASS ", VID_RES_OK, "^SMOKE: PASS .* vid=PASS\\)$" }, { NO_BAD } },
    { "DDR3 shell never reaches RUN (CALIB_WAIT, CALIB_TIMEOUT): bounded, FAIL with state / cause / detail, loop SKIP, picture stays BARS",
      "--vid-shell-stuck 5:5:0x2a --hb 3", 0u,
      { "^VID-ID: PASS ",
        "^VID-SHELL: FAIL reason=shell-timeout state=CALIB_WAIT\\(5\\) cause=CALIB_TIMEOUT\\(5\\) detail=0x2a waited_ms=(29[0-9]{2}|30[0-9]{2}) raw_lock=1 qual_lock=1 fresh_calib=0 tmds=1 dvi=1 ",
        "^VID-LOOP: SKIP \\(the DDR3 shell is not in RUN", "^VID-RESULT: FAIL \\(id=PASS shell=FAIL loop=SKIP\\)$",
        "^SMOKE: FAIL \\(sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS cam=PASS vid=FAIL\\)$", "^HB 3$",
        "^MOCK-VID: .* clr=0 ctrl=0x10 active=0 ",         /* never touched CTRL, AUTO falls back to BARS */
        "^MOCK: .* led=0x11d " },                           /* heartbeat, no RUN, HDMI, camera, ERROR */
      { "^VID-LOOP: PASS", "^TRAP" },
      { 0 }, { { STATUS_LINE, 3 }, { "^VID: .* shell=CALIB_WAIT src=BARS mode=AUTO$", 3 } } },
    { "DDR3 shell stuck in PLL_LOCK_WAIT (PLL_LOCK_TIMEOUT): raw lock never rises",
      "--vid-shell-stuck 2:2:0x00 --hb 1", 0u,
      { "^VID-SHELL: FAIL reason=shell-timeout state=PLL_LOCK_WAIT\\(2\\) cause=PLL_LOCK_TIMEOUT\\(2\\) detail=0x00 .* raw_lock=0 qual_lock=0 fresh_calib=0 tmds=1 dvi=1 tlock=0\\(0\\.00ms\\) tcalib=0\\(0\\.00ms\\) ",
        "^VID-RESULT: FAIL \\(id=PASS shell=FAIL loop=SKIP\\)$" }, { "^VID-LOOP: PASS" } },
    { "loop corruption on every frame: VID-LOOP FAIL (mismatches), AUTO restored, comparator off",
      "--vid-corrupt --hb 1", 0u,
      { "^VID-SHELL: PASS ", "^VID-LOOP: FAIL reason=mismatches vin=\\+[0-9]+ vout=\\+[0-9]+ matches=0 mismatches=[1-9][0-9]* sticky=0x[0-9a-f]*40 ",
        "\\(src restored to AUTO, loop_en off\\)$", "^VID-RESULT: FAIL \\(id=PASS shell=PASS loop=FAIL\\)$",
        "^SMOKE: FAIL .* vid=FAIL\\)$", "^MOCK-VID: .* ctrl=0x10 " }, { "^VID-LOOP: PASS", "^TRAP" } },
    { "ONE flipped CRC bit in the window fails VID-LOOP",
      "--vid-flip-after-clr 3 --hb 1", 0u,
      { "^VID-LOOP: FAIL reason=mismatches vin=\\+[0-9]+ vout=\\+[0-9]+ matches=[1-9][0-9]* mismatches=1 sticky=0x00000040 ",
        "^VID-RESULT: FAIL \\(id=PASS shell=PASS loop=FAIL\\)$", "^MOCK-VID: .* ctrl=0x10 " }, { "^VID-LOOP: PASS" } },
    { "a sticky ERROR bit that appears inside the window fails VID-LOOP (bridge line_bad)",
      "--vid-sticky-after-clr 0x4:2 --hb 1", 0u,
      { "^VID-LOOP: FAIL reason=sticky-error .* matches=[1-9][0-9]* mismatches=0 sticky=0x00000004 ", "^VID-RESULT: FAIL " },
      { "^VID-LOOP: PASS" } },
    { "raw-UI protocol error inside the window fails VID-LOOP",
      "--vid-sticky-after-clr 0x80:3 --hb 1", 0u,
      { "^VID-LOOP: FAIL reason=sticky-error .* sticky=0x00000080 " }, { "^VID-LOOP: PASS" } },
    { "FIFO flags and a shell cause inside the window each fail VID-LOOP",
      "--vid-sticky-after-clr 0x13:2 --hb 1", 0u,
      { "^VID-LOOP: FAIL reason=sticky-error .* sticky=0x00000013 " }, { "^VID-LOOP: PASS" } },
    { "observation bits STICKY[9:8] inside the window do NOT fail it: PASS plus a NOTE",
      "--vid-sticky-after-clr 0x300:2 --hb 1", 0u,
      { "^VID-LOOP: PASS .* sticky=0x00000300 ",
        "^NOTE: VID.STICKY observation bits set: ddr_rst_after_release=1 pll_stop_low_after_run=1 \\(vendor-behaviour probes",
        VID_RES_OK, "^SMOKE: PASS \\(.* vid=PASS\\) notes=1$" },
      { "FAIL", "MISMATCH", "WARN", "ABORT" }, { 0 }, { { "^NOTE:", 2 } } },       /* the note itself + the "informational notes above" line */
    { "a sticky error BEFORE the window (cleared by the CLR) does not fail the new window, and it is reported",
      "--vid-sticky-at 0x4:20 --hb 1", 0u,
      { "^VID-SHELL: PASS .* sticky=0x00000004$", "^VID-LOOP: PASS .* sticky=0x00000000 \\(before clear 0x00000004\\) ", VID_RES_OK },
      { "^TRAP" } },
    { "frame counters frozen (VFB not running): VID-LOOP FAIL no-frames, bounded, AUTO restored",
      "--vid-no-frames --hb 1", 0u,
      { "^VID-LOOP: FAIL reason=no-frames ", "^VID-RESULT: FAIL \\(id=PASS shell=PASS loop=FAIL\\)$", "^MOCK-VID: .* clr=0 ctrl=0x10 ", "^HB 1$" },
      { "^VID-LOOP: PASS" } },
    { "wrong VID.ID: VID-ID FAIL, shell and loop SKIP, CTRL never written",
      "--vid-bad-id --hb 2", 0u,
      { "^VID-ID: FAIL reason=bad-id id=0x56494432 \\(expected 0x56494431\\) ", "^VID-RESULT: FAIL \\(id=FAIL shell=SKIP loop=SKIP\\)$",
        "^SMOKE: FAIL \\(.* vid=FAIL\\)$", "^MOCK-VID: .* clr=0 ctrl=0x10 ", "^HB 2$" },
      { "^VID-SHELL", "^VID-LOOP" } },
    { "VID.CAPS.engine = 0 while SYS.FEATURES says engine: VID-ID FAIL and the engine slot is NOT touched",
      "--vid-caps 0x4 --hb 1", 0u,
      { "^VID-ID: FAIL reason=caps-mismatch id=0x56494431 \\(VID1\\) caps=0x00000004 engine=0 ",
        "^VID-ID: VID.CAPS.engine=0 but SYS.FEATURES.engine_slice=1: the engine slot was not touched$",
        "^ENGINE: SKIP no-engine SYS.FEATURES=0x0000000f ", "^VID-RESULT: FAIL \\(id=FAIL shell=SKIP loop=SKIP\\)$" },
      { "^JOB ", "^ENGINE: ID", "^TRAP" } },
    { "VID.CAPS.engine = 1 on a stub-engine bitstream: VID-ID FAIL, no engine access, no bus error",
      "--no-engine --neural-mhz 25 --vid-caps 0x5 --hb 1", 0u,
      { "^VID-ID: FAIL reason=caps-mismatch ", "^ENGINE: SKIP no-engine SYS.FEATURES=0x0000000e ", "^MOCK: bus_errors=0 " },
      { "^JOB ", "^TRAP" } },
    { "MIN sequencer and no perf monitor are shown in VID-ID and no VID-PERF is printed",
      "--vid-caps 0x3 --hb 11", 0u,
      { "^VID-ID: PASS id=0x56494431 \\(VID1\\) caps=0x00000003 engine=1 seq=MIN perf=0 cascade=0 ",
        "^SMOKE-AGAIN: PASS \\(.* vid=PASS\\)$" },
      { "^VID-PERF", "FAIL" } },
    { "perf line: before the CLR, after the window and with every SMOKE-AGAIN",
      "--hb 11", 0u,
      { "^SMOKE-AGAIN: PASS \\(sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS cam=PASS vid=PASS\\)$", "^HB 11$" },
      { NO_BAD }, { 0 }, { { "^VID-PERF:", 3 }, { "^VID-PERF: when=pre-clear ", 1 }, { "^VID-PERF: when=post-window ", 1 },
                           { "^VID-PERF: when=live 040=0x00c0ffe0 ", 1 }, { STATUS_LINE, 12 } } },
    { "V2 firmware on a V1 bitstream (no VID block): VID FAIL no-vid, the slot is never touched, V0 LED map",
      "--no-vid --neural-mhz 50 --hb 3", 0u,
      { V0_PASS, CAM_PASS, "^SYS: .* feat_engine=1 ddr3=0 camera_f=1 hdmi=0$",
        "^VID-ID: FAIL reason=no-vid SYS.FEATURES=0x00000005 ", "^VID-RESULT: FAIL \\(id=FAIL shell=SKIP loop=SKIP\\)$",
        "^SMOKE: FAIL \\(sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS cam=PASS vid=FAIL\\)$", "^HB 3$",
        "^MOCK: bus_errors=0 .* led=0x11f ",                /* V0 map: heartbeat, sys, jobs, fault pass, any fail */
        "^MOCK-VID: accesses=0 " },
      { "^VID: ", "^TRAP" } },
    { "V2 firmware on a V0 bitstream (no camera, no VID): CAM FAIL and VID FAIL, no trap, no bus error",
      "--no-vid --no-cam --neural-mhz 50 --hb 2", 0u,
      { V0_PASS, "^CAM: FAIL no-camera SYS.FEATURES=0x00000001 ", "^VID-ID: FAIL reason=no-vid SYS.FEATURES=0x00000001 ",
        "^SMOKE: FAIL \\(sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS cam=FAIL vid=FAIL\\)$", "^HB 2$",
        "^MOCK-VID: accesses=0 " },
      { "^VID: ", "^TRAP" } },
    { "V2 firmware on a stub-engine bitstream with SYS.FEATURES[0] = 0 (the V2A shape): no engine access (the real V0 noengine bitstream reports FEATURES = 0001, so it is NOT this case)",
      "--no-vid --no-cam --no-engine --neural-mhz 25 --hb 2", 0u,
      { "^SYS-TEST: PASS$", "^SYS: ID=0x53595331 .* FEATURES=0x00000000$", "^ENGINE: SKIP no-engine SYS.FEATURES=0x00000000 ",
        "^CAM: FAIL no-camera ", "^VID-ID: FAIL reason=no-vid ",
        "^SMOKE: FAIL \\(sys=PASS engine=SKIP windows=SKIP jobs=SKIP fault=SKIP cam=FAIL vid=FAIL\\)$", "^MOCK: bus_errors=0 ",
        "^HB 2$" },
      { "^TRAP", "^JOB " } },
    { "camera has no PCLK (--cam-no-pclk): CAM FAIL, VID section still PASSes, AUTO falls back to PRBS",
      "--cam-no-pclk --hb 3", 0u,
      { "^CAM: FAIL no-sensor reason=no_pclk ", VID_ID_V2B, VID_SHELL_OK, "^VID-LOOP: PASS ", VID_RES_OK,
        "^SMOKE: FAIL \\(sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS cam=FAIL vid=PASS\\)$",
        "^MOCK: .* led=0x117 " },                           /* heartbeat, RUN, HDMI, camera DOWN, error (cam FAIL verdict) */
      { "^TRAP" }, { 0 }, { { "^VID: id=.* status=0x000017[0-9a-f]{2} .* src=PRBS mode=AUTO$", 4 }, { "^VID: .* src=CAMERA", 0 } } },
    { "camera never configured (SCCB NACK): same, camera bits 10 and 11 clear",
      "--cam-nack --hb 2", 0u,
      { "^CAM: FAIL no-sensor reason=cfg_error ", "^VID-LOOP: PASS ", VID_RES_OK, "^SMOKE: FAIL .* cam=FAIL vid=PASS\\)$" },
      { "^TRAP" }, { 0 }, { { "^VID: id=.* status=0x000013[0-9a-f]{2} .* src=PRBS mode=AUTO$", 3 } } },
    { "camera sequencer stuck in PWDN (no XCLK): CAM FAIL cfg_timeout, the VID section does not depend on it",
      "--cam-stuck --hb 2", 0u,
      { "^CAM: FAIL no-sensor reason=cfg_timeout .* state=PWDN ", "^VID-LOOP: PASS ", VID_RES_OK,
        "^SMOKE: FAIL \\(sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS cam=FAIL vid=PASS\\)$" },
      { "^TRAP" }, { 0 }, { { "^VID: id=.* status=0x000013[0-9a-f]{2} .* src=PRBS mode=AUTO$", 3 } } },
    { "'v' key cycles BARS -> PRBS -> CAMERA -> AUTO, one verdict per press, the monitor follows",
      "--rx vvvv --hb 6", 0u,
      { "^MOCK-VID: .* ctrl=0x10 " },
      { "^TRAP", "^VID-SRC: FAIL" },
      { "^VID-RESULT: PASS", "^VID-SRC: PASS mode=BARS\\(1\\) active=BARS status=0x[0-9a-f]{8} sticky=0x[0-9a-f]{8}$",
        "^VID: .* src=BARS mode=BARS$",
        "^VID-SRC: PASS mode=PRBS\\(2\\) active=PRBS vin=\\+[1-9][0-9]* vout=\\+[0-9]+ matches=[1-9][0-9]* mismatches=0 sticky=0x00000000 ",
        "^VID: .* src=PRBS mode=PRBS$",
        "^VID-SRC: PASS mode=CAMERA\\(3\\) active=CAMERA vin=\\+[1-9][0-9]* vout=\\+[0-9]+ ",
        "^VID: .* src=CAMERA mode=CAMERA$",
        "^VID-SRC: PASS mode=AUTO\\(0\\) active=CAMERA status=0x[0-9a-f]{8} sticky=0x[0-9a-f]{8}$",
        "^VID: .* src=CAMERA mode=AUTO$" },
      { { "^VID-SRC:", 4 } } },
    { "'v' pressed five times wraps around to BARS again",
      "--rx vvvvv --hb 7", 0u,
      { "^MOCK-VID: .* ctrl=0x11 " },                       /* BARS selected last, MON_EN kept */
      { "^TRAP", "^VID-SRC: FAIL" }, { 0 },
      { { "^VID-SRC: PASS mode=BARS", 2 }, { "^VID-SRC:", 5 } } },
    { "'v' with the camera dead: BARS and PRBS PASS, CAMERA is refused (mode unchanged), AUTO picks PRBS",
      "--cam-no-pclk --rx vvvv --hb 6", 0u,
      { "^MOCK-VID: .* ctrl=0x10 " },
      { "^TRAP" },
      { "^VID-SRC: PASS mode=BARS\\(1\\) active=BARS ", "^VID-SRC: PASS mode=PRBS\\(2\\) active=PRBS ",
        "^VID-SRC: FAIL mode=CAMERA\\(3\\) active=PRBS reason=cam-not-alive status=0x[0-9a-f]{8} ",
        "^VID-SRC: PASS mode=AUTO\\(0\\) active=PRBS " } },
    { "'v' with the DDR3 shell dead: BARS and AUTO PASS (HDMI works without DDR3), PRBS and CAMERA are refused",
      "--vid-shell-stuck 5:5:0x2a --rx vvvv --hb 6", 0u,
      { "^MOCK-VID: .* clr=0 ctrl=0x10 active=0 " },
      { "^TRAP", "^VID-SRC: PASS mode=PRBS", "^VID-SRC: PASS mode=CAMERA" },
      { "^VID-SRC: PASS mode=BARS\\(1\\) active=BARS ", "^VID-SRC: FAIL mode=PRBS\\(2\\) active=BARS reason=shell-not-run ",
        "^VID-SRC: FAIL mode=CAMERA\\(3\\) active=BARS reason=shell-not-run ", "^VID-SRC: PASS mode=AUTO\\(0\\) active=BARS " } },
    { "'v' with a stuck source mux: BARS PASS (it is BARS), PRBS and CAMERA FAIL no-switch, AUTO FAIL wrong-source",
      "--vid-src-stuck --rx vvvv --hb 6", 0u,
      { "^MOCK-VID: .* ctrl=0x10 " },
      { "^TRAP" },
      { "^VID-SRC: PASS mode=BARS\\(1\\) active=BARS ", "^VID-SRC: FAIL mode=PRBS\\(2\\) active=BARS reason=no-switch ",
        "^VID-SRC: FAIL mode=CAMERA\\(3\\) active=BARS reason=no-switch ", "^VID-SRC: FAIL mode=AUTO\\(0\\) active=BARS reason=wrong-source " } },
    { "'v' PRBS verdict fails on a corrupted loopback (the mode stays PRBS, the next key leaves it)",
      "--vid-corrupt --rx vv --hb 4", 0u,
      { "^MOCK-VID: .* ctrl=0x16 " },                       /* the PRBS key failed but left PRBS + LOOP_EN + MON_EN selected */
      { "^TRAP" },
      { "^VID-LOOP: FAIL reason=mismatches ", "^VID-SRC: PASS mode=BARS\\(1\\) ", "^VID-SRC: FAIL mode=PRBS\\(2\\) active=PRBS reason=mismatches " } },
    { "re-run with 'r': the V2 section runs again (two VID-RESULT lines, two CLR), AUTO restored",
      "--rx r --hb 3", 0u,
      { "^SMOKE-RERUN: run=2$", "^MOCK-VID: .* clr=2 ctrl=0x10 " },
      { NO_BAD }, { 0 }, { { "^VID-RESULT: PASS ", 2 }, { "^SMOKE: PASS ", 2 } } },
    { "after 'r' the 'v' cycle starts at BARS again (the section resets it)",
      "--rx vrv --hb 5", 0u,
      { "^SMOKE-RERUN: run=2$" }, { "^TRAP", "^VID-SRC: FAIL" },
      { "^VID-SRC: PASS mode=BARS\\(1\\) ", "^SMOKE-RERUN: run=2$", "^VID-SRC: PASS mode=BARS\\(1\\) " } },
    { "unknown keys are ignored",
      "--rx xyzq --hb 5", 0u,
      { VID_RES_OK }, { "^VID-SRC", "^TRAP" } },
    { "'v' on a bitstream without the VID block: one FAIL line, nothing touched",
      "--no-vid --rx v --hb 2", 0u,
      { "^VID-SRC: FAIL reason=no-vid ", "^MOCK-VID: accesses=0 " }, { "^TRAP" } },
    { "the shell leaves RUN after the section (PLL loss): status lines show the restart, sticky 0x30, cause, error LED",
      "--vid-leave-run 2000 --vid-leave-hold 3000 --hb 4", 0u,
      { "^VID-RESULT: PASS ", "^SMOKE: PASS ",
        "^VID: .* status=0x[0-9a-f]{6}93 sticky=0x00000030 .* shell=PLL_RESTART_HOLD src=",   /* state 9, raw + qualified lock, no RUN */
        "^MOCK: .* led=0x11c ",                                 /* n = 4: heartbeat off, no RUN, HDMI, camera, ERROR */
        "^MOCK-VID: .* sticky=0x030 state=9 " },
      { "^TRAP" } },
    { "a sticky error that shows up later is visible in the status lines and lights the error LED",
      "--vid-sticky-at 0x4:2400 --hb 4", 0u,
      { "^VID-RESULT: PASS ", "^VID: .* sticky=0x00000004 ", "^MOCK: .* led=0x1[1-9a-f][0-9a-f] " }, { "^TRAP" } },
};

static void run_all_scenarios(void)
{
    for (unsigned i = 0; i < sizeof SCN / sizeof SCN[0]; i++)
        run_scenario(&SCN[i]);
}

/* ------------------------------------------------------------------ main ---- */

int main(int argc, char **argv)
{
    const char *md = NULL;

    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--exe") && i + 1 < argc)
            g_exe = argv[++i];
        else if (!strcmp(argv[i], "--md") && i + 1 < argc)
            md = argv[++i];
        else {
            fprintf(stderr, "usage: host_vid_check --exe <mock_run_v2> --md <VID_CSR_V2.md>\n");
            return 2;
        }
    }
    if (!g_exe || !md) {
        fprintf(stderr, "usage: host_vid_check --exe <mock_run_v2> --md <VID_CSR_V2.md>\n");
        return 2;
    }
    test_helpers();
    test_judges();
    test_scripted();
    test_map(md);
    run_all_scenarios();
    printf("VID-TESTS: %s (%u checks: %u helpers, %u scripted-bus, %u register map / markdown, %u firmware flow in %u scenarios; %u failed)\n",
           g_fail == 0u ? "PASS" : "FAIL", g_checks, n_a, n_b, n_c, n_d, n_scn, g_fail);
    return g_fail == 0u ? 0 : 1;
}
