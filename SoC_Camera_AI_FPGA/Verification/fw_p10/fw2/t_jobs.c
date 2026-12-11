/*
 * t_jobs.c - independent test of the job model of the P10 firmware (Plan F6-06; CR-P0-07, CR-P0-10;
 * Spec D.3 JOB_DESC / WROW_BASE / WPARAM_BASE / JOB_SUBMIT, D.10 job model, D.11 scoreboard).
 *
 * Device under test: src/eits_p10_jobs.c (with the P10 engine driver of src/eits_engine.c).
 * Hardware: the register-level model of fw2v_hw.c (engine, scoreboard, HOST window).
 * Expected values: the Spec D.3 table (hard-coded below) cross-checked against an own parse of the
 * bundle header, and the node chains of the real descriptor table (own bit slicing of Spec D.1).
 *
 * usage: t_jobs <program.bundle> [--negctl N]
 */
#include <stdio.h>
#include <string.h>

#include "eits_engine.h"
#include "eits_p10.h"
#include "eits_p10_jobs.h"
#include "eits_p10_mem.h"
#include "eits_program.h"
#include "fw2v_check.h"
#include "fw2v_ddr.h"
#include "fw2v_hw.h"

static uint8_t *g_bundle;
static size_t g_bundle_n;
static EitsP10Program g_prog;

typedef struct {
    unsigned start, wrow, wparam, chain;
} ExpModel;
/* Spec v2.4 D.3 (WROW_BASE / WPARAM_BASE examples) and Table "Bang model" of D.10 */
static const ExpModel EXP[4] = {
    { 0, 0, 0x5FA00u, 47 },
    { 47, 1018, 0x67140u, 13 },
    { 60, 1198, 0x694B0u, 12 },
    { 72, 1347, 0x6B3A0u, 12 },
};

static uint32_t bits_of(const uint8_t *row, unsigned hi, unsigned lo)
{
    uint32_t v = 0;
    for (unsigned b = hi + 1u; b-- > lo;)
        v = (v << 1) | (uint32_t)((row[b >> 3] >> (b & 7u)) & 1u);
    return v;
}

static const uint8_t *desc_row(unsigned n)
{
    return g_bundle + 512u + 16u * n;
}

static void fresh_engine(int enable)
{
    hw_reset_all();
    hw_eng_load_tables(g_bundle + 512u, g_bundle + 1856u);
    hw_eng.ctrl_enable = enable ? 1u : 0u;
}

static unsigned chain_nodes(unsigned start, unsigned *nodes)
{
    unsigned n = 0, cur = start;
    while (cur != 0xFFu && n < 84) {
        nodes[n++] = cur;
        cur = bits_of(desc_row(cur), 15, 8);
    }
    return n;
}

/* the writes of the log before the last JOB_SUBMIT: the register file must hold the job when it is submitted */
static void check_write_order(unsigned model, uint16_t frame, uint32_t code)
{
    int last_submit = -1;
    int w_row = -1, w_par = -1, w_desc = -1;
    for (unsigned i = 0; i < hw_log_n; i++) {
        if (hw_log[i].wr && hw_log[i].off == 0x014u)
            last_submit = (int)i;
    }
    V_CHECK(last_submit >= 0, "no JOB_SUBMIT write logged");
    if (last_submit < 0)
        return;
    V_CHECK(hw_log[last_submit].val == code, "JOB_SUBMIT value %08x, code %08x", hw_log[last_submit].val, code);
    for (int i = 0; i < last_submit; i++) {
        if (hw_log[i].wr && hw_log[i].off == 0x090u)
            w_row = i;
        if (hw_log[i].wr && hw_log[i].off == 0x094u)
            w_par = i;
        if (hw_log[i].wr && hw_log[i].off == 0x010u)
            w_desc = i;
    }
    V_CHECK(w_row >= 0 && w_par >= 0 && w_desc >= 0, "WROW/WPARAM/JOB_DESC not all written before JOB_SUBMIT (%d %d %d)",
            w_row, w_par, w_desc);
    if (w_row >= 0)
        V_CHECK(hw_log[w_row].val == EXP[model].wrow, "WROW_BASE written %u, expected %u", hw_log[w_row].val, EXP[model].wrow);
    if (w_par >= 0)
        V_CHECK(hw_log[w_par].val == EXP[model].wparam, "WPARAM_BASE written %x, expected %x", hw_log[w_par].val,
                EXP[model].wparam);
    if (w_desc >= 0)
        V_CHECK(hw_log[w_desc].val == (((uint32_t)frame << 16) | (model << 8) | EXP[model].start),
                "JOB_DESC written %08x, expected %08x", hw_log[w_desc].val,
                ((uint32_t)frame << 16) | (model << 8) | EXP[model].start);
    /* no further write of the three registers or a second JOB_SUBMIT between the submit and the end of the log */
    for (unsigned i = (unsigned)last_submit + 1u; i < hw_log_n; i++) {
        if (hw_log[i].wr)
            V_CHECK(hw_log[i].off != 0x090u && hw_log[i].off != 0x094u && hw_log[i].off != 0x010u && hw_log[i].off != 0x014u,
                    "write to %03x after the JOB_SUBMIT", hw_log[i].off);
    }
}

static void check_latched(unsigned model, uint16_t frame)
{
    V_CHECK(hw_eng.lat_job_desc == (((uint32_t)frame << 16) | (model << 8) | EXP[model].start),
            "engine latched JOB_DESC %08x, expected %08x", hw_eng.lat_job_desc,
            ((uint32_t)frame << 16) | (model << 8) | EXP[model].start);
    V_CHECK(hw_eng.lat_wrow == EXP[model].wrow, "engine latched WROW_BASE %u, expected %u", hw_eng.lat_wrow, EXP[model].wrow);
    V_CHECK(hw_eng.lat_wparam == EXP[model].wparam, "engine latched WPARAM_BASE %x, expected %x", hw_eng.lat_wparam,
            EXP[model].wparam);
}

/* ------------------------------------------------------------------------------------ scenarios -- */
static void s_inputs(void)
{
    /* the test's own parse of the bundle against the Spec D.3 / D.10 numbers */
    for (unsigned m = 0; m < 4; m++) {
        const uint8_t *e = g_bundle + 0x11Cu + 32u * m;
        unsigned node_first = v_rd32le(e), node_count = v_rd32le(e + 4), weight_offset = v_rd32le(e + 8);
        unsigned param_offset = v_rd32le(e + 16);
        V_CHECK(node_first == EXP[m].start, "model %u node_first %u != Spec %u", m, node_first, EXP[m].start);
        V_CHECK(node_count == EXP[m].chain, "model %u node_count %u != Spec %u", m, node_count, EXP[m].chain);
        V_CHECK(weight_offset % 192u == 0 && weight_offset / 192u == EXP[m].wrow, "model %u weight row base %u != Spec %u", m,
                weight_offset / 192u, EXP[m].wrow);
        V_CHECK(0x5FA00u + param_offset == EXP[m].wparam, "model %u WPARAM_BASE %x != Spec %x", m, 0x5FA00u + param_offset,
                EXP[m].wparam);
        unsigned nodes[84];
        unsigned n = chain_nodes(EXP[m].start, nodes);
        V_CHECK(n == EXP[m].chain, "model %u chain length from descriptors %u != %u", m, n, EXP[m].chain);
    }
    /* the firmware's view of the same table */
    for (unsigned m = 0; m < 4; m++) {
        EitsP10JobRegs r;
        int rc = eits_p10_program_job_regs(&g_prog, m, 0x1234u, &r);
        V_CHECK(rc == 0, "program_job_regs(%u) rc=%d", m, rc);
        V_CHECK(r.job_desc == (0x12340000u | (m << 8) | EXP[m].start), "program_job_regs(%u) job_desc %08x", m, r.job_desc);
        V_CHECK(r.wrow_base == EXP[m].wrow, "program_job_regs(%u) wrow %u", m, r.wrow_base);
        V_CHECK(r.wparam_base == EXP[m].wparam, "program_job_regs(%u) wparam %x", m, r.wparam_base);
    }
}

static void s_all_models(void)
{
    static const uint16_t frames[] = { 0u, 1u, 0x1234u, 0x8000u, 0xFFFFu };
    EitsP10JobCtx ctx;
    fresh_engine(0);
    eits_p10_jobs_init(&ctx);
    unsigned jobs_ok = 0;
    uint32_t seen_codes[64];
    unsigned nseen = 0;
    for (unsigned round = 0; round < 3; round++) {
        for (unsigned m = 0; m < 4; m++) {
            uint16_t frame = frames[(round * 4u + m) % 5u];
            EitsP10JobResult res;
            memset(&res, 0xA5, sizeof res);
            hw_log_clear();
            unsigned accepted0 = hw_eng.submits_accepted;
            unsigned resets0 = hw_eng.resets;
            int rc = eits_p10_job_run(&ctx, &g_prog, m, frame, 2000000u, &res);
            V_CHECK(rc == EITS_OK, "job_run(model %u, frame %04x) rc=%d", m, frame, rc);
            V_CHECK(res.rc == rc, "res.rc=%d != rc=%d", res.rc, rc);
            V_CHECK(hw_eng.submits_accepted == accepted0 + 1u, "submits accepted by the engine: %u", hw_eng.submits_accepted - accepted0);
            check_latched(m, frame);
            check_write_order(m, frame, hw_eng.lat_id);
            V_CHECK(hw_eng.lat_id != 0, "JOB_SUBMIT code 0");
            V_CHECK(res.job_code == hw_eng.lat_id, "res.job_code %08x != engine id %08x", res.job_code, hw_eng.lat_id);
            V_CHECK(res.done_id == hw_eng.lat_id, "res.done_id %08x != code %08x", res.done_id, hw_eng.lat_id);
            V_CHECK(res.job_desc == hw_eng.lat_job_desc && res.wrow_base == hw_eng.lat_wrow &&
                        res.wparam_base == hw_eng.lat_wparam,
                    "readback regs of the result differ from the latched ones");
            unsigned nodes[84];
            unsigned n = chain_nodes(EXP[m].start, nodes);
            for (unsigned i = 0; i < n; i++)
                V_CHECK(hw_eng_node_done(nodes[i]), "node %u of model %u not done", nodes[i], m);
            V_CHECK(res.nodes_done == n, "nodes_done %u != chain %u", res.nodes_done, n);
            V_CHECK(res.cycles > 0 && res.cycles == hw_eng.job_done_cycles, "res.cycles %u vs CYCLES %u", res.cycles,
                    hw_eng.job_done_cycles);
            V_CHECK(hw_eng.state == ENG_DONE, "engine state %d after DONE", hw_eng.state);
            /* the engine starts disabled: one SOFT_RESET/enable before the very first job is fine, none afterwards
             * (a reset would clear the scoreboard of the other models, Spec D.11) */
            V_CHECK(hw_eng.resets == resets0 || (round == 0 && m == 0), "SOFT_RESET issued before job %u of round %u", m, round);
            jobs_ok++;
            for (unsigned k = 0; k < nseen; k++)
                V_CHECK(seen_codes[k] != hw_eng.lat_id, "JOB_SUBMIT code %08x reused", hw_eng.lat_id);
            if (nseen < 64)
                seen_codes[nseen++] = hw_eng.lat_id;
            V_CHECK(hw_eng.irq_status & 1u, "IRQ_STATUS.JOB_DONE not set");
        }
    }
    V_CHECK(ctx.jobs == jobs_ok, "ctx.jobs %u != %u", ctx.jobs, jobs_ok);
    V_CHECK(ctx.faults == 0 && ctx.timeouts == 0 && ctx.resets <= 1, "ctx counters faults=%u timeouts=%u resets=%u", ctx.faults,
            ctx.timeouts, ctx.resets);
    /* D.11: after all four models every one of the 84 done bits is set (bits of nodes outside a chain survive) */
    V_CHECK(hw_eng_done_count() == 84, "done bits after four models: %u", hw_eng_done_count());
    V_CHECK(hw_bad_slot == 0 && hw_bad_align == 0, "bad MMIO accesses: slot=%u align=%u", hw_bad_slot, hw_bad_align);
    V_CHECK(hw_unknown_off == 0, "accesses to undecoded ENGINE offsets: %u", hw_unknown_off);
    V_CHECK((hw_eng.job_desc & 0xFC00u) == 0, "JOB_DESC reserved bits [15:10] not 0 (%08x)", hw_eng.job_desc);
}

static void s_enable_and_fault_state(void)
{
    EitsP10JobCtx ctx;
    EitsP10JobResult res;
    /* ENABLE = 0 (reset state): a submit would be dropped silently, the driver must enable the engine first */
    fresh_engine(0);
    eits_p10_jobs_init(&ctx);
    int rc = eits_p10_job_run(&ctx, &g_prog, 1, 7u, 2000000u, &res);
    V_CHECK(rc == EITS_OK, "ENABLE=0 start: rc=%d", rc);
    V_CHECK(hw_eng.submits_ignored_disabled == 0, "a submit was written while ENABLE = 0");
    V_CHECK(hw_eng.ctrl_enable == 1, "engine not enabled");
    check_latched(1, 7u);

    /* a latched FAULT state ignores JOB_SUBMIT until SOFT_RESET (Spec D.3): the helper has to reset first */
    fresh_engine(1);
    hw_eng.state = ENG_FAULT;
    hw_eng.fault_info = 0x09u;
    hw_eng.irq_status = 2u;
    eits_p10_jobs_init(&ctx);
    rc = eits_p10_job_run(&ctx, &g_prog, 2, 0x55AAu, 2000000u, &res);
    V_CHECK(rc == EITS_OK, "job after a latched FAULT: rc=%d", rc);
    V_CHECK(hw_eng.submits_ignored_fault == 0, "JOB_SUBMIT written while the FAULT state was latched");
    V_CHECK(hw_eng.resets >= 1, "no SOFT_RESET before the job");
    check_latched(2, 0x55AAu);

    /* stale IRQ_STATUS latches must not make a new job look finished */
    fresh_engine(1);
    hw_eng.irq_status = 3u;
    hw_eng.node_cycles = 40000u;
    eits_p10_jobs_init(&ctx);
    rc = eits_p10_job_start(&ctx, &g_prog, 3, 9u, &res);
    V_CHECK(rc == EITS_OK, "start with stale IRQ latches: rc=%d", rc);
    rc = eits_p10_job_wait(2000000u, &res);
    V_CHECK(rc == EITS_OK, "wait rc=%d", rc);
    V_CHECK(hw_eng.state == ENG_DONE, "wait returned before the job ended (state %d)", hw_eng.state);
    rc = eits_p10_job_collect(&ctx, &g_prog, 3, rc, &res);
    V_CHECK(rc == EITS_OK, "collect rc=%d", rc);
}

static void s_busy_engine(void)
{
    EitsP10JobCtx ctx;
    EitsP10JobResult res;
    fresh_engine(1);
    hw_eng.node_cycles = 100000u;
    eits_p10_jobs_init(&ctx);
    int rc = eits_p10_job_start(&ctx, &g_prog, 0, 1u, &res);
    V_CHECK(rc == EITS_OK, "first start rc=%d", rc);
    unsigned acc = hw_eng.submits_accepted, busyf = hw_eng.submits_busy_fault;
    uint32_t lat_wrow = hw_eng.lat_wrow;
    rc = eits_p10_job_start(&ctx, &g_prog, 1, 2u, &res);
    V_CHECK(rc == EITS_E_BUSY, "start on a busy engine: rc=%d, want EITS_E_BUSY (%d)", rc, EITS_E_BUSY);
    V_CHECK(hw_eng.submits_accepted == acc && hw_eng.submits_busy_fault == busyf, "a submit reached the busy engine");
    V_CHECK(hw_eng.state == ENG_RUN, "the running job was disturbed (state %d)", hw_eng.state);
    V_CHECK(hw_eng.lat_wrow == lat_wrow, "latched context of the running job changed");
    rc = eits_p10_job_wait(100000000u, &res);
    V_CHECK(rc == EITS_OK, "the first job did not finish: rc=%d", rc);
}

static void s_engine_fault(void)
{
    EitsP10JobCtx ctx;
    EitsP10JobResult res;
    static const struct {
        unsigned model;
        int node;
        unsigned cause;
    } cases[] = { { 0, 20, 0x09 }, { 0, 0, 0x04 }, { 1, 50, 0x08 }, { 2, 61, 0x0A }, { 3, 83, 0x07 } };
    for (unsigned c = 0; c < sizeof cases / sizeof cases[0]; c++) {
        fresh_engine(1);
        hw_eng.fault_node = cases[c].node;
        hw_eng.fault_cause = (uint8_t)cases[c].cause;
        eits_p10_jobs_init(&ctx);
        int rc = eits_p10_job_run(&ctx, &g_prog, cases[c].model, 0x0101u, 2000000u, &res);
        V_CHECK(rc == EITS_E_FAULT, "case %u: job with a fault at node %d: rc=%d", c, cases[c].node, rc);
        V_CHECK((res.fault_info & 0xFFu) == cases[c].cause, "case %u: FAULT_INFO cause %02x, want %02x", c, res.fault_info & 0xFFu,
                cases[c].cause);
        V_CHECK(((res.fault_info >> 10) & 7u) == ((unsigned)cases[c].node & 7u), "case %u: FAULT_INFO slot %u", c,
                (res.fault_info >> 10) & 7u);
        V_CHECK(res.reset_issued == 1, "case %u: no SOFT_RESET after the fault", c);
        V_CHECK(hw_eng.state == ENG_IDLE, "case %u: engine state %d after the recovery", c, hw_eng.state);
        V_CHECK(hw_eng.ctrl_enable == 1, "case %u: engine not re-enabled after the reset", c);
        V_CHECK(ctx.faults == 1 && ctx.jobs == 0, "case %u: ctx faults=%u jobs=%u", c, ctx.faults, ctx.jobs);
        V_CHECK(ctx.last_fault_info == res.fault_info, "case %u: ctx.last_fault_info %x vs %x", c, ctx.last_fault_info,
                res.fault_info);
        V_CHECK(hw_eng.lat_job_desc == (0x01010000u | (cases[c].model << 8) | EXP[cases[c].model].start),
                "case %u: latched JOB_DESC %08x", c, hw_eng.lat_job_desc);
        /* the engine takes the next job */
        hw_eng.fault_node = -1;
        rc = eits_p10_job_run(&ctx, &g_prog, cases[c].model, 0x0102u, 2000000u, &res);
        V_CHECK(rc == EITS_OK, "case %u: job after the recovery rc=%d", c, rc);
        V_CHECK(ctx.faults == 1 && ctx.jobs == 1, "case %u: ctx faults=%u jobs=%u after recovery", c, ctx.faults, ctx.jobs);
    }
}

static void s_timeout(void)
{
    EitsP10JobCtx ctx;
    EitsP10JobResult res;
    fresh_engine(1);
    hw_eng.hang_node = 5;
    eits_p10_jobs_init(&ctx);
    uint32_t t0 = (uint32_t)hw_now;
    int rc = eits_p10_job_run(&ctx, &g_prog, 0, 3u, 400000u, &res);
    uint32_t spent = (uint32_t)hw_now - t0;
    V_CHECK(rc == EITS_E_TIMEOUT, "hung job: rc=%d, want EITS_E_TIMEOUT (%d)", rc, EITS_E_TIMEOUT);
    V_CHECK(res.reset_issued == 1 && hw_eng.resets >= 1, "no SOFT_RESET after the time-out");
    V_CHECK(hw_eng.state == ENG_IDLE, "engine state %d after the abort", hw_eng.state);
    V_CHECK(ctx.timeouts == 1, "ctx.timeouts=%u", ctx.timeouts);
    V_CHECK(spent >= 400000u, "gave up after %u cycles, before the time-out of 400000", spent);
    V_CHECK(spent < 400000u * 8u, "gave up after %u cycles: far beyond the time-out", spent);
    hw_eng.hang_node = -1;
    rc = eits_p10_job_run(&ctx, &g_prog, 0, 4u, 2000000u, &res);
    V_CHECK(rc == EITS_OK, "job after a time-out: rc=%d", rc);

    /* a submit that vanishes (engine never starts): time-out, not a hang and not a success */
    fresh_engine(1);
    hw_eng.swallow_submits = 1;
    eits_p10_jobs_init(&ctx);
    rc = eits_p10_job_run(&ctx, &g_prog, 2, 3u, 400000u, &res);
    V_CHECK(rc == EITS_E_TIMEOUT, "swallowed submit: rc=%d", rc);
}

static void s_done_checks(void)
{
    EitsP10JobCtx ctx;
    EitsP10JobResult res;
    /* DONE with a JOB_DONE_ID that is not this job's code */
    fresh_engine(1);
    hw_eng.wrong_done_id = 1;
    eits_p10_jobs_init(&ctx);
    int rc = eits_p10_job_run(&ctx, &g_prog, 1, 3u, 2000000u, &res);
    V_CHECK(rc == EITS_P10_JOB_E_ID, "wrong JOB_DONE_ID: rc=%d, want %d", rc, EITS_P10_JOB_E_ID);
    V_CHECK(ctx.jobs == 0, "a job with a wrong JOB_DONE_ID was counted as good");
    /* DONE but one node of the chain is not done on the scoreboard */
    fresh_engine(1);
    hw_eng.drop_done_node = 59;           /* the last node of the helmet chain: nobody depends on it */
    eits_p10_jobs_init(&ctx);
    rc = eits_p10_job_run(&ctx, &g_prog, 1, 3u, 2000000u, &res);
    V_CHECK(rc == EITS_P10_JOB_E_CHAIN, "incomplete chain: rc=%d, want %d", rc, EITS_P10_JOB_E_CHAIN);
    V_CHECK(res.nodes_done == 12, "nodes_done %u of 13 for the incomplete chain", res.nodes_done);
    V_CHECK(ctx.jobs == 0, "a job with an incomplete chain was counted as good");
}

static void s_readback(void)
{
    EitsP10JobCtx ctx;
    EitsP10JobResult res;
    static const unsigned offs[3] = { 0x010u, 0x090u, 0x094u };
    for (unsigned i = 0; i < 3; i++) {
        fresh_engine(1);
        hw_eng.rb_flip_off = (int)offs[i];
        hw_eng.rb_flip_mask = 0x1u;
        eits_p10_jobs_init(&ctx);
        int rc = eits_p10_job_start(&ctx, &g_prog, 1, 0x4321u, &res);
        V_CHECK(rc == EITS_P10_JOB_E_REGS, "readback of %03x corrupted: rc=%d, want %d", offs[i], rc, EITS_P10_JOB_E_REGS);
        V_CHECK(hw_eng.submits_accepted == 0 && hw_eng.state != ENG_RUN, "a job was submitted with registers that did not read back");
    }
}

static void s_code_and_clock(void)
{
    EitsP10JobCtx ctx;
    EitsP10JobResult res;
    /* the submit code runs through the 32-bit wrap and never becomes 0 */
    fresh_engine(1);
    eits_p10_jobs_init(&ctx);
    ctx.next_code = 0xFFFFFFFDu;
    uint32_t prev = 0;
    for (unsigned i = 0; i < 6; i++) {
        int rc = eits_p10_job_run(&ctx, &g_prog, i & 3u, (uint16_t)i, 2000000u, &res);
        V_CHECK(rc == EITS_OK, "job %u across the code wrap rc=%d", i, rc);
        V_CHECK(hw_eng.lat_id != 0, "JOB_SUBMIT code 0 at job %u", i);
        V_CHECK(hw_eng.lat_id != prev, "same code twice in a row (%08x)", prev);
        prev = hw_eng.lat_id;
    }
    V_CHECK(hw_eng.submits_ignored_code0 == 0, "a JOB_SUBMIT of 0 was written");
    /* mcycle wraps in the middle of the job */
    fresh_engine(1);
    hw_set_now(0xFFFFF000ull);
    hw_eng.node_cycles = 400u;
    eits_p10_jobs_init(&ctx);
    int rc = eits_p10_job_run(&ctx, &g_prog, 0, 1u, 2000000u, &res);
    V_CHECK(rc == EITS_OK, "job across the mcycle wrap rc=%d", rc);
    V_CHECK((uint32_t)hw_now < 0x01000000u, "mcycle did not wrap in this scenario (now=%08x)", (uint32_t)hw_now);
    /* and a hung job still times out right across the wrap */
    fresh_engine(1);
    hw_set_now(0xFFFFFF00ull);
    hw_eng.hang_node = 3;
    eits_p10_jobs_init(&ctx);
    rc = eits_p10_job_run(&ctx, &g_prog, 0, 1u, 100000u, &res);
    V_CHECK(rc == EITS_E_TIMEOUT, "hung job across the mcycle wrap: rc=%d", rc);
}

/* poll IRQ_STATUS for the DONE / FAULT latch like an interrupt handler would be woken; bounded, a dead engine must not hang the suite */
static void wait_irq_bits(void)
{
    for (unsigned i = 0; i < 200000u; i++)
        if (eits_rd(EITS_ENG_IRQ_STATUS) & 3u)
            return;
}

static void s_split_flow(void)
{
    EitsP10JobCtx ctx;
    EitsP10JobResult res;
    /* interrupt-style use: start, an own wait, collect(wait_rc) */
    fresh_engine(1);
    hw_eng.node_cycles = 2000u;
    eits_p10_jobs_init(&ctx);
    int rc = eits_p10_job_start(&ctx, &g_prog, 2, 0x0A0Bu, &res);
    V_CHECK(rc == EITS_OK, "start rc=%d", rc);
    wait_irq_bits();
    rc = eits_p10_job_collect(&ctx, &g_prog, 2, EITS_OK, &res);
    V_CHECK(rc == EITS_OK, "collect(OK) rc=%d", rc);
    V_CHECK(res.nodes_done == 12, "nodes_done=%u", res.nodes_done);
    /* collect without a started job */
    rc = eits_p10_job_collect(&ctx, &g_prog, 2, EITS_OK, &res);
    V_CHECK(rc == EITS_P10_JOB_E_STATE, "collect without a job: rc=%d, want %d", rc, EITS_P10_JOB_E_STATE);
    /* collect with the FAULT verdict of an interrupt handler */
    fresh_engine(1);
    hw_eng.fault_node = 61;
    eits_p10_jobs_init(&ctx);
    rc = eits_p10_job_start(&ctx, &g_prog, 2, 5u, &res);
    V_CHECK(rc == EITS_OK, "start rc=%d", rc);
    wait_irq_bits();
    rc = eits_p10_job_collect(&ctx, &g_prog, 2, EITS_E_FAULT, &res);
    V_CHECK(rc == EITS_E_FAULT, "collect(FAULT) rc=%d", rc);
    V_CHECK(res.reset_issued && hw_eng.state == ENG_IDLE, "no recovery after the fault verdict");
    V_CHECK(((res.fault_info >> 8) & 3u) == 0u, "FAULT_INFO source %u", (res.fault_info >> 8) & 3u);
    /* collect with the TIMEOUT verdict of a software timer while the job hangs */
    fresh_engine(1);
    hw_eng.hang_node = 62;
    eits_p10_jobs_init(&ctx);
    rc = eits_p10_job_start(&ctx, &g_prog, 2, 5u, &res);
    V_CHECK(rc == EITS_OK, "start rc=%d", rc);
    hw_advance(100000u);
    rc = eits_p10_job_collect(&ctx, &g_prog, 2, EITS_E_TIMEOUT, &res);
    V_CHECK(rc == EITS_E_TIMEOUT, "collect(TIMEOUT) rc=%d", rc);
    V_CHECK(hw_eng.state == ENG_IDLE && ctx.timeouts == 1, "no abort after the timeout verdict (state %d, timeouts %u)", hw_eng.state,
            ctx.timeouts);
}

static void s_reset_stuck_and_args(void)
{
    EitsP10JobCtx ctx;
    EitsP10JobResult res;
    fresh_engine(1);
    hw_eng.fault_node = 3;
    hw_eng.reset_stuck = 1;
    eits_p10_jobs_init(&ctx);
    int rc = eits_p10_job_run(&ctx, &g_prog, 0, 1u, 2000000u, &res);
    V_CHECK(rc == EITS_P10_JOB_E_RESET, "SOFT_RESET without effect: rc=%d, want %d", rc, EITS_P10_JOB_E_RESET);

    fresh_engine(1);
    eits_p10_jobs_init(&ctx);
    V_CHECK(eits_p10_job_run(NULL, &g_prog, 0, 1u, 1000u, &res) == EITS_E_ARG, "NULL ctx");
    V_CHECK(eits_p10_job_run(&ctx, NULL, 0, 1u, 1000u, &res) == EITS_E_ARG, "NULL program");
    V_CHECK(eits_p10_job_run(&ctx, &g_prog, 4, 1u, 1000u, &res) == EITS_E_ARG, "model 4");
    V_CHECK(eits_p10_job_run(&ctx, &g_prog, 255, 1u, 1000u, &res) == EITS_E_ARG, "model 255");
    V_CHECK(hw_eng.submits_accepted == 0, "an invalid call reached the engine");
    V_CHECK(hw_eng.lat_job_desc == 0, "an invalid call submitted a job");
}

static void s_program_faults(void)
{
    EitsP10JobCtx ctx;
    EitsP10JobResult res;
    /* PROG_COUNT = 47: a helmet job (START_NODE 47) is outside the program: FAULT 0x01 at submit (Spec D.3) */
    fresh_engine(1);
    hw_eng.prog_count = 47;
    eits_p10_jobs_init(&ctx);
    int rc = eits_p10_job_run(&ctx, &g_prog, 1, 1u, 2000000u, &res);
    V_CHECK(rc == EITS_E_FAULT, "START_NODE >= PROG_COUNT: rc=%d", rc);
    V_CHECK((res.fault_info & 0xFFu) == 0x01u, "cause %02x, want 01", res.fault_info & 0xFFu);
    V_CHECK(hw_eng.state == ENG_IDLE, "no recovery");
    /* dependency not met: node 48 made to depend on node 5, which a helmet job never runs (FAULT 0x05) */
    fresh_engine(1);
    uint8_t d[84 * 16];
    memcpy(d, g_bundle + 512u, sizeof d);
    unsigned n = 48;
    /* dep_node_a = bits 93:86 */
    for (unsigned b = 86; b <= 93; b++) {
        unsigned bit = (5u >> (b - 86u)) & 1u;
        d[16 * n + (b >> 3)] = (uint8_t)((d[16 * n + (b >> 3)] & ~(1u << (b & 7u))) | (bit << (b & 7u)));
    }
    d[16 * n] = hw_eng_crc8(&d[16 * n]);
    hw_eng_load_tables(d, g_bundle + 1856u);
    eits_p10_jobs_init(&ctx);
    rc = eits_p10_job_run(&ctx, &g_prog, 1, 1u, 2000000u, &res);
    V_CHECK(rc == EITS_E_FAULT && (res.fault_info & 0xFFu) == 0x05u, "unmet dependency: rc=%d cause=%02x", rc, res.fault_info & 0xFFu);
}

int main(int argc, char **argv)
{
    v_begin("JOBS");
    if (argc < 2)
        V_FATAL("usage: %s program.bundle", argv[0]);
    g_bundle = v_read_file(argv[1], &g_bundle_n);
    V_CHECK(g_bundle_n == 454448u, "program bundle size %zu", g_bundle_n);
    ddr_init();
    EitsP10ProgramError err = EITS_P10_PROG_OK;
    int vrc = eits_p10_program_verify(g_bundle, (uint32_t)g_bundle_n, &g_prog, &err);
    if (vrc != 0)
        V_FATAL("the program bundle does not verify: rc=%d err=%d", vrc, (int)err);
    s_inputs();
    s_all_models();
    s_enable_and_fault_state();
    s_busy_engine();
    s_engine_fault();
    s_timeout();
    s_done_checks();
    s_readback();
    s_code_and_clock();
    s_split_flow();
    s_reset_stuck_and_args();
    s_program_faults();
    return v_finish();
}
