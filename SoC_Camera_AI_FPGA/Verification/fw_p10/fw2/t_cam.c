/*
 * t_cam.c - independent test of the camera raw ring driver (Plan F6-05; CR-P0-02; Spec D.7 camera ring
 * 0x2000_0000, 8 MiB, 4 frames of 1280x720 RGB565 = 1,843,200 B; T-04 b ring registers).
 *
 * Device under test: src/eits_p10_camring.c.  Hardware: the camera ring model of fw2v_hw.c, a port of
 * eits_p10_cam_ring_writer.v (reservation of one frame at every VS, free_bytes = RING - (wr - rd), an ACK longer
 * than the bytes in use is ignored, frames are released in order) with
 *   - three writer policies: 0 as built (frame at wr & mask, the fifth frame straddles the end of the ring),
 *                            1 the wrap fixed per Spec D.7 (the gap at the end is skipped and counted as used),
 *                            2 as 1, with the writer releasing the gap itself,
 *   - the camera FIFO (EOF of the last beat, FIFO-empty later), an ACK latency (clock-domain crossing),
 *   - a seqlock hazard: a VS can fall between the two register reads that give {frame_seq, frame_base}.
 * Properties checked (safety and liveness, written from the Spec and the RTL, not from the driver):
 *   S1 a frame is handed out only when all its beats are in DDR (EOF and FIFO empty)
 *   S2 the frame handed out is a real frame of the writer: {seq, base} agree, its bytes have not been released
 *   S3 the bytes of the held frame are never released by an ACK; an ACK never exceeds the bytes in use
 *   S4 the newest complete frame the driver could know is handed out (no starvation, no stale frame)
 *   S5 sequence numbers handed out are strictly increasing
 *   S6 the ring does not leak: after the consumer stops, the bytes in use stay bounded
 *   S7 OVERFLOW is seen, counted and cleared
 *
 * usage: t_cam
 */
#include <stdio.h>
#include <string.h>

#include "eits_p10.h"
#include "eits_p10_camring.h"
#include "fw2v_check.h"
#include "fw2v_ddr.h"
#include "fw2v_hw.h"

typedef struct {
    const char *name;
    int wrap_policy;
    uint32_t period, jitter, active, drain, ack_lat;
    unsigned hold_min, hold_max;        /* cycles the consumer works on a frame */
    unsigned dt_min, dt_max;            /* cycles between polls */
    unsigned frames;                    /* stop when the writer has reserved this many */
    unsigned max_queue;
    unsigned run_before_init;           /* cycles the camera runs before the driver is initialised */
    unsigned consumer;                  /* 0 normal, 1 never consumes (ring fills), 2 starts consuming late */
    int late_ack;                       /* the ACK may take longer than the driver waits: a retry of release() is the contract */
    int soft;                           /* hypothetical hardware (unphysical drain, a read pointer that jumps, an ACK beyond the wait): SOFT-FAIL only */
} Scn;

static EitsP10CamRing R;
static uint32_t g_exp_poll;             /* newest frame the driver could know at the start of the last poll */
static uint32_t g_last_acq;
static int g_have_acq;
static int g_held;
static EitsP10CamFrame g_hf;
static uint64_t g_hold_until;
static unsigned long g_acquired, g_released;
static unsigned g_late_acks, g_wedged;
static int g_trace_budget = 2;

/* newest frame the driver could know to be complete: observed, EOF + drained, bytes not released */
static uint32_t expected_newest(int policy)
{
    uint32_t best = 0;
    for (uint32_t k = 0; k < 6u && k < hw_cam.frame_seq; k++) {
        uint32_t seq = hw_cam.frame_seq - k;
        const HwFrameRec *f = hw_cam_frame(seq);
        if (!f || !f->eof_done || !f->drained || !hw_cam.observed[seq & (HW_CAM_REC - 1u)])
            continue;
        if ((int32_t)(f->lin_start - hw_cam.r_rd) < 0)
            continue;
        if (policy == 0 && f->straddles)
            continue;
        best = seq;
        break;
    }
    return best;
}

static void check_hw_violations(const char *where)
{
    V_CHECK(hw_cam.viol_held_released == 0, "%s: an ACK released the bytes of the held frame (S3)", where);
    V_CHECK(hw_cam.viol_ack_over_used == 0, "%s: an ACK larger than the bytes in use (the RTL ignores it)", where);
    V_CHECK(hw_cam.viol_ack_zero == 0, "%s: an ACK of 0 bytes", where);
}

static void step_poll(const Scn *sc)
{
    uint32_t exp0 = expected_newest(sc->wrap_policy);
    g_exp_poll = exp0;
    uint32_t events = 0xFFFFFFFFu;
    int rc = eits_p10_camring_poll(&R, &events);
    V_CHECK(rc >= 0, "%s: poll rc=%d", sc->name, rc);
    if (rc < 0) {
        /* leave the loop alive: a failed poll is a finding, not a reason to crash the suite */
        return;
    }
    uint32_t newer_than = g_held ? g_hf.seq : (g_have_acq ? g_last_acq : 0u);
    if (exp0 && (int32_t)(exp0 - newer_than) > 0) {
        int ok = eits_p10_camring_pending(&R) >= 1;
        V_CHECK(ok, "%s: frame %u is complete and was seen, but pending()=0 after the poll (S4)", sc->name, exp0);
        if (!ok && getenv("FW2V_CAM_TRACE") && g_trace_budget > 0) {
            g_trace_budget--;
            printf("  held=%d hf.seq=%u last_acq=%u newest hw seq=%u r_rd=%u r_wr=%u now=%llu\n", g_held, g_hf.seq, g_last_acq, hw_cam.frame_seq,
                   hw_cam.r_rd, hw_cam.r_wr, (unsigned long long)hw_now);
            printf("  driver cur.seq=%u valid=%u queued=%u q_n=%u held=%u untracked=%u missed=%u\n", R.cur.seq, R.cur_valid, R.cur_queued, R.q_n,
                   R.held, R.untracked, R.frames_missed);
            for (unsigned i = 0; i < R.q_n; i++)
                printf("   q[%u] seq=%u base=%08x\n", i, R.q[i].seq, R.q[i].base);
            for (uint32_t k = 0; k < 5 && k < hw_cam.frame_seq; k++) {
                const HwFrameRec *f = hw_cam_frame(hw_cam.frame_seq - k);
                if (f)
                    printf("   hw frame %u lin=%u eof=%u drained=%u observed=%u t_start=%llu t_eof=%llu\n", f->seq, f->lin_start, f->eof_done, f->drained,
                           hw_cam.observed[f->seq & 255], (unsigned long long)f->t_start, (unsigned long long)f->t_eof);
            }
            hw_trace_dump(60);
        }
    }
    check_hw_violations(sc->name);
}

static void step_acquire(const Scn *sc)
{
    uint32_t exp0 = g_exp_poll;         /* what the driver could have seen when it polled */
    EitsP10CamFrame f;
    memset(&f, 0xEE, sizeof f);
    int rc = eits_p10_camring_acquire(&R, &f);
    if (rc == EITS_P10_CAM_E_NONE) {
        V_CHECK(exp0 == 0 || (g_have_acq && (int32_t)(exp0 - g_last_acq) <= 0), "%s: acquire says NONE but frame %u is complete (S4)", sc->name, exp0);
        return;
    }
    V_CHECK(rc == EITS_P10_CAM_OK, "%s: acquire rc=%d", sc->name, rc);
    if (rc == EITS_P10_CAM_E_STATE)
        g_wedged++;
    if (rc != EITS_P10_CAM_OK)
        return;
    const HwFrameRec *rec = hw_cam_frame(f.seq);
    V_CHECK(rec != NULL, "%s: acquire returned seq %u that the writer never produced (or long ago)", sc->name, f.seq);
    if (!rec)
        return;
    V_CHECK(rec->base == f.base, "%s: frame %u handed out with base %08x, the writer used %08x (S2)", sc->name, f.seq, f.base, rec->base);
    V_CHECK(rec->eof_done && rec->drained, "%s: frame %u handed out before it is complete: eof=%u drained=%u (S1)", sc->name, f.seq, rec->eof_done, rec->drained);
    V_CHECK((int32_t)(rec->lin_start - hw_cam.r_rd) >= 0, "%s: frame %u handed out after its bytes were released (S2)", sc->name, f.seq);
    V_CHECK(exp0 == 0 || (int32_t)(f.seq - exp0) >= 0, "%s: frame %u handed out although frame %u is newer and complete (S4)", sc->name, f.seq, exp0);
    V_CHECK(!g_have_acq || (int32_t)(f.seq - g_last_acq) > 0, "%s: frame %u handed out after frame %u (S5)", sc->name, f.seq, g_last_acq);
    V_CHECK(!rec->straddles, "%s: frame %u handed out although it crosses the end of the ring (Spec D.7: a frame must not straddle it)", sc->name, f.seq);
    V_CHECK((f.base & 31u) == 0, "%s: frame base %08x is not 32 byte aligned (PRE_SRC needs that)", sc->name, f.base);
    V_CHECK(f.base >= 0x20000000u && f.base + 1843200u <= 0x20800000u + (rec->straddles ? 1843200u : 0u), "%s: frame base %08x outside the ring", sc->name, f.base);
    g_held = 1;
    g_hf = f;
    hw_cam.held_valid = 1;
    hw_cam.held_seq = f.seq;
    g_acquired++;
    g_hold_until = hw_now + sc->hold_min + (sc->hold_max > sc->hold_min ? v_below(sc->hold_max - sc->hold_min + 1u) : 0u);
    check_hw_violations(sc->name);
}

static void step_release(const Scn *sc)
{
    const HwFrameRec *rec = hw_cam_frame(g_hf.seq);
    uint32_t lin = rec ? rec->lin_start : 0;
    hw_cam.held_valid = 0;                      /* the ACK of this very call is legitimate */
    int rc = eits_p10_camring_release(&R);
    if (rc == EITS_P10_CAM_E_ACK && sc->late_ack) {
        /* the documented answer to an ACK that did not take effect in time: the caller waits and tries again */
        g_late_acks++;
        for (unsigned k = 0; k < 4 && rc == EITS_P10_CAM_E_ACK; k++) {
            hw_advance(sc->ack_lat * 2u + 1000u);
            rc = eits_p10_camring_release(&R);
        }
        if (rc == EITS_P10_CAM_E_STATE)
            rc = EITS_P10_CAM_OK;               /* the driver finished the release itself when the ACK showed up */
    }
    V_CHECK(rc == EITS_P10_CAM_OK, "%s: release rc=%d", sc->name, rc);
    g_held = 0;
    g_have_acq = 1;
    g_last_acq = g_hf.seq;
    g_released++;
    if (rc == EITS_P10_CAM_OK && !sc->late_ack) {
        /* everything in front of the oldest frame the driver still knows (queued or in progress) is released: the gap after the
         * released frame goes with it (header: "ACK the held frame (and whatever gap follows it)") */
        uint32_t known = R.q_n ? R.q[0].seq : ((R.cur_valid && !R.cur_queued) ? R.cur.seq : 0u);
        const HwFrameRec *kf = known ? hw_cam_frame(known) : NULL;
        if (kf && (int32_t)(known - g_hf.seq) > 0)
            V_CHECK((int32_t)(hw_cam.r_rd - kf->lin_start) >= 0, "%s: after release(%u) the read pointer %u is still in front of the next frame %u (starts at %u): a gap was left", sc->name,
                    g_hf.seq, hw_cam.r_rd, known, kf->lin_start);
    }
    if (rc == EITS_P10_CAM_OK && rec)
        V_CHECK((int32_t)(hw_cam.r_rd - (lin + hw_cam.frame_bytes)) >= 0 || sc->late_ack, "%s: after release(%u) the read pointer %u has not passed the frame (end %u)", sc->name,
                g_hf.seq, hw_cam.r_rd, lin + hw_cam.frame_bytes);
    check_hw_violations(sc->name);
}

static void run_scn(const Scn *sc)
{
    g_v_soft = sc->soft;
    hw_reset_all();
    hw_seed(0x1234 + sc->period);
    v_seed(0xCAFE0000u + sc->period + (uint32_t)sc->wrap_policy);
    hw_cam.period = sc->period;
    hw_cam.period_jitter = sc->jitter;
    hw_cam.active_cycles = sc->active;
    hw_cam.drain_cycles = sc->drain;
    hw_cam.ack_latency = sc->ack_lat;
    hw_cam.wrap_policy = sc->wrap_policy;
    hw_cam.t_next_vs = hw_now + sc->period / 3u;
    g_held = 0;
    g_have_acq = 0;
    g_last_acq = 0;
    g_acquired = g_released = 0;
    g_late_acks = g_wedged = 0;
    g_exp_poll = 0;
    if (sc->run_before_init)
        hw_advance(sc->run_before_init);
    unsigned reserved_before_init = hw_cam.reserved;
    unsigned dropped_before_init = hw_cam.dropped;
    memset(&R, 0xA5, sizeof R);
    int rc = eits_p10_camring_init(&R, 0x20000000u, sc->max_queue);
    V_CHECK(rc == EITS_P10_CAM_OK, "%s: init rc=%d", sc->name, rc);
    if (rc != EITS_P10_CAM_OK)
        return;
    V_CHECK(hw_cam.reg_ring_base == 0x20000000u, "%s: RING_BASE register %08x", sc->name, hw_cam.reg_ring_base);
    /* the bytes of the frames that finished before the driver started are released at init (or are being released) */
    if (sc->run_before_init) {
        hw_advance(2u * sc->ack_lat + 1000u);
        uint32_t used = hw_cam_used();
        V_CHECK(used <= 2u * hw_cam.frame_bytes + (hw_cam.ring_bytes - hw_cam.frame_bytes * 4u),
                "%s: %u bytes still in use after the init of a driver that tracks nothing (frames before init: %u)", sc->name, used, reserved_before_init);
    }
    uint64_t t_end_guard = hw_now + (uint64_t)sc->period * (sc->frames + 50u) * 2u;
    while (hw_cam.reserved + hw_cam.dropped < sc->frames + reserved_before_init && hw_now < t_end_guard) {
        uint32_t dt = sc->dt_min + (sc->dt_max > sc->dt_min ? v_below(sc->dt_max - sc->dt_min + 1u) : 0u);
        hw_advance(dt);
        if (sc->consumer == 1) {
            step_poll(sc);                      /* polls but never takes a frame: the ring fills and the writer drops frames */
            continue;
        }
        step_poll(sc);
        if (g_held && hw_now >= g_hold_until)
            step_release(sc);
        if (!g_held && eits_p10_camring_pending(&R) > 0)
            step_acquire(sc);
    }
    V_CHECK(hw_now < t_end_guard, "%s: time guard reached", sc->name);
    /* stop the camera, let the last frame finish, consume what is left */
    hw_cam.period = 0;
    hw_cam.t_next_vs = ~0ull;
    hw_advance(sc->period * 2u + sc->active + sc->drain + 1000u);
    step_poll(sc);
    if (g_held)
        step_release(sc);
    step_poll(sc);
    while (eits_p10_camring_pending(&R) > 0 && sc->consumer == 0) {
        step_acquire(sc);
        if (!g_held)
            break;
        step_release(sc);
        step_poll(sc);
    }
    hw_advance(2u * sc->ack_lat + 2000u);
    step_poll(sc);
    check_hw_violations(sc->name);
    if (sc->consumer == 0) {
        V_CHECK(g_acquired > 0, "%s: no frame was ever handed out", sc->name);
        V_CHECK(g_acquired >= (hw_cam.reserved - reserved_before_init) / 8u, "%s: only %lu of %u frames handed out", sc->name, g_acquired,
                hw_cam.reserved - reserved_before_init);
        V_CHECK(R.frames_acquired == g_acquired, "%s: stats frames_acquired=%u, test counted %lu", sc->name, R.frames_acquired, g_acquired);
        V_CHECK(R.frames_released == g_released, "%s: stats frames_released=%u, test counted %lu", sc->name, R.frames_released, g_released);
        /* S6: nothing leaks: only complete frames the driver keeps waiting (max_queue) and a gap are in use */
        uint32_t used = hw_cam_used();
        uint32_t bound = (sc->max_queue ? sc->max_queue : 2u) * hw_cam.frame_bytes + 2u * hw_cam.frame_bytes;
        V_CHECK(used <= bound, "%s: %u bytes in use after the consumer stopped (bound %u): the ring leaks (S6)", sc->name, used, bound);
    } else {
        V_CHECK(g_acquired == 0, "%s: a frame was handed out to a consumer that never asks", sc->name);
    }
    V_CHECK(R.overflow_events <= hw_cam.dropped - dropped_before_init, "%s: %u OVERFLOW events counted for %u frames dropped after the init (the flag of an earlier run was not cleared)", sc->name,
            R.overflow_events, hw_cam.dropped - dropped_before_init);
    if (hw_cam.dropped > dropped_before_init) {
        V_CHECK(R.overflow_events > 0, "%s: the writer dropped %u frames after the init but the driver counted no OVERFLOW (S7)", sc->name,
                hw_cam.dropped - dropped_before_init);
        V_CHECK(!hw_cam.overflow, "%s: OVERFLOW still set after the final poll (S7)", sc->name);
    }
    V_CHECK(hw_bad_slot == 0 && hw_bad_align == 0 && hw_unknown_off == 0, "%s: MMIO bad slot=%u align=%u undecoded=%u", sc->name, hw_bad_slot,
            hw_bad_align, hw_unknown_off);
    V_CHECK(g_wedged == 0, "%s: the driver answered acquire with E_STATE %u times with nothing held (wedged after a failed ACK)", sc->name, g_wedged);
    g_v_soft = 0;
    printf("FW2V-CAMERA: %-34s frames=%u dropped=%u acquired=%lu skipped=%u missed=%u acks=%u overflow=%u retries=%u lateacks=%u\n", sc->name,
           hw_cam.reserved, hw_cam.dropped, g_acquired, R.frames_skipped, R.frames_missed, R.ack_count, R.overflow_events, R.seqlock_retries, g_late_acks);
}

static void s_args(void)
{
    EitsP10CamRing r;
    hw_reset_all();
    V_CHECK(eits_p10_camring_init(NULL, 0x20000000u, 2) == EITS_P10_CAM_E_ARG, "init(NULL)");
    V_CHECK(eits_p10_camring_init(&r, 0x20000010u, 2) == EITS_P10_CAM_E_ARG, "init with a ring base that is not 32 byte aligned");
    V_CHECK(eits_p10_camring_poll(NULL, NULL) == EITS_P10_CAM_E_ARG, "poll(NULL)");
    EitsP10CamFrame f;
    V_CHECK(eits_p10_camring_acquire(NULL, &f) == EITS_P10_CAM_E_ARG, "acquire(NULL)");
    hw_reset_all();
    V_CHECK(eits_p10_camring_init(&r, 0x20000000u, 0) == EITS_P10_CAM_OK, "init(max_queue 0)");
    V_CHECK(r.max_queue == 2, "max_queue 0 means 2, got %u", r.max_queue);
    V_CHECK(eits_p10_camring_release(&r) == EITS_P10_CAM_E_STATE, "release without a held frame");
    V_CHECK(eits_p10_camring_acquire(&r, &f) == EITS_P10_CAM_E_NONE, "acquire from an idle ring (camera stopped)");
    V_CHECK(eits_p10_camring_free_bytes() == 0x800000u, "free_bytes() of an empty ring %u", eits_p10_camring_free_bytes());
    /* RING_BASE register that does not hold what was written */
    hw_reset_all();
    hw_cam.reg_ring_base = 0x20000000u;
    V_CHECK(eits_p10_camring_init(&r, 0x20000000u, 4) == EITS_P10_CAM_OK, "init(max_queue 4)");
    V_CHECK(r.max_queue <= EITS_P10_CAMRING_FRAMES, "max_queue %u above the four frames of the ring", r.max_queue);
}

/* trim: complete frames the driver never saw (no consumer, no poll) sit in front of a frame in progress; the next poll releases
 * them although nothing is held and nothing is tracked - otherwise the ring fills and the camera stops for good */
static void s_probe_trim(void)
{
    EitsP10CamRing r;
    hw_reset_all();
    hw_seed(11);
    hw_cam.period = 20000u;
    hw_cam.active_cycles = 14000u;
    hw_cam.drain_cycles = 300u;
    hw_cam.ack_latency = 300u;
    hw_cam.wrap_policy = 1;
    int rc = eits_p10_camring_init(&r, 0x20000000u, 2);
    V_CHECK(rc == 0, "trim probe: init rc=%d", rc);
    hw_cam.t_next_vs = hw_now + 5000u;
    hw_advance(5000u + 3u * 20000u + 3000u);                    /* frames 1..3 complete, frame 4 started and not finished */
    V_CHECK(hw_cam.frame_seq == 4 && hw_cam.active, "trim probe: setup (seq %u, active %d)", hw_cam.frame_seq, hw_cam.active);
    uint32_t used0 = hw_cam_used();
    uint32_t ev;
    rc = eits_p10_camring_poll(&r, &ev);
    V_CHECK(rc >= 0, "trim probe: poll rc=%d", rc);
    hw_advance(2000u);
    uint32_t used1 = hw_cam_used();
    V_CHECK(used1 <= hw_cam.frame_bytes, "trim probe: %u bytes in use after the poll (before: %u): the complete frames in front of the frame in progress were not released", used1, used0);
}

/* The writer is reset in the middle of a run (the camera clock domain restarts): frame_seq, the pointers and the ring start again.
 * Hypothetical hardware, but an ACK of more bytes than the ring holds must never be sent (the RTL ignores it silently). */
static void s_probe_writer_reset(void)
{
    EitsP10CamRing r;
    EitsP10CamFrame f;
    g_v_soft = 1;
    hw_reset_all();
    hw_seed(13);
    hw_cam.period = 20000u;
    hw_cam.active_cycles = 14000u;
    hw_cam.drain_cycles = 300u;
    hw_cam.ack_latency = 300u;
    hw_cam.wrap_policy = 1;
    hw_cam.t_next_vs = hw_now + 5000u;
    int rc = eits_p10_camring_init(&r, 0x20000000u, 3);
    V_CHECK(rc == 0, "reset probe: init rc=%d", rc);
    for (unsigned i = 0; i < 40; i++) {
        hw_advance(2500);
        eits_p10_camring_poll(&r, NULL);
    }
    rc = eits_p10_camring_acquire(&r, &f);
    V_CHECK(rc == 0, "reset probe: acquire rc=%d", rc);
    hw_cam.held_valid = 1;
    hw_cam.held_seq = f.seq;
    /* writer reset */
    hw_cam.r_wr = hw_cam.r_rd = 0;
    hw_cam.frame_seq = hw_cam.frame_base = 0;
    hw_cam.active = hw_cam.frame_eof = 0;
    hw_cam.fifo_empty = 1;
    hw_cam.ack_n = 0;
    memset(hw_cam.rec, 0, sizeof hw_cam.rec);
    unsigned ok_after = 0, stale = 0;
    hw_cam.held_valid = 0;
    rc = eits_p10_camring_release(&r);                          /* the PRE job of the old frame ends */
    unsigned reinit = 0;
    if (rc == EITS_P10_CAM_E_RING) {                            /* "the registers contradict the bookkeeping": the documented answer is a new init */
        rc = eits_p10_camring_init(&r, 0x20000000u, 3);
        reinit++;
        V_CHECK(rc == 0, "reset probe: re-init rc=%d", rc);
    }
    for (unsigned i = 0; i < 60; i++) {
        hw_advance(2500);
        int pr = eits_p10_camring_poll(&r, NULL);
        if (pr == EITS_P10_CAM_E_RING && reinit < 3) {
            rc = eits_p10_camring_init(&r, 0x20000000u, 3);
            reinit++;
        }
        if (eits_p10_camring_pending(&r) > 0) {
            rc = eits_p10_camring_acquire(&r, &f);
            if (rc == 0) {
                const HwFrameRec *rec = hw_cam_frame(f.seq);
                if (!rec || rec->base != f.base || !rec->drained)
                    stale++;
                else
                    ok_after++;
                hw_cam.held_valid = 1;
                hw_cam.held_seq = f.seq;
                hw_advance(1000);
                hw_cam.held_valid = 0;
                eits_p10_camring_release(&r);
            }
        }
    }
    V_CHECK(stale == 0, "reset probe: %u stale frames (not produced by the restarted writer) were handed out", stale);
    V_CHECK(ok_after > 5, "reset probe: only %u good frames after the writer restarted: the driver did not recover", ok_after);
    V_HARD(hw_cam.viol_ack_over_used == 0, "reset probe: %u ACKs of more bytes than the ring holds were sent", hw_cam.viol_ack_over_used);
    g_v_soft = 0;
}

/* Deterministic reproduction of the late-ACK hazard: an ACK that lands after the driver stopped waiting for it (E_ACK) is
 * followed by a retry that computes the same ACK again from the not yet moved read pointer; when both land, the held frame is
 * released.  Hypothetical hardware (the ACK crosses a clock domain: a stopped camera clock never completes it), so SOFT-FAIL. */
static void s_repro_late_ack(void)
{
    EitsP10CamRing r;
    EitsP10CamFrame f;
    g_v_soft = 1;
    hw_reset_all();
    hw_seed(7);
    hw_cam.period = 20000u;
    hw_cam.active_cycles = 14000u;
    hw_cam.drain_cycles = 300u;
    hw_cam.ack_latency = 300u;
    hw_cam.wrap_policy = 1;
    hw_cam.t_next_vs = hw_now + 6000u;
    int rc = eits_p10_camring_init(&r, 0x20000000u, 4);
    V_CHECK(rc == 0, "repro: init rc=%d", rc);
    for (unsigned i = 0; i < 15; i++) {
        hw_advance(5000);
        eits_p10_camring_poll(&r, NULL);
    }
    hw_cam.ack_latency = 300000u;                       /* longer than the 2000 polls the driver spends on one ACK */
    uint32_t used0 = hw_cam_used();
    int rc1 = eits_p10_camring_acquire(&r, &f);
    int rc2 = eits_p10_camring_acquire(&r, &f);         /* the caller retries at once */
    if (rc2 == EITS_P10_CAM_OK) {
        hw_cam.held_valid = 1;
        hw_cam.held_seq = f.seq;
    }
    hw_advance(1000000u);
    V_CHECK(rc1 == EITS_P10_CAM_E_ACK, "repro: first acquire rc=%d (used %u bytes before)", rc1, used0);
    V_CHECK(hw_cam.viol_held_released == 0 && hw_cam.viol_ack_over_used == 0,
            "late-ACK repro: acquire#1 rc=%d, retry rc=%d (frame %u held), then both ACKs landed: held frame released=%u, ACK over the bytes in use=%u", rc1, rc2,
            rc2 == EITS_P10_CAM_OK ? f.seq : 0u, hw_cam.viol_held_released, hw_cam.viol_ack_over_used);
    g_v_soft = 0;
}

/* Model a newer frame starting while the older frame waits for its last DDR
 * write response. The same test crosses the ordinal wrap on demand. */
static void s_product_oldest(uint32_t previous)
{
    EitsP10CamRing r;
    EitsP10CamFrame frame;
    uint32_t first = previous + 1u;
    uint32_t second = first + 1u;

    hw_reset_all();
    V_CHECK(eits_p10_camring_init(&r, EITS_P10_DDR_CAMERA_BASE, EITS_P10_CAMRING_FRAMES) == 0,
            "product FIFO init");
    if (previous != 0u) {
        r.cur_valid = r.cur_queued = 1u;
        r.cur.seq = previous;
    }
    hw_cam.frame_seq = hw_cam.done_seq = previous;
    hw_cam.period = 10000u;
    hw_cam.active_cycles = 9000u;
    hw_cam.drain_cycles = 4000u;
    hw_cam.t_next_vs = 1000u;
    hw_set_now(2000u);
    V_CHECK(eits_p10_camring_poll(&r, NULL) == 0 && r.cur_valid && r.cur.seq == first,
            "observed first reservation (including ordinal zero) %u", first);
    hw_set_now(12000u);
    V_CHECK(eits_p10_camring_poll(&r, NULL) == 1 && eits_p10_camring_pending(&r) == 1 &&
            hw_cam.done_seq == previous && !hw_cam_frame(first)->drained,
            "newer reservation does not complete frame %u in DDR", first);
    uint32_t rd = hw_cam.r_rd;
    V_CHECK(eits_p10_camring_acquire_oldest(&r, &frame) == EITS_P10_CAM_E_NONE &&
            !r.held && eits_p10_camring_pending(&r) == 1 && hw_cam.r_rd == rd,
            "product attempt before DONE_SEQ leaves frame %u queued and bytes owned", first);
    hw_set_now(26000u);
    V_CHECK(eits_p10_camring_poll(&r, NULL) == 1 && eits_p10_camring_pending(&r) == 2 &&
            hw_cam.done_seq == second && hw_cam_frame(first)->drained && hw_cam_frame(second)->drained,
            "two queued frames now fully written (front %u, newest complete %u)", first, second);
    V_CHECK(eits_p10_camring_acquire_oldest(&r, &frame) == EITS_P10_CAM_OK && frame.seq == first,
            "oldest completed frame %u first even when DONE_SEQ is %u", first, second);
    V_CHECK(eits_p10_camring_release(&r) == EITS_P10_CAM_OK, "release oldest frame %u", first);
    V_CHECK(eits_p10_camring_acquire_oldest(&r, &frame) == EITS_P10_CAM_OK && frame.seq == second &&
            r.frames_skipped == 0u, "next frame %u preserved", second);
    V_CHECK(eits_p10_camring_release(&r) == EITS_P10_CAM_OK && hw_unknown_off == 0,
            "release next frame %u without invalid register accesses", second);
    printf("FW2V-CAMERA: product FIFO previous=%u first=%u second=%u early-wait and FIFO-order checked\n",
           previous, first, second);
}

int main(int argc, char **argv)
{
    v_begin("CAMERA");
    ddr_init();
    s_args();
    const uint32_t P = 20000u;
    const Scn scn[] = {
        /* name                       wrap period jitter  active    drain  ack   hold_min hold_max dt_min dt_max frames mq  pre consumer late */
        { "policy1 fast consumer",       1, P, 0,      P * 70 / 100, 300, 300,    100,    2000,    200,   2500,   400, 2,  0, 0, 0, 0 },
        { "policy1 slow consumer",       1, P, 0,      P * 70 / 100, 300, 300,    P,      3 * P,   500,   4000,   300, 2,  0, 0, 0, 0 },
        { "policy1 jitter + sparse polls", 1, P, 3000, P * 60 / 100, 900, 1500,   500,    P,       2000,  3 * P,  300, 3,  0, 0, 0, 0 },
        { "policy1 polls every frame+",  1, P, 500,    P * 80 / 100, 200, 100,    0,      300,     P / 2, 2 * P,  300, 2,  0, 0, 0, 0 },
        { "policy0 as built (straddle)", 0, P, 0,      P * 70 / 100, 300, 300,    100,    3000,    200,   2500,   400, 2,  0, 0, 0, 0 },
        { "policy0 slow consumer",       0, P, 1000,   P * 70 / 100, 300, 300,    P / 2,  2 * P,   300,   3000,   300, 3,  0, 0, 0, 0 },
        { "policy2 gap by the writer",   2, P, 0,      P * 70 / 100, 300, 300,    100,    4000,    200,   2500,   400, 2,  0, 0, 0, 1 },
        { "policy2 slow consumer",       2, P, 2000,   P * 50 / 100, 600, 800,    P,      2 * P,   400,   5000,   300, 4,  0, 0, 0, 1 },
        { "policy1 camera runs before init", 1, P, 0,  P * 70 / 100, 300, 300,    100,    2000,    200,   2500,   200, 2,  P * 7 + P / 2, 0, 0, 0 },
        { "policy2 camera runs before init", 2, P, 500, P * 70 / 100, 300, 300,   100,    2000,    200,   2500,   200, 2,  P * 9 + 777, 0, 0, 1 },
        { "policy0 camera runs before init", 0, P, 0,  P * 70 / 100, 300, 300,    100,    2000,    200,   2500,   200, 2,  P * 11 + 5, 0, 0, 0 },
        { "policy1 consumer never asks",  1, P, 0,     P * 70 / 100, 300, 300,    100,    2000,    200,   2500,   60, 2,  0, 1, 0, 0 },
        { "policy1 long ACK latency",    1, P, 0,      P * 70 / 100, 300, 20000,  100,    3000,    300,   3000,   200, 2,  0, 0, 0, 0 },
        { "policy1 slow drain (FIFO full)", 1, P, 0,   P * 90 / 100, 15000, 300,  100,    3000,    200,   3000,   200, 2,  0, 0, 0, 1 },
        { "policy1 max_queue 4",         1, P, 0,      P * 70 / 100, 300, 300,    P / 2,  P * 3,   300,   3000,   200, 4,  0, 0, 0, 0 },
        { "policy1 late ACK (retry release)", 1, P, 0, P * 70 / 100, 300, 400000, 100, 3000,   300,   3000,   60, 2,  0, 0, 1, 1 },
        { "policy1 fast polls, slow FIFO", 1, P, 0,   P * 70 / 100, 1500, 300,   100,    2000,    20,    150,    300, 2,  0, 0, 0, 0 },
        { "policy1 max_queue 1",         1, P, 0,      P * 70 / 100, 300, 300,    100,    3000,    200,   2500,   200, 1,  0, 0, 0, 0 },
    };
    for (unsigned i = 0; i < sizeof scn / sizeof scn[0]; i++) {
        if (argc > 1 && !strstr(scn[i].name, argv[1]))
            continue;
        run_scn(&scn[i]);
    }
    if (argc <= 1 || strstr("late-ack repro", argv[1]))
        s_repro_late_ack();
    if (argc <= 1 || strstr("trim probe", argv[1]))
        s_probe_trim();
    if (argc <= 1 || strstr("writer reset", argv[1]))
        s_probe_writer_reset();
    if (argc <= 1 || strstr("product oldest", argv[1])) {
        s_product_oldest(0u);
        s_product_oldest(UINT32_MAX - 1u);
        s_product_oldest(UINT32_MAX);
    }
    return v_finish();
}
