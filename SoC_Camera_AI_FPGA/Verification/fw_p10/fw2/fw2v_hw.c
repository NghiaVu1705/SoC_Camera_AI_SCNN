/*
 * fw2v_hw.c - register-level model of the ENGINE slot, see fw2v_hw.h.
 *
 * Provenance of every behaviour:
 *   ENGINE CSR / job lifecycle  Spec D.3, D.10, D.11 + eits_p10_csr.v (register read mux, JOB_SUBMIT rules,
 *                               scoreboard, FAULT_INFO layout, HOST window)
 *   PRE_*                       Spec D.4 + INTEGRATION_ADDENDUM.md S17.2/S17.3 + eits_p10_preprocess.v
 *   camera ring                 eits_p10_cam_ring_writer.v (reservation at VS, free_bytes, ACK) + the
 *                               register names of eits_p10.h (the CSR wrapper bits are a firmware proposal)
 *   traffic                     eits_p10_traffic.v encodings + eits_p10.h (the CSR wrapper bits are a proposal)
 */
#include "fw2v_hw.h"

#include <stdio.h>
#include <string.h>

#include "eits_p10.h"

uint64_t hw_now;
uint32_t hw_access_cycles = 120u;
HwAcc hw_log[HW_LOG_MAX];
unsigned hw_log_n;
unsigned long long hw_n_rd, hw_n_wr;
unsigned hw_bad_slot, hw_bad_align, hw_unknown_off;

HwEngine hw_eng;
HwPre hw_pre;
HwCam hw_cam;
HwTraf hw_traf;

static uint64_t g_hw_rng = 0xD1B54A32D192ED03ull;
static uint32_t hw_rand(void)
{
    uint64_t x = g_hw_rng;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    g_hw_rng = x;
    return (uint32_t)((x * 0x2545F4914F6CDD1Dull) >> 32);
}
void hw_seed(uint64_t s)
{
    g_hw_rng = s ? s : 0xD1B54A32D192ED03ull;
}

HwAcc hw_trace[HW_TRACE_N];
unsigned long hw_trace_n;

void hw_trace_dump(unsigned last)
{
    unsigned long n = hw_trace_n;
    if (last > HW_TRACE_N)
        last = HW_TRACE_N;
    if (last > n)
        last = (unsigned)n;
    for (unsigned long i = n - last; i < n; i++) {
        const HwAcc *a = &hw_trace[i % HW_TRACE_N];
        printf("  trace t=%llu %c %03x %08x\n", (unsigned long long)a->t, a->wr ? 'W' : 'R', a->off, a->val);
    }
}

static void log_acc(uint32_t off, uint32_t val, int wr)
{
    hw_trace[hw_trace_n % HW_TRACE_N].t = hw_now;
    hw_trace[hw_trace_n % HW_TRACE_N].off = off;
    hw_trace[hw_trace_n % HW_TRACE_N].val = val;
    hw_trace[hw_trace_n % HW_TRACE_N].wr = (uint8_t)wr;
    hw_trace_n++;
    if (hw_log_n < HW_LOG_MAX) {
        hw_log[hw_log_n].t = hw_now;
        hw_log[hw_log_n].off = off;
        hw_log[hw_log_n].val = val;
        hw_log[hw_log_n].wr = (uint8_t)wr;
        hw_log_n++;
    }
}

void hw_log_clear(void)
{
    hw_log_n = 0;
}

/* ============================================================================ ENGINE ========== */
uint8_t hw_eng_crc8(const uint8_t row[16])
{
    /* Spec D.1 note 1: poly 0x07, init 0xFF, no reflection, no final xor, bit 127 first, bit 8 last */
    uint8_t crc = 0xFF;
    for (int i = 15; i >= 1; i--) {
        crc ^= row[i];
        for (int b = 0; b < 8; b++)
            crc = (uint8_t)((crc & 0x80u) ? ((crc << 1) ^ 0x07u) : (crc << 1));
    }
    return crc;
}

int hw_eng_crc8_ok(const uint8_t row[16])
{
    return hw_eng_crc8(row) == row[0];
}

static uint32_t row_bits(const uint8_t row[16], unsigned hi, unsigned lo)
{
    uint32_t v = 0;
    for (unsigned b = hi + 1u; b-- > lo;)
        v = (v << 1) | (uint32_t)((row[b >> 3] >> (b & 7u)) & 1u);
    return v;
}

static int bit_get(const uint32_t *bs, unsigned n)
{
    return (int)((bs[n >> 5] >> (n & 31u)) & 1u);
}
static void bit_set(uint32_t *bs, unsigned n, int v)
{
    if (v)
        bs[n >> 5] |= 1u << (n & 31u);
    else
        bs[n >> 5] &= ~(1u << (n & 31u));
}

unsigned hw_eng_done_count(void)
{
    unsigned n = 0;
    for (unsigned i = 0; i < 84; i++)
        n += (unsigned)bit_get(hw_eng.done, i);
    return n;
}

int hw_eng_node_done(unsigned n)
{
    return n < 84 ? bit_get(hw_eng.done, n) : 0;
}

void hw_eng_load_tables(const uint8_t *desc, const uint8_t *param)
{
    memcpy(hw_eng.desc, desc, sizeof hw_eng.desc);
    memcpy(hw_eng.param, param, sizeof hw_eng.param);
    memset(hw_eng.desc_written, 1, sizeof hw_eng.desc_written);
    memset(hw_eng.param_written, 1, sizeof hw_eng.param_written);
    hw_eng.host_written_count = 168u;
}

void hw_eng_reset(void)
{
    HwEngine e;
    memset(&e, 0, sizeof e);
    e.prog_count = 84;
    e.param_count = 84;
    e.watchdog = 4096;
    e.irq_mask = 0xFFu;
    e.state = ENG_IDLE;
    e.node_cycles = 500u;
    e.fault_node = -1;
    e.hang_node = -1;
    e.drop_done_node = -1;
    e.rb_flip_off = -1;
    e.host_fail_after = -1;
    hw_eng = e;
}

static void eng_fault(uint32_t info)
{
    hw_eng.state = ENG_FAULT;
    hw_eng.fault_info = info & 0x7FFFu;
    hw_eng.irq_status |= 2u;
    memset(hw_eng.busy_bits, 0, sizeof hw_eng.busy_bits);
}

/* Start executing node `n` (the done bit of the node is cleared in the clock CUR_NODE moves to it, D.11) and
 * run the RTL checks of FETCH/CRC/DECODE/DEP; either the node runs (t_node_end set) or the engine faults. */
static void eng_start_node(unsigned n, uint64_t t)
{
    HwEngine *e = &hw_eng;
    e->cur = (uint8_t)n;
    e->last_node_started = n;
    bit_set(e->done, n, 0);
    const uint8_t *d = e->desc[n];
    uint32_t slot = n & 7u;
    /* CRC */
    if (!hw_eng_crc8_ok(d)) {
        eng_fault((0u << 13) | (slot << 10) | (2u << 8) | 0x03u);
        return;
    }
    /* DECODE: desc_bad -> 0x01, shape_bad -> 0x02 */
    uint32_t op = row_bits(d, 111, 108), profile = row_bits(d, 107, 104);
    uint32_t reserved = row_bits(d, 68, 64);
    uint32_t next = row_bits(d, 15, 8), param_idx = row_bits(d, 76, 69);
    uint32_t c = row_bits(d, 63, 56), h = row_bits(d, 55, 46), w = row_bits(d, 45, 36);
    uint32_t g = row_bits(d, 29, 26), tiles = row_bits(d, 25, 16);
    int desc_bad = !e->desc_written[n] || !e->param_written[n] || op > 6 || profile > 7 || reserved != 0 ||
                   (next != 0xFFu && next >= e->prog_count) || next == n || param_idx >= e->param_count;
    int shape_bad = c == 0 || c > 128 || h == 0 || h > 960 || w == 0 || w > 960 || g == 0 || g > 11 || tiles == 0 ||
                    tiles > 480;
    if (desc_bad || shape_bad) {
        eng_fault((0u << 13) | (slot << 10) | (2u << 8) | (desc_bad ? 0x01u : 0x02u));
        return;
    }
    /* DEP: dep_a/dep_b are 0xFF (none/model input) or must be a node that is done on the scoreboard */
    uint32_t da = row_bits(d, 93, 86), db = row_bits(d, 85, 78);
    int dep_ok = 1;
    if (da != 0xFFu && !(da < e->prog_count && da < 84u && bit_get(e->done, da)))
        dep_ok = 0;
    if (db != 0xFFu && !(db < e->prog_count && db < 84u && bit_get(e->done, db)))
        dep_ok = 0;
    if (!dep_ok) {
        eng_fault((1u << 13) | (slot << 10) | (2u << 8) | 0x05u);
        return;
    }
    if (e->fault_node == (int)n) {
        eng_fault((2u << 13) | (slot << 10) | (0u << 8) | (e->fault_cause ? e->fault_cause : 0x0Bu));
        bit_set(e->fault_bits, n, 1);
        return;
    }
    bit_set(e->busy_bits, n, 1);
    if (e->hang_node == (int)n)
        e->t_node_end = ~0ull;
    else
        e->t_node_end = t + e->node_cycles;
}

static void eng_advance(uint64_t now)
{
    HwEngine *e = &hw_eng;
    while (e->state == ENG_RUN && e->t_node_end != ~0ull && e->t_node_end <= now) {
        uint64_t t = e->t_node_end;
        unsigned n = e->cur;
        const uint8_t *d = e->desc[n];
        uint32_t next = row_bits(d, 15, 8);
        bit_set(e->busy_bits, n, 0);
        if (e->drop_done_node != (int)n)
            bit_set(e->done, n, 1);
        if (next == 0xFFu) {
            e->state = ENG_DONE;
            e->job_done_id = e->wrong_done_id ? (e->job_id ^ 0x100u) : e->job_id;
            e->job_done_cycles = (uint32_t)((t - e->t_job0) / 16u) + 1u;
            e->irq_status |= 1u;
            return;
        }
        if (e->chain_cnt + 1u >= e->prog_count) {
            eng_fault((0u << 13) | ((n & 7u) << 10) | (2u << 8) | 0x01u);
            return;
        }
        e->chain_cnt++;
        eng_start_node(next, t);
    }
}

static void eng_submit(uint32_t code)
{
    HwEngine *e = &hw_eng;
    if (code == 0) {
        e->submits_ignored_code0++;
        return;
    }
    if (e->state == ENG_RUN) {
        /* JOB_SUBMIT while a job runs: owner violation FAULT 0x06 (job id of the running job kept) */
        e->submits_busy_fault++;
        eng_fault((1u << 13) | ((e->cur & 7u) << 10) | (2u << 8) | 0x06u);
        return;
    }
    if (e->state == ENG_FAULT) {
        e->submits_ignored_fault++;
        return;
    }
    if (!e->ctrl_enable) {
        e->submits_ignored_disabled++;
        return;
    }
    if (e->swallow_submits) {
        e->swallow_submits--;
        return;
    }
    /* accepted: latch the job context (D.3 / D.11) */
    e->submits_accepted++;
    e->job_id = code;
    e->lat_job_desc = e->job_desc;
    e->lat_wrow = e->wrow_base;
    e->lat_wparam = e->wparam_base;
    e->lat_id = code;
    memset(e->busy_bits, 0, sizeof e->busy_bits);
    memset(e->fault_bits, 0, sizeof e->fault_bits);
    e->fault_info = 0;
    e->irq_status &= ~3u;
    e->epoch = (e->epoch + 1u) & 0x7Fu;
    e->t_job0 = hw_now;
    e->chain_cnt = 0;
    unsigned start = e->job_desc & 0xFFu;
    if (start >= e->prog_count) {
        eng_fault((0u << 13) | ((start & 7u) << 10) | (2u << 8) | 0x01u);
        e->cur = (uint8_t)start;
        return;
    }
    e->state = ENG_RUN;
    eng_start_node(start, hw_now);
}

static void eng_soft_reset(void)
{
    HwEngine *e = &hw_eng;
    e->resets++;
    if (e->reset_stuck)
        return;
    e->state = ENG_IDLE;
    memset(e->done, 0, sizeof e->done);
    memset(e->busy_bits, 0, sizeof e->busy_bits);
    memset(e->fault_bits, 0, sizeof e->fault_bits);
    e->fault_info = 0;
    e->irq_status &= ~(2u | 0x40u);
}

static uint32_t eng_status(void)
{
    HwEngine *e = &hw_eng;
    uint32_t busy = e->state == ENG_RUN;
    uint32_t quiescent = e->state == ENG_IDLE || e->state == ENG_DONE;
    return ((uint32_t)(e->state == ENG_DONE) << 7) | ((e->ctrl_enable & 1u) << 6) |
           ((uint32_t)(e->state == ENG_FAULT) << 5) | (busy << 2) | (quiescent << 1) | busy;
}

static uint32_t eng_rd(uint32_t off)
{
    HwEngine *e = &hw_eng;
    uint32_t sb2_done = e->done[2] & 0xFFFFFu;
    uint32_t busy_any = (e->busy_bits[0] | e->busy_bits[1] | e->busy_bits[2]) != 0;
    uint32_t fault_any = (e->fault_bits[0] | e->fault_bits[1] | e->fault_bits[2]) != 0 || e->state == ENG_FAULT;
    uint32_t v = 0;
    switch (off) {
    case 0x000: v = 0x45495453u; break;
    case 0x004: v = (e->ctrl_irq_en << 2) | (e->ctrl_enable & 1u); break;
    case 0x008: v = eng_status(); break;
    case 0x00C: v = e->irq_status; break;
    case 0x010: v = e->job_desc; break;
    case 0x014: v = 0; break;
    case 0x018: v = e->job_done_id; break;
    case 0x01C: v = e->fault_info; break;
    case 0x020: v = e->job_done_cycles; break;
    case 0x024: v = 0x00011000u; break;
    case 0x028: v = 0x080F0C06u; break;
    case 0x02C: v = 50u; break;
    case 0x030: v = (uint32_t)(hw_now / 16u); break;
    case 0x040: v = e->st_cfg; break;
    case 0x044: v = 0; break;
    case 0x050: v = e->prog_base; break;
    case 0x054: v = e->prog_count; break;
    case 0x058: v = e->cur; break;
    case 0x05C: v = e->done[0]; break;
    case 0x060: v = e->done[1]; break;
    case 0x064: v = (fault_any << 29) | (busy_any << 28) | (busy_any << 20) | sb2_done; break;
    case 0x068: {
        uint32_t owner_active = e->state == ENG_RUN;
        uint32_t quiescent = e->state == ENG_IDLE || e->state == ENG_DONE;
        unsigned nw = 0;
        for (unsigned i = 0; i < 84; i++)
            nw += e->param_written[i];
        v = ((e->job_id & 0xFFu) << 16) | ((e->epoch & 0x7Fu) << 9) | (fault_any << 8) | (busy_any << 7) |
            ((uint32_t)(nw == 84) << 4) | (quiescent << 3) | ((uint32_t)!owner_active << 2) | owner_active;
        break;
    }
    case 0x06C: v = e->watchdog; break;
    case 0x070: v = 0; break;
    case 0x074: v = e->irq_mask; break;
    case 0x078: v = e->param_base; break;
    case 0x07C: v = e->param_count; break;
    case 0x080: v = (e->host_auto_inc << 8) | (e->host_is_param << 7) | e->host_idx; break;
    case 0x084: v = e->host_w[0]; break;
    case 0x088:
        v = ((e->host_written_count & 0xFFu) << 10) | (e->host_error << 9) | ((uint32_t)(e->host_phase != 0) << 8) |
            (e->host_is_param << 7) | e->host_idx;
        break;
    case 0x08C: v = e->host_irq_en << 1; break;
    case 0x090: v = e->wrow_base & 0xFFFu; break;
    case 0x094: v = e->wparam_base & 0xFFFFFu; break;
    default: v = 0; hw_unknown_off++; break;
    }
    if (e->rb_flip_off >= 0 && (uint32_t)e->rb_flip_off == off)
        v ^= e->rb_flip_mask;
    return v;
}

static void eng_host_data(uint32_t v)
{
    HwEngine *e = &hw_eng;
    if (e->host_idx > 83u) {
        e->host_error = 1;
        e->host_phase = 0;
        e->host_w[0] = e->host_w[1] = e->host_w[2] = 0;
        return;
    }
    if (e->host_phase < 3u) {
        e->host_w[e->host_phase] = v;
        e->host_phase++;
        return;
    }
    uint8_t *row = e->host_is_param ? e->param[e->host_idx] : e->desc[e->host_idx];
    uint32_t w[4] = { e->host_w[0], e->host_w[1], e->host_w[2], v };
    for (unsigned i = 0; i < 4; i++) {
        row[4 * i + 0] = (uint8_t)w[i];
        row[4 * i + 1] = (uint8_t)(w[i] >> 8);
        row[4 * i + 2] = (uint8_t)(w[i] >> 16);
        row[4 * i + 3] = (uint8_t)(w[i] >> 24);
    }
    if (e->host_is_param)
        e->param_written[e->host_idx] = 1;
    else
        e->desc_written[e->host_idx] = 1;
    e->host_phase = 0;
    e->host_written_count = (e->host_written_count + 1u) & 0xFFu;
    e->host_rows_written++;
    if (e->host_fail_after >= 0 && e->host_rows_written == (unsigned)e->host_fail_after)
        e->host_error = 1;
    if (e->host_auto_inc)
        e->host_idx = e->host_idx == 83u ? 0u : e->host_idx + 1u;
}

static void eng_wr(uint32_t off, uint32_t v)
{
    HwEngine *e = &hw_eng;
    switch (off) {
    case 0x004:
        e->ctrl_enable = v & 1u;
        e->ctrl_irq_en = (v >> 2) & 1u;
        if (v & 2u)
            eng_soft_reset();
        break;
    case 0x00C: e->irq_status &= ~(v & 0xFFu); break;
    case 0x010: e->job_desc = (v & 0xFFFF0000u) | (v & 0x3FFu); break;
    case 0x014:
        if (v != 0)
            eng_submit(v);
        else
            e->submits_ignored_code0++;
        break;
    case 0x040: e->st_cfg = v; break;
    case 0x050: e->prog_base = v; break;
    case 0x054: e->prog_count = (v & 0xFFu) == 0 ? 1u : ((v & 0xFFu) > 84u ? 84u : (v & 0xFFu)); break;
    case 0x06C: e->watchdog = v == 0 ? 1u : v; break;
    case 0x074: e->irq_mask = v; break;
    case 0x078: e->param_base = v; break;
    case 0x07C: e->param_count = (v & 0xFFu) == 0 ? 1u : ((v & 0xFFu) > 84u ? 84u : (v & 0xFFu)); break;
    case 0x080:
        if (v & (1u << 9)) {
            e->host_idx = 0;
            e->host_is_param = 0;
            e->host_auto_inc = 0;
        } else {
            e->host_idx = v & 0x7Fu;
            e->host_is_param = (v >> 7) & 1u;
            e->host_auto_inc = (v >> 8) & 1u;
            if ((v & 0x7Fu) > 83u)
                e->host_error = 1;
        }
        break;
    case 0x084: eng_host_data(v); break;
    case 0x08C:
        if (v & 1u) {
            e->host_phase = 0;
            e->host_w[0] = e->host_w[1] = e->host_w[2] = 0;
            e->host_error = 0;
        }
        e->host_irq_en = (v >> 1) & 1u;
        if (v & 4u) {
            e->host_phase = 0;
            e->host_w[0] = e->host_w[1] = e->host_w[2] = 0;
            e->host_error = 0;
            e->host_idx = 0;
            e->host_is_param = 0;
            e->host_auto_inc = 0;
            e->host_written_count = 0;
            e->host_irq_en = 0;
        }
        break;
    case 0x090: e->wrow_base = v & 0xFFFu; break;
    case 0x094: e->wparam_base = v & 0xFFFFFu; break;
    default: hw_unknown_off++; break;
    }
}

/* ================================================================================== PRE ========= */
void hw_pre_reset(void)
{
    HwPre p;
    memset(&p, 0, sizeof p);
    p.homo[0] = 65536u;
    p.homo[4] = 65536u;
    p.run_cycles = 4000u;
    p.rb_flip_idx = -1;
    hw_pre = p;
}

static const uint32_t pre_dw[4] = { 640, 96, 192, 160 };
static const uint32_t pre_dh[4] = { 384, 96, 128, 32 };

/* the START-time configuration check of eits_p10_preprocess.v (start_ok, cfg_ch_ok, cfg_scratch_ok) */
static int pre_cfg_ok(void)
{
    HwPre *p = &hw_pre;
    uint32_t model = (p->ctrl >> 1) & 7u;
    uint32_t dw = p->shape & 0xFFFFu, dh = p->shape >> 16;
    uint32_t cx = p->crop_xy & 0xFFFFu, cy = p->crop_xy >> 16;
    uint32_t cw = p->crop_wh & 0xFFFFu, ch = p->crop_wh >> 16;
    uint32_t sx = p->scale & 0xFFFFu, sy = p->scale >> 16;
    if (model > 3)
        return 0;
    if (dw != pre_dw[model] || dh != pre_dh[model])
        return 0;
    if (cw == 0 || ch == 0 || sx == 0 || sy == 0)
        return 0;
    if (((cx + cw) & 0xFFFFu) > 1280u || ((cy + ch) & 0xFFFFu) > 720u)
        return 0;
    if ((p->src & 31u) || (p->dst & 31u) || (p->shape & 31u))
        return 0;
    /* content rectangle (Addendum S17.3).  The RTL only rejects content_h == 0; content_w == 0 is rejected by the
     * Addendum text ("content_w > 0 ... required") - the model follows the Addendum. */
    uint32_t cwid = (cw * 256u + (sx >> 1)) / sx;
    uint32_t chei = (ch * 256u + (sy >> 1)) / sy;
    if (cwid == 0 || chei == 0 || cwid > dw || chei > dh)
        return 0;
    return 1;
}

static void pre_advance(uint64_t now)
{
    HwPre *p = &hw_pre;
    if (p->running && !p->hang && p->t_end <= now) {
        p->running = 0;
        p->busy = 0;
        if (p->fault_mode == 1) {
            p->src_fault = 1;
            p->error = 1;
        } else if (p->fault_mode == 2) {
            p->dst_fault = 1;
            p->error = 1;
        } else if (p->fault_mode == 3) {
            p->error = 1;
        } else {
            p->done = 1;
        }
    }
}

static uint32_t pre_rd(uint32_t o)
{
    HwPre *p = &hw_pre;
    uint32_t v = 0;
    switch (o) {
    case 0x00: v = p->ctrl; break;
    case 0x04: v = p->src; break;
    case 0x08: v = p->dst; break;
    case 0x0C: v = p->shape; break;
    case 0x10: v = p->crop_xy; break;
    case 0x14: v = p->crop_wh; break;
    case 0x18: v = p->scale; break;
    case 0x20: case 0x24: case 0x28: case 0x2C: case 0x30: case 0x34: case 0x38: case 0x3C:
        v = p->homo[(o - 0x20u) >> 2];
        break;
    case 0x40:
        v = (p->phase << 12) | (p->model_latched << 8) | (p->cfg_error << 5) | (p->dst_fault << 4) | (p->src_fault << 3) |
            (p->error << 2) | (p->done << 1) | p->busy;
        break;
    case 0x44: v = (p->busy << 2) | (p->error << 1) | p->done; break;
    default: v = 0; hw_unknown_off++; break;
    }
    if (p->rb_flip_idx >= 0 && (uint32_t)p->rb_flip_idx == o)
        v ^= 1u;
    return v;
}

static void pre_wr(uint32_t o, uint32_t v)
{
    HwPre *p = &hw_pre;
    int cfg_reg = (o == 0x04 || o == 0x08 || o == 0x0C || o == 0x10 || o == 0x14 || o == 0x18 ||
                   (o >= 0x20 && o <= 0x3C));
    if (p->busy && cfg_reg)
        p->writes_while_busy++;
    switch (o) {
    case 0x00:
        p->ctrl = v & ~1u;
        if (v & 1u) {
            p->ctrl_writes_with_start++;
            if (p->busy) {
                p->starts_ignored_busy++;
                break;
            }
            p->starts_accepted++;
            p->done = p->error = p->src_fault = p->dst_fault = p->cfg_error = 0;
            p->model_latched = (v >> 1) & 7u;
            p->lat.model = (v >> 1) & 7u;
            p->lat.src = p->src;
            p->lat.dst_base = p->dst + (((v >> 4) & 1u) ? 0x100000u : 0u);
            p->lat.w = p->shape & 0xFFFFu;
            p->lat.h = p->shape >> 16;
            p->lat.crop_x = p->crop_xy & 0xFFFFu;
            p->lat.crop_y = p->crop_xy >> 16;
            p->lat.crop_w = p->crop_wh & 0xFFFFu;
            p->lat.crop_h = p->crop_wh >> 16;
            p->lat.sx = p->scale & 0xFFFFu;
            p->lat.sy = p->scale >> 16;
            memcpy(p->lat.homo, p->homo, sizeof p->homo);
            p->lat.valid++;
            p->ctrl = v & ~1u;
            if (!pre_cfg_ok()) {
                p->cfg_error = 1;
                p->error = 1;
                p->cfg_errors++;
                p->busy = 0;
                break;
            }
            p->busy = 1;
            p->running = 1;
            p->t_end = hw_now + p->run_cycles;
        }
        break;
    case 0x04: p->src = v; break;
    case 0x08: p->dst = v; break;
    case 0x0C: p->shape = v; break;
    case 0x10: p->crop_xy = v; break;
    case 0x14: p->crop_wh = v; break;
    case 0x18: p->scale = v; break;
    case 0x20: case 0x24: case 0x28: case 0x2C: case 0x30: case 0x34: case 0x38: case 0x3C:
        p->homo[(o - 0x20u) >> 2] = v;
        break;
    case 0x44:
        if (v & 1u)
            p->done = p->error = p->src_fault = p->dst_fault = p->cfg_error = 0;
        break;
    default: hw_unknown_off++; break;
    }
}

/* ============================================================================ camera ring ====== */
static uint32_t cam_pend_seq;
static int cam_pend_valid, cam_pend_base;

static HwFrameRec *rec_of(uint32_t seq)
{
    return &hw_cam.rec[seq & (HW_CAM_REC - 1u)];
}

const HwFrameRec *hw_cam_frame(uint32_t seq)
{
    HwFrameRec *r = rec_of(seq);
    return (r->valid && r->seq == seq) ? r : NULL;
}

unsigned hw_cam_used(void)
{
    return hw_cam.r_wr - hw_cam.r_rd;
}

void hw_cam_reset(void)
{
    HwCam c;
    memset(&c, 0, sizeof c);
    c.ring_bytes = 0x00800000u;
    c.frame_bytes = 1843200u;
    c.period = 0;
    c.active_cycles = 0;
    c.drain_cycles = 0;
    c.ack_latency = 300u;
    c.wrap_policy = 1;
    c.reg_ring_base = 0x20000000u;
    c.fifo_empty = 1;
    c.t_next_vs = ~0ull;
    hw_cam = c;
    cam_pend_valid = cam_pend_base = 0;
}

static uint32_t cam_free(void)
{
    return hw_cam.ring_bytes - (hw_cam.r_wr - hw_cam.r_rd);
}

static void cam_vs(uint64_t t)
{
    HwCam *c = &hw_cam;
    uint32_t mask = c->ring_bytes - 1u;
    uint32_t off = c->r_wr & mask;
    uint32_t gap = 0;
    if (c->wrap_policy != 0 && off + c->frame_bytes > c->ring_bytes)
        gap = c->ring_bytes - off;
    if (c->active || cam_free() < c->frame_bytes + gap) {
        c->overflow = 1;
        c->dropped++;
        return;
    }
    uint32_t lin = c->r_wr + gap;
    if (gap && c->wrap_policy == 2 && c->gaps < 8) {
        c->gap[c->gaps].lin_start = c->r_wr;
        c->gap[c->gaps].len = gap;
        c->gaps++;
    }
    c->frame_seq++;
    c->frame_base = c->reg_ring_base + (gap ? 0u : off);
    c->r_wr += gap + c->frame_bytes;
    c->active = 1;
    c->frame_eof = 0;
    c->fifo_empty = 0;
    c->reserved++;
    HwFrameRec *r = rec_of(c->frame_seq);
    memset(r, 0, sizeof *r);
    r->valid = 1;
    r->seq = c->frame_seq;
    r->base = c->frame_base;
    r->lin_start = lin;
    r->off = gap ? 0u : off;
    r->straddles = (uint8_t)((r->off + c->frame_bytes) > c->ring_bytes);
    r->t_start = t;
    r->t_eof = t + c->active_cycles;
    r->t_drained = r->t_eof + c->drain_cycles;
    c->observed[c->frame_seq & (HW_CAM_REC - 1u)] = 0;
}

static void cam_apply_ack(uint32_t len, uint64_t t)
{
    HwCam *c = &hw_cam;
    uint32_t used = c->r_wr - c->r_rd;
    if (len == 0) {
        c->viol_ack_zero++;
        return;
    }
    if (len > used) {
        c->viol_ack_over_used++;
        c->acks_ignored++;
        return;                              /* RTL: if (ack_len <= used) r_rd <= r_rd + ack_len */
    }
    if (c->held_valid) {
        const HwFrameRec *h = hw_cam_frame(c->held_seq);
        if (h) {
            /* relative to the read pointer the held frame covers [a, a + frame_bytes), the ACK covers [0, len) */
            int32_t a = (int32_t)(h->lin_start - c->r_rd);
            if (a < (int32_t)len && a + (int32_t)c->frame_bytes > 0) {
                if (!c->viol_held_released)
                    printf("FW2V-HW: first held-frame release: t=%llu r_rd=%u len=%u held seq=%u lin=%u base=%08x r_wr=%u frame_seq=%u\n",
                           (unsigned long long)t, c->r_rd, len, h->seq, h->lin_start, h->base, c->r_wr, c->frame_seq);
                c->viol_held_released++;
            }
        }
    }
    c->r_rd += len;
    c->acks_applied++;
    if (c->wrap_policy == 2) {
        for (unsigned i = 0; i < c->gaps; i++) {
            if (c->gap[i].lin_start == c->r_rd) {
                c->r_rd += c->gap[i].len;
                memmove(&c->gap[i], &c->gap[i + 1], (c->gaps - i - 1u) * sizeof c->gap[0]);
                c->gaps--;
                break;
            }
        }
    }
}

static void cam_advance(uint64_t now)
{
    HwCam *c = &hw_cam;
    for (;;) {
        uint64_t tmin = ~0ull;
        int which = 0;                                    /* 1 vs, 2 eof, 3 drained, 4 ack */
        HwFrameRec *evrec = NULL;
        if (c->period && c->t_next_vs <= now) {
            tmin = c->t_next_vs;
            which = 1;
        }
        /* per-frame events of the frames that can still be in flight (the newest few) */
        for (uint32_t k = 0; k < 6u; k++) {
            HwFrameRec *r = rec_of(c->frame_seq - k);
            if (!r->valid || r->seq != c->frame_seq - k)
                continue;
            if (!r->eof_done && r->t_eof <= now && r->t_eof < tmin) {
                tmin = r->t_eof;
                which = 2;
                evrec = r;
            }
            if (r->eof_done && !r->drained && r->t_drained <= now && r->t_drained < tmin) {
                tmin = r->t_drained;
                which = 3;
                evrec = r;
            }
        }
        if (c->ack_n && c->ackq[0].t <= now && c->ackq[0].t < tmin) {
            tmin = c->ackq[0].t;
            which = 4;
        }
        if (!which)
            return;
        switch (which) {
        case 1: {
            cam_vs(tmin);
            int32_t j = 0;
            if (c->period_jitter)
                j = (int32_t)(hw_rand() % (2u * c->period_jitter + 1u)) - (int32_t)c->period_jitter;
            c->t_next_vs = tmin + (uint64_t)((int64_t)c->period + j);
            break;
        }
        case 2:
            evrec->eof_done = 1;
            if (evrec->seq == c->frame_seq) {
                c->active = 0;
                c->frame_eof = 1;
            }
            break;
        case 3:
            evrec->drained = 1;
            c->done_seq = evrec->seq;
            if (evrec->seq == c->frame_seq)
                c->fifo_empty = 1;
            break;
        case 4: {
            uint32_t len = c->ackq[0].len;
            memmove(&c->ackq[0], &c->ackq[1], (c->ack_n - 1u) * sizeof c->ackq[0]);
            c->ack_n--;
            cam_apply_ack(len, tmin);
            break;
        }
        }
    }
}

/* A frame counts as "observed" (its {seq, base} pair is known to a seqlock reader) when the pattern
 * SEQ(s) ... BASE ... SEQ(s) was read with the same value and no change in between; a read that straddles the
 * start of the next frame (SEQ s, BASE, SEQ s+1) is the one a seqlock has to reject. */
static uint32_t cam_rd(uint32_t off)
{
    HwCam *c = &hw_cam;
    switch (off) {
    case 0x240: return c->reg_ring_base;
    case 0x244: return 0;
    case 0x248:
        return (uint32_t)c->active | ((uint32_t)c->frame_eof << 1) | ((uint32_t)c->overflow << 2) |
               ((uint32_t)c->fifo_empty << 5);
    case 0x24C:
        if (cam_pend_valid)
            cam_pend_base = 1;
        c->newest_seen_by_base_read = c->frame_seq;
        return c->frame_base;
    case 0x250:
        if (cam_pend_valid && cam_pend_base && cam_pend_seq == c->frame_seq && c->frame_base)
            c->observed[c->frame_seq & (HW_CAM_REC - 1u)] = 1u;
        cam_pend_seq = c->frame_seq;
        cam_pend_valid = 1;
        cam_pend_base = 0;
        return c->frame_seq;
    case 0x254: return c->r_wr & (c->ring_bytes - 1u);
    case 0x258: return c->r_rd & (c->ring_bytes - 1u);
    case 0x25C: return c->ring_bytes - (c->r_wr - c->r_rd);
    case 0x260: return c->done_seq;
    default: hw_unknown_off++; return 0;
    }
}

static void cam_wr(uint32_t off, uint32_t v)
{
    HwCam *c = &hw_cam;
    switch (off) {
    case 0x240: c->reg_ring_base = v; break;
    case 0x244:
        if (c->ack_n < 32u) {
            c->ackq[c->ack_n].t = hw_now + c->ack_latency;
            c->ackq[c->ack_n].len = v;
            c->ack_n++;
        }
        break;
    case 0x248:
        if (v & 4u)
            c->overflow = 0;
        break;
    default: hw_unknown_off++; break;
    }
}

/* ================================================================================== traffic ===== */
void hw_traf_reset(void)
{
    memset(&hw_traf, 0, sizeof hw_traf);
}

static uint32_t traf_rd(uint32_t off)
{
    switch (off) {
    case 0x2C0: return hw_traf.ctrl_enable & 1u;
    case 0x2C4: return hw_traf.demand;
    case 0x2C8: return hw_traf.green_ms;
    case 0x2CC: return hw_traf.yellow_ms;
    case 0x2D0: return hw_traf.allred_ms;
    case 0x2D4: return hw_traf.status_raw;
    default: hw_unknown_off++; return 0;
    }
}

static void traf_wr(uint32_t off, uint32_t v)
{
    switch (off) {
    case 0x2C0:
        hw_traf.ctrl_writes++;
        hw_traf.last_ctrl_write = v;
        hw_traf.ctrl_enable = v & 1u;
        if (v & 2u)
            hw_traf.fault_clear_pulses++;
        break;
    case 0x2C4: hw_traf.demand_writes++; hw_traf.demand = v & 3u; break;
    case 0x2C8: hw_traf.green_writes++; hw_traf.green_ms = v; break;
    case 0x2CC: hw_traf.yellow_writes++; hw_traf.yellow_ms = v; break;
    case 0x2D0: hw_traf.allred_writes++; hw_traf.allred_ms = v; break;
    default: hw_unknown_off++; break;
    }
}

/* ================================================================================== bus glue ==== */
void hw_reset_all(void)
{
    hw_now = 0;
    hw_access_cycles = 120u;
    hw_log_n = 0;
    hw_n_rd = hw_n_wr = 0;
    hw_bad_slot = hw_bad_align = hw_unknown_off = 0;
    hw_eng_reset();
    hw_pre_reset();
    hw_cam_reset();
    hw_traf_reset();
}

static void hw_tick(void)
{
    eng_advance(hw_now);
    pre_advance(hw_now);
    cam_advance(hw_now);
}

void hw_set_now(uint64_t t)
{
    hw_now = t;
    hw_tick();
}

void hw_advance(uint64_t cycles)
{
    hw_now += cycles;
    hw_tick();
}

static uint32_t slot_rd(uint32_t off)
{
    if (off >= 0x100u && off <= 0x147u)
        return pre_rd(off - 0x100u);
    if (off >= 0x240u && off <= 0x260u)
        return cam_rd(off);
    if (off >= 0x2C0u && off <= 0x2DFu)
        return traf_rd(off);
    if (off < 0x100u)
        return eng_rd(off);
    hw_unknown_off++;
    return 0;
}

static void slot_wr(uint32_t off, uint32_t v)
{
    if (off >= 0x100u && off <= 0x147u)
        pre_wr(off - 0x100u, v);
    else if (off >= 0x240u && off <= 0x25Fu)
        cam_wr(off, v);
    else if (off >= 0x2C0u && off <= 0x2DFu)
        traf_wr(off, v);
    else if (off < 0x100u)
        eng_wr(off, v);
    else
        hw_unknown_off++;
}

uint32_t eits_mock_rd32(uint32_t addr)
{
    hw_now += hw_access_cycles;
    hw_tick();
    hw_n_rd++;
    if (addr & 3u)
        hw_bad_align++;
    if (addr < EITS_P10_ENGINE_BASE || addr >= EITS_P10_ENGINE_BASE + 0x10000u) {
        hw_bad_slot++;
        return 0xDEADBEEFu;
    }
    uint32_t off = addr - EITS_P10_ENGINE_BASE;
    uint32_t v = slot_rd(off);
    log_acc(off, v, 0);
    return v;
}

void eits_mock_wr32(uint32_t addr, uint32_t val)
{
    hw_now += hw_access_cycles;
    hw_tick();
    hw_n_wr++;
    if (addr & 3u)
        hw_bad_align++;
    if (addr < EITS_P10_ENGINE_BASE || addr >= EITS_P10_ENGINE_BASE + 0x10000u) {
        hw_bad_slot++;
        return;
    }
    uint32_t off = addr - EITS_P10_ENGINE_BASE;
    log_acc(off, val, 1);
    slot_wr(off, val);
    hw_tick();
}

uint32_t eits_mock_cycles(void)
{
    hw_now += 1u;
    hw_tick();
    return (uint32_t)hw_now;
}

void eits_mock_wait_until(uint32_t deadline)
{
    int32_t d = (int32_t)(deadline - (uint32_t)hw_now);
    if (d > 0)
        hw_now += (uint64_t)d;
    hw_tick();
}
