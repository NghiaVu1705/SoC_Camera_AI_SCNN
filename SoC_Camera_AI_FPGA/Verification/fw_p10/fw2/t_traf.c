/*
 * t_traf.c - independent test of the traffic-light interface (Plan F7-03; CR-P0-15; ICD-340/342/345/346).
 *
 * Device under test: src/eits_traffic.c - the hardware half (eits_p10_traffic_*, a CSR driver at ENGINE + 0x2C0)
 * and the host reference model (eits_traffic_step), which must be a valid reference of the RTL block:
 *   lamp  one-hot, bit 0 green, bit 1 yellow, bit 2 red (eits_p10_traffic.v, Spec CR-P0-15)
 *   state 0 IDLE 1 GREEN_NS 2 YELLOW_NS 3 ALL_RED_NS 4 GREEN_EW 5 YELLOW_EW 6 ALL_RED_EW 7 REQ 8 FAULT
 *   Q1    green 10..30 s, yellow 3 s, all-red 1 s, fairness <= 40 s, never two phases non-red
 * The register bits of the block are the proposal of eits_p10.h (Spec T-04 d names the registers, not their bits).
 *
 * usage: t_traf
 */
#include <stdio.h>
#include <string.h>

#include "eits_p10.h"
#include "eits_traffic.h"
#include "fw2v_check.h"
#include "fw2v_ddr.h"
#include "fw2v_hw.h"

static void s_decode(void)
{
    /* every status word of the documented layout, plus garbage in the unused bits */
    unsigned bad_states = 0;
    for (uint32_t raw = 0; raw < (1u << 16); raw++) {
        for (unsigned junk = 0; junk < 2; junk++) {
            uint32_t r = junk ? (raw | 0xFFFF0000u) : raw;
            hw_traf.status_raw = r;
            EitsTrafficHw hw;
            memset(&hw, 0x5A, sizeof hw);
            int rc = eits_p10_traffic_read(&hw);
            unsigned state = r & 0xFu;
            V_CHECK(hw.raw == r, "raw %08x read as %08x", r, hw.raw);
            V_CHECK(hw.fault == ((r >> 4) & 1u) && hw.stale == ((r >> 5) & 1u), "fault/stale of %08x: %u/%u", r, hw.fault, hw.stale);
            if (state <= 8) {
                V_CHECK(rc == 0, "status %08x: rc=%d", r, rc);
                V_CHECK((unsigned)hw.state == state, "status %08x: state %d", r, (int)hw.state);
                V_CHECK(hw.lamp_ns == ((r >> 8) & 7u) && hw.lamp_ew == ((r >> 12) & 7u), "status %08x: lamps %u/%u", r, hw.lamp_ns, hw.lamp_ew);
                V_CHECK(hw.bad_state == 0, "status %08x: bad_state set", r);
            } else {
                bad_states++;
                V_CHECK(rc == 1, "undefined state %u: rc=%d, want 1", state, rc);
                V_CHECK(hw.bad_state == 1, "undefined state %u: bad_state not set", state);
                V_CHECK(hw.state == EITS_TRAFFIC_FAULT, "undefined state %u decoded as %d", state, (int)hw.state);
                V_CHECK(hw.lamp_ns == EITS_LAMP_RED && hw.lamp_ew == EITS_LAMP_RED, "undefined state %u: lamps %u/%u not forced to red", state,
                        hw.lamp_ns, hw.lamp_ew);
            }
        }
    }
    V_CHECK(bad_states == 7u * 4096u * 2u, "bad-state count %u", bad_states);
}

static void s_lamps_safe(void)
{
    /* the Q1 safety property on what is read back: both heads one-hot, never both non-red */
    for (unsigned ns = 0; ns < 8; ns++) {
        for (unsigned ew = 0; ew < 8; ew++) {
            EitsTrafficHw hw;
            memset(&hw, 0, sizeof hw);
            hw.lamp_ns = (uint8_t)ns;
            hw.lamp_ew = (uint8_t)ew;
            hw.state = EITS_TRAFFIC_IDLE;
            int onehot_ns = ns == 1 || ns == 2 || ns == 4;
            int onehot_ew = ew == 1 || ew == 2 || ew == 4;
            int want = onehot_ns && onehot_ew && (ns == 4 || ew == 4);
            int got = eits_p10_traffic_lamps_safe(&hw);
            V_CHECK((got != 0) == want, "lamps_safe(ns=%u, ew=%u) = %d, want %d", ns, ew, got, want);
        }
    }
}

static void s_rtl_table(void)
{
    /* the lamp table of eits_p10_traffic.v for the nine states: decode must be safe and the encodings the ICD ones */
    static const struct { unsigned st, ns, ew; } rtl[9] = {
        { 0, 4, 4 }, { 1, 1, 4 }, { 2, 2, 4 }, { 3, 4, 4 }, { 4, 4, 1 }, { 5, 4, 2 }, { 6, 4, 4 }, { 7, 4, 4 }, { 8, 4, 4 },
    };
    for (unsigned i = 0; i < 9; i++) {
        hw_traf.status_raw = rtl[i].st | (rtl[i].ns << 8) | (rtl[i].ew << 12);
        EitsTrafficHw hw;
        int rc = eits_p10_traffic_read(&hw);
        V_CHECK(rc == 0 && (unsigned)hw.state == rtl[i].st, "RTL state %u decoded %d (rc %d)", rtl[i].st, (int)hw.state, rc);
        V_CHECK(eits_p10_traffic_lamps_safe(&hw) != 0, "RTL state %u reads as unsafe", rtl[i].st);
        const char *nm = eits_traffic_state_name(hw.state);
        V_CHECK(nm != NULL && nm[0], "state %u has no name", rtl[i].st);
    }
    EitsTrafficHw hw;
    hw_traf.status_raw = 7;
    eits_p10_traffic_read(&hw);
    V_CHECK(strstr(eits_traffic_state_name(hw.state), "REQ") != NULL, "state 7 is named '%s', ICD-345 says REQ", eits_traffic_state_name(hw.state));
    hw_traf.status_raw = 8;
    eits_p10_traffic_read(&hw);
    V_CHECK(strstr(eits_traffic_state_name(hw.state), "FAULT") != NULL, "state 8 is named '%s', ICD-346 says FAULT", eits_traffic_state_name(hw.state));
    V_CHECK(EITS_LAMP_GREEN == 1u && EITS_LAMP_YELLOW == 2u && EITS_LAMP_RED == 4u, "lamp macros %u %u %u (ICD-340/342)", EITS_LAMP_GREEN,
            EITS_LAMP_YELLOW, EITS_LAMP_RED);
    V_CHECK(EITS_TRAFFIC_REQ == 7 && EITS_TRAFFIC_FAULT == 8, "state enum REQ=%d FAULT=%d", (int)EITS_TRAFFIC_REQ, (int)EITS_TRAFFIC_FAULT);
    /* names are distinct */
    for (int a = 0; a <= 8; a++)
        for (int b = a + 1; b <= 8; b++)
            V_CHECK(strcmp(eits_traffic_state_name((EitsTrafficState)a), eits_traffic_state_name((EitsTrafficState)b)) != 0, "states %d and %d share a name", a, b);
}

static int q1_valid(const EitsTrafficConfig *c)
{
    return c->green_ns_ms >= 10000u && c->green_ns_ms <= 30000u && c->green_ew_ms >= 10000u && c->green_ew_ms <= 30000u &&
           c->yellow_ms == 3000u && c->all_red_ms == 1000u && c->fairness_ms <= 40000u;
}

static void s_configure(void)
{
    EitsTrafficConfig def;
    eits_traffic_default_config(&def);
    V_CHECK(q1_valid(&def), "default config is not Q1-valid: green %u/%u yellow %u all-red %u fairness %u", def.green_ns_ms, def.green_ew_ms,
            def.yellow_ms, def.all_red_ms, def.fairness_ms);
    V_CHECK(eits_traffic_config_validate(&def) == 0, "validate(default) = %d", eits_traffic_config_validate(&def));
    V_CHECK(def.green_ns_ms == def.green_ew_ms, "default green durations differ (%u/%u): the block has one green register", def.green_ns_ms,
            def.green_ew_ms);

    hw_traf_reset();
    int rc = eits_p10_traffic_configure(&def);
    V_CHECK(rc == 0, "configure(default) rc=%d", rc);
    V_CHECK(hw_traf.green_ms == def.green_ns_ms && hw_traf.yellow_ms == def.yellow_ms && hw_traf.allred_ms == def.all_red_ms,
            "registers hold green=%u yellow=%u allred=%u, config %u %u %u", hw_traf.green_ms, hw_traf.yellow_ms, hw_traf.allred_ms, def.green_ns_ms,
            def.yellow_ms, def.all_red_ms);
    V_CHECK(hw_traf.green_writes == 1 && hw_traf.yellow_writes == 1 && hw_traf.allred_writes == 1, "writes green=%u yellow=%u allred=%u",
            hw_traf.green_writes, hw_traf.yellow_writes, hw_traf.allred_writes);
    V_CHECK(hw_traf.ctrl_writes == 0 || (hw_traf.last_ctrl_write & 2u) == 0, "configure pulsed FAULT_CLEAR");

    /* the Q1 boundaries of the green duration */
    static const uint32_t greens[] = { 0, 1, 9999, 10000, 10001, 20000, 29999, 30000, 30001, 40000, 0xFFFFFFFFu };
    for (unsigned i = 0; i < sizeof greens / sizeof greens[0]; i++) {
        EitsTrafficConfig c = def;
        c.green_ns_ms = c.green_ew_ms = greens[i];
        int want_ok = greens[i] >= 10000u && greens[i] <= 30000u;
        hw_traf_reset();
        int vr = eits_traffic_config_validate(&c);
        V_CHECK((vr == 0) == want_ok, "validate(green %u) = %d, Q1 says %s", greens[i], vr, want_ok ? "valid" : "invalid");
        rc = eits_p10_traffic_configure(&c);
        V_CHECK((rc == 0) == want_ok, "configure(green %u) rc=%d, Q1 says %s", greens[i], rc, want_ok ? "valid" : "invalid");
        if (!want_ok) {
            V_CHECK(rc == -2, "configure(green %u) rc=%d, header says -2", greens[i], rc);
            V_CHECK(hw_traf.green_writes + hw_traf.yellow_writes + hw_traf.allred_writes == 0, "configure(green %u) wrote the block although it refused", greens[i]);
        } else {
            V_CHECK(hw_traf.green_ms == greens[i], "green register %u, wanted %u", hw_traf.green_ms, greens[i]);
        }
    }
    /* yellow 3 s, all-red 1 s, fairness <= 40 s */
    static const uint32_t ys[] = { 0, 1, 2999, 3001, 6000 };
    for (unsigned i = 0; i < sizeof ys / sizeof ys[0]; i++) {
        EitsTrafficConfig c = def;
        c.yellow_ms = ys[i];
        hw_traf_reset();
        rc = eits_p10_traffic_configure(&c);
        V_CHECK(rc == -2, "configure(yellow %u) rc=%d, Q1 fixes yellow at 3000", ys[i], rc);
        V_CHECK(hw_traf.yellow_writes == 0, "yellow %u reached the block", ys[i]);
        c = def;
        c.all_red_ms = ys[i];
        hw_traf_reset();
        rc = eits_p10_traffic_configure(&c);
        V_CHECK(rc == -2, "configure(all-red %u) rc=%d, Q1 fixes all-red at 1000", ys[i], rc);
    }
    {
        EitsTrafficConfig c = def;
        c.fairness_ms = 40001u;
        V_CHECK(eits_p10_traffic_configure(&c) == -2, "fairness 40001 accepted");
        c.fairness_ms = 40000u;
        V_CHECK(eits_p10_traffic_configure(&c) == 0, "fairness 40000 refused");
    }
    /* one green register for both phases */
    {
        EitsTrafficConfig c = def;
        c.green_ns_ms = 12000u;
        c.green_ew_ms = 20000u;
        hw_traf_reset();
        rc = eits_p10_traffic_configure(&c);
        V_CHECK(rc == -3, "green_ns != green_ew: rc=%d, header says -3", rc);
        V_CHECK(hw_traf.green_writes == 0, "green written although the phases differ");
    }
    V_CHECK(eits_p10_traffic_configure(NULL) == -1, "configure(NULL)");
}

static void s_controls(void)
{
    hw_traf_reset();
    eits_p10_traffic_enable(1);
    V_CHECK(hw_traf.ctrl_enable == 1 && (hw_traf.last_ctrl_write & 3u) == 1u, "enable(1): CTRL write %08x", hw_traf.last_ctrl_write);
    eits_p10_traffic_enable(0);
    V_CHECK(hw_traf.ctrl_enable == 0 && (hw_traf.last_ctrl_write & 3u) == 0u, "enable(0): CTRL write %08x", hw_traf.last_ctrl_write);
    eits_p10_traffic_enable(1);
    unsigned pulses = hw_traf.fault_clear_pulses;
    eits_p10_traffic_fault_clear();
    V_CHECK(hw_traf.fault_clear_pulses == pulses + 1u, "fault_clear: %u pulses", hw_traf.fault_clear_pulses - pulses);
    V_CHECK(hw_traf.ctrl_enable == 1, "fault_clear switched the controller off (the safety core must stay enabled)");
    V_CHECK(hw_traf.ctrl_enable == 1 && (hw_traf.last_ctrl_write & 1u) == 1u, "fault_clear wrote CTRL %08x without ENABLE", hw_traf.last_ctrl_write);
    /* a second clear is a second pulse */
    eits_p10_traffic_fault_clear();
    V_CHECK(hw_traf.fault_clear_pulses == pulses + 2u, "second fault_clear: %u pulses", hw_traf.fault_clear_pulses - pulses);
    /* fault_clear with the controller disabled must not enable it */
    eits_p10_traffic_enable(0);
    eits_p10_traffic_fault_clear();
    V_CHECK(hw_traf.ctrl_enable == 0, "fault_clear enabled a disabled controller");

    /* demand: bit 1 valid, bit 0 phase (0 NS, 1 EW) */
    struct { int valid; EitsTrafficPhase ph; uint32_t want; } d[] = {
        { 1, EITS_TRAFFIC_NS, 2u }, { 1, EITS_TRAFFIC_EW, 3u },
    };
    for (unsigned i = 0; i < 2; i++) {
        eits_p10_traffic_demand(d[i].valid, d[i].ph);
        V_CHECK(hw_traf.demand == d[i].want, "demand(%d,%d): register %u, want %u", d[i].valid, (int)d[i].ph, hw_traf.demand, d[i].want);
    }
    eits_p10_traffic_demand(0, EITS_TRAFFIC_EW);
    V_CHECK((hw_traf.demand & 2u) == 0, "demand(0): DEMAND_VALID still set (%u)", hw_traf.demand);
    eits_p10_traffic_demand(0, EITS_TRAFFIC_NS);
    V_CHECK((hw_traf.demand & 2u) == 0, "demand(0, NS): DEMAND_VALID still set (%u)", hw_traf.demand);
    /* any non-zero valid is a valid demand */
    eits_p10_traffic_demand(7, EITS_TRAFFIC_EW);
    V_CHECK((hw_traf.demand & 3u) == 3u, "demand(7, EW): register %u", hw_traf.demand);
    V_CHECK(hw_bad_slot == 0 && hw_bad_align == 0 && hw_unknown_off == 0, "MMIO: slot=%u align=%u unknown=%u", hw_bad_slot, hw_bad_align, hw_unknown_off);
}

/* ---- the host reference model against the Q1 properties --------------------------------------------- */
typedef struct {
    unsigned ns, ew;            /* lamps at the previous tick */
    uint64_t t_ns_change, t_ew_change;
} Q1Mon;

static void s_reference_model(void)
{
    EitsTrafficConfig cfg;
    eits_traffic_default_config(&cfg);
    for (unsigned scenario = 0; scenario < 4; scenario++) {
        EitsTraffic t;
        EitsTrafficOutput out;
        uint64_t now = 1000;
        eits_traffic_init(&t, &cfg, now);
        unsigned pat_period[4] = { 7000, 23000, 61000, 100 };
        uint64_t end = now + 2ull * 3600ull * 1000ull;
        unsigned prev_ns = 0, prev_ew = 0;
        uint64_t t_ns = now, t_ew = now;            /* start of the current lamp colour of each head */
        uint64_t t_demand_ns = 0, t_demand_ew = 0;  /* when an unserved demand of a phase started */
        unsigned conflicts = 0, lamp_bad = 0;
        unsigned green_runs = 0, max_green = 0, min_green = 0xFFFFFFFFu;
        unsigned long long max_wait = 0;
        unsigned demand_phase_now = 0;
        int demand_on = 0;
        for (; now < end; now += 50) {
            if (scenario == 0) {
                demand_on = ((now / pat_period[0]) & 1u) != 0;
                demand_phase_now = (unsigned)((now / (2 * pat_period[0])) & 1u);
            } else if (scenario == 1) {
                demand_on = 1;
                demand_phase_now = (unsigned)((now / 3000) & 1u);
            } else if (scenario == 2) {
                demand_on = ((now / 1000) % 7u) < 5u;
                demand_phase_now = ((now / 11000) % 3u) == 0 ? 1u : 0u;
            } else {
                demand_on = (v_below(100) < 30);
                demand_phase_now = v_below(2);
            }
            eits_traffic_step(&t, now, demand_on, (EitsTrafficPhase)demand_phase_now, &out);
            if (out.ack_pending)
                eits_traffic_ack(&t, out.seq, now);     /* the loop-back of req/ack inside the top */
            unsigned ns = out.lamp_ns, ew = out.lamp_ew;
            /* lamp encodings: one-hot */
            if (!((ns == 1 || ns == 2 || ns == 4) && (ew == 1 || ew == 2 || ew == 4)))
                lamp_bad++;
            if (ns != 4 && ew != 4)
                conflicts++;
            if (ns != prev_ns) {
                if (prev_ns == 1) {                      /* a green of the NS head ended */
                    unsigned g = (unsigned)(now - t_ns);
                    green_runs++;
                    if (g > max_green)
                        max_green = g;
                    if (g < min_green)
                        min_green = g;
                }
                t_ns = now;
                prev_ns = ns;
            }
            if (ew != prev_ew) {
                if (prev_ew == 1) {
                    unsigned g = (unsigned)(now - t_ew);
                    green_runs++;
                    if (g > max_green)
                        max_green = g;
                    if (g < min_green)
                        min_green = g;
                }
                t_ew = now;
                prev_ew = ew;
            }
            /* waiting time of an unserved demand */
            if (demand_on && demand_phase_now == 0 && ns != 1) {
                if (!t_demand_ns)
                    t_demand_ns = now;
            } else if (ns == 1) {
                t_demand_ns = 0;
            }
            if (demand_on && demand_phase_now == 1 && ew != 1) {
                if (!t_demand_ew)
                    t_demand_ew = now;
            } else if (ew == 1) {
                t_demand_ew = 0;
            }
            if (t_demand_ns && now - t_demand_ns > max_wait)
                max_wait = now - t_demand_ns;
            if (t_demand_ew && now - t_demand_ew > max_wait)
                max_wait = now - t_demand_ew;
        }
        V_CHECK(lamp_bad == 0, "scenario %u: %u ticks with a lamp that is not one-hot", scenario, lamp_bad);
        V_CHECK(conflicts == 0, "scenario %u: %u ticks with no red head (two phases non-red)", scenario, conflicts);
        V_CHECK(green_runs > 20, "scenario %u: only %u green phases in two hours", scenario, green_runs);
        V_CHECK(min_green >= 10000u - 100u, "scenario %u: a green of %u ms (Q1 minimum 10 s)", scenario, min_green);
        V_CHECK(max_green <= 30000u + 100u, "scenario %u: a green of %u ms (Q1 maximum 30 s)", scenario, max_green);
        V_CHECK(max_wait <= 40000u + 100u + 4000u, "scenario %u: a demand waited %llu ms (fairness 40 s + one clearance)", scenario, max_wait);
        V_CHECK(t.conflicts == 0, "scenario %u: model counts %u conflicts", scenario, t.conflicts);
    }
}

int main(void)
{
    v_begin("TRAFFIC");
    ddr_init();
    hw_reset_all();
    v_seed(20261111);
    s_decode();
    s_lamps_safe();
    s_rtl_table();
    s_configure();
    s_controls();
    s_reference_model();
    return v_finish();
}
