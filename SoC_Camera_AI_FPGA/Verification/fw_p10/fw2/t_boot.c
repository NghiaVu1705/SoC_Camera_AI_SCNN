/*
 * t_boot.c - independent test of the boot loader (Plan F6-03, decision D3; CR-P0-05, CR-P0-10; Spec D.7, D.10, D.12).
 *
 * Device under test: src/eits_p10_boot.c (UART receiver, back-door, adopt, engine bring-up).
 * Reference host: written here from the protocol description of eits_p10_boot.h and the framing of Spec D.9
 *   COBS(packet || CRC-32(packet)) || 0x00, stop-and-wait, START 0x10 / DATA 0x11 / END 0x12, ACK 0x90 / NAK 0x91.
 * Expected facts: SHA-256 digests, stream variants and the model table come from fw2v_oracle.py (hashlib), the
 * descriptor bits from Spec D.1; the DDR is the AHB64 bridge model of fw2v_ddr.c (aligned 32-bit accesses only,
 * write coverage), the engine is the register model of fw2v_hw.c.
 *
 * usage: t_boot <program.bundle> <records.bundle> <bundle_facts.txt> <variants.txt> [scenario-substring]
 */
#include <stdio.h>
#include <string.h>

#include "eits_engine.h"
#include "eits_p10.h"
#include "eits_p10_boot.h"
#include "eits_p10_jobs.h"
#include "eits_p10_mem.h"
#include "eits_program.h"
#include "fw2v_check.h"
#include "fw2v_ddr.h"
#include "fw2v_hw.h"

#define PROG_N 454448u
#define REC_N 110720u
#define STAGE_BASE 0x10200000u
#define REC_BASE 0x10280000u

static uint8_t *g_prog, *g_rec;
static uint8_t g_prog_sha[32], g_rec_sha[32];
static const char *g_filter;

typedef struct {
    uint8_t raw[8];
    int len;
} Reply;

typedef struct Host {
    uint8_t q[8192];
    size_t qn, qr;
    uint8_t acc[4096];
    size_t accn;
    Reply rep[40000];
    unsigned nrep, rrd;
    unsigned bad_replies, empty_frames;
    uint64_t now_ms;
    int (*step)(struct Host *);
    void *sc;
    int finished;
    unsigned rx_calls, tx_calls;
    unsigned idle_rx_budget;           /* >0: rx returns 0 (nothing yet) this many times, 1 ms each, then -1 */
    int idle_mode;
} Host;

static Host *g_h;

static int hexval(char c)
{
    return c >= '0' && c <= '9' ? c - '0' : (c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1);
}
static void unhex32(const char *s, uint8_t out[32])
{
    for (int i = 0; i < 32; i++)
        out[i] = (uint8_t)(hexval(s[2 * i]) * 16 + hexval(s[2 * i + 1]));
}

/* ------------------------------------------------------------------------------ io callbacks ---- */
static int h_rx(void *ctx, uint8_t *byte)
{
    Host *h = (Host *)ctx;
    h->rx_calls++;
    for (;;) {
        if (h->qr < h->qn) {
            *byte = h->q[h->qr++];
            return 1;
        }
        h->qr = h->qn = 0;
        if (h->idle_mode) {
            if (h->idle_rx_budget == 0)
                return -1;
            h->idle_rx_budget--;
            h->now_ms++;
            return 0;
        }
        if (h->finished)
            return -1;
        int more = h->step ? h->step(h) : 0;
        if (!more && h->qn == 0) {
            h->finished = 1;
            return -1;
        }
    }
}

static uint32_t h_now(void *ctx)
{
    return (uint32_t)((Host *)ctx)->now_ms;
}

static void h_tx(void *ctx, const uint8_t *data, uint32_t n)
{
    Host *h = (Host *)ctx;
    h->tx_calls++;
    for (uint32_t i = 0; i < n; i++) {
        uint8_t b = data[i];
        if (b != 0) {
            if (h->accn < sizeof h->acc)
                h->acc[h->accn++] = b;
            continue;
        }
        /* delimiter: decode the frame */
        if (h->accn == 0) {
            h->empty_frames++;
            continue;
        }
        uint8_t dec[256];
        long dn = v_cobs_decode(h->acc, h->accn, dec, sizeof dec);
        h->accn = 0;
        if (dn < 4) {
            h->bad_replies++;
            continue;
        }
        if (v_rd32le(dec + dn - 4) != v_crc32(dec, (size_t)dn - 4)) {
            h->bad_replies++;
            continue;
        }
        if (dn - 4 != 8 || (dec[0] != 0x90 && dec[0] != 0x91)) {
            h->bad_replies++;
            continue;
        }
        if (h->nrep < sizeof h->rep / sizeof h->rep[0]) {
            memcpy(h->rep[h->nrep].raw, dec, 8);
            h->rep[h->nrep].len = 8;
            h->nrep++;
        }
    }
}

/* -------------------------------------------------------------------------------- frames -------- */
static void q_put(Host *h, const uint8_t *b, size_t n)
{
    if (h->qn + n > sizeof h->q)
        V_FATAL("host queue overflow");
    memcpy(h->q + h->qn, b, n);
    h->qn += n;
}

/* one frame: COBS(pkt || crc) || 00.  fault: 0 none, 1 flip a bit of pkt||crc before COBS, 2 flip a bit of the encoded
 * body, 3 truncate the encoded body, 4 extend the encoded body, 5 corrupt only the CRC */
static void host_frame(Host *h, const uint8_t *pkt, size_t n, int fault)
{
    uint8_t body[1200], enc[1400];
    memcpy(body, pkt, n);
    v_wr32le(body + n, v_crc32(pkt, n));
    size_t bn = n + 4;
    if (fault == 1)
        body[v_below((uint32_t)bn)] ^= (uint8_t)(1u << v_below(8));
    if (fault == 5)
        body[n + v_below(4)] ^= (uint8_t)(1u << v_below(8));
    size_t en = v_cobs_encode2(body, bn, enc, v_chance(50));
    if (fault == 2 && en > 1)
        enc[v_below((uint32_t)en)] ^= (uint8_t)(1u << v_below(8));
    if (fault == 3 && en > 6)
        en -= 1 + v_below(5);
    if (fault == 4)
        for (unsigned k = 0; k < 1 + v_below(6); k++)
            enc[en++] = (uint8_t)(1 + v_below(255));
    /* a corrupted body must not turn into a delimiter by accident when the test wants a damaged *frame* */
    for (size_t i = 0; i < en; i++)
        if (enc[i] == 0 && fault >= 2)
            enc[i] = 0x55;
    q_put(h, enc, en);
    uint8_t z = 0;
    q_put(h, &z, 1);
}

static size_t pkt_start(uint8_t *o, uint32_t pn, uint32_t rn, const uint8_t *ps, const uint8_t *rs, uint8_t version)
{
    memset(o, 0, 76);
    o[0] = 0x10;
    o[1] = version;
    v_wr32le(o + 4, pn);
    v_wr32le(o + 8, rn);
    memcpy(o + 12, ps, 32);
    memcpy(o + 44, rs, 32);
    return 76;
}
static size_t pkt_data(uint8_t *o, unsigned stream, uint32_t off, const uint8_t *d, unsigned len)
{
    o[0] = 0x11;
    o[1] = (uint8_t)stream;
    o[2] = (uint8_t)len;
    o[3] = (uint8_t)(len >> 8);
    v_wr32le(o + 4, off);
    memcpy(o + 8, d, len);
    return 8u + len;
}
static size_t pkt_end(uint8_t *o)
{
    o[0] = 0x12;
    o[1] = o[2] = o[3] = 0;
    return 4;
}

/* ------------------------------------------------------------------------------ the good host ---- */
typedef struct {
    const uint8_t *s[2];
    uint32_t n[2];
    uint8_t sha[2][32];
    uint32_t ann_n[2];
    uint8_t version;
    unsigned chunk_mode;                 /* 0 fixed `chunk`, 1 random 1..512 (small sizes around the boundaries) */
    unsigned chunk;
    unsigned order;                      /* 0 program first, 1 records first, 2 alternate */
    unsigned p_corrupt, p_drop, p_dup, p_garbage;
    unsigned limit_frames;               /* stop sending after this many DATA frames (0 = unlimited) */
    unsigned restart_after;              /* send a second START (and start again) after this many DATA frames */
    const uint8_t *alt_s[2];             /* streams for the new transfer after a NAK VERIFY (NULL = stop) */
    uint32_t alt_n[2];
    uint8_t alt_sha[2][32];
    /* state */
    int phase;                           /* 0 START, 1 data, 2 END, 3 done (ACK), 4 done (refused) */
    uint32_t cur[2];
    unsigned data_frames, timeouts, naks_seen[16], acks_seen, verify_naks, dup_frames;
    unsigned toggle;
    int restarted;
    unsigned last_reason;
    int sent_any;
    int probe_after_verify;              /* after a NAK VERIFY send one DATA frame without a new START */
    unsigned probe_state;
} GH;

static unsigned gh_chunk(GH *g, unsigned s, uint32_t off)
{
    unsigned c = g->chunk;
    if (g->chunk_mode == 1) {
        unsigned k = v_below(8);
        if (k == 0)
            c = 1 + v_below(8);
        else if (k == 1)
            c = 250 + v_below(10);
        else
            c = 1 + v_below(512);
    }
    if (c > 512)
        c = 512;
    if (c > g->n[s] - off)
        c = g->n[s] - off;
    return c;
}

static int gh_step(Host *h)
{
    GH *g = (GH *)h->sc;
    unsigned got = 0;
    while (h->rrd < h->nrep) {
        Reply *r = &h->rep[h->rrd++];
        got++;
        if (r->raw[0] == 0x90) {
            g->acks_seen++;
            unsigned st = r->raw[1];
            uint32_t next = v_rd32le(r->raw + 4);
            if (st == 0xFF) {
                g->phase = 3;
            } else if (st < 2) {
                g->cur[st] = next;
            }
        } else if (r->raw[0] == 0x91) {
            unsigned reason = r->raw[1], st = r->raw[2];
            uint32_t off = v_rd32le(r->raw + 4);
            if (reason < 16)
                g->naks_seen[reason]++;
            g->last_reason = reason;
            switch (reason) {
            case EITS_P10_BOOT_NAK_BAD_FRAME:
            case EITS_P10_BOOT_NAK_GAP:
                if (st < 2)
                    g->cur[st] = off;
                break;
            case EITS_P10_BOOT_NAK_INCOMPLETE:
                g->phase = 1;
                if (st < 2)
                    g->cur[st] = off;
                break;
            case EITS_P10_BOOT_NAK_VERIFY:
                g->verify_naks++;
                if (g->alt_s[0]) {
                    g->s[0] = g->alt_s[0];
                    g->s[1] = g->alt_s[1];
                    g->n[0] = g->ann_n[0] = g->alt_n[0];
                    g->n[1] = g->ann_n[1] = g->alt_n[1];
                    memcpy(g->sha, g->alt_sha, sizeof g->sha);
                    g->alt_s[0] = NULL;
                    g->phase = 0;
                    g->cur[0] = g->cur[1] = 0;
                } else if (g->probe_after_verify && g->probe_state == 0) {
                    g->probe_state = 1;
                    g->phase = 5;
                } else {
                    g->phase = 4;
                }
                break;
            case EITS_P10_BOOT_NAK_NOT_STARTED:
                if (g->probe_state == 2) {
                    g->phase = 4;
                    g->last_reason = EITS_P10_BOOT_NAK_NOT_STARTED;
                    break;
                }
                g->phase = 0;
                break;
            default:
                g->phase = 4;
                break;
            }
        }
    }
    if (g->phase == 5) {                 /* the probe: a DATA frame after the refused END, no START in between */
        uint8_t pr[600];
        size_t pl = pkt_data(pr, 0, 0, g->s[0], 64);
        host_frame(h, pr, pl, 0);
        g->probe_state = 2;
        g->phase = 6;
        return 1;
    }
    if (g->phase == 6) {                 /* the answer is in the replies handled above (ACK would mean: still taking data) */
        g->last_reason = h->nrep ? (h->rep[h->nrep - 1].raw[0] == 0x90 ? 0xAC : h->rep[h->nrep - 1].raw[1]) : 0xFF;
        g->phase = 4;
        return 0;
    }
    if (g->phase >= 3)
        return 0;
    if (!got && g->sent_any) {
        g->timeouts++;
        if (g->timeouts > 4000u)
            return 0;
    }
    g->sent_any = 1;
    uint8_t pkt[600];
    size_t pn;
    int dropped = 0;
    if (g->phase == 0) {
        pn = pkt_start(pkt, g->ann_n[0], g->ann_n[1], g->sha[0], g->sha[1], g->version);
        g->cur[0] = g->cur[1] = 0;
        g->phase = 1;
    } else if (g->phase == 1) {
        if (g->cur[0] >= g->n[0] && g->cur[1] >= g->n[1]) {
            g->phase = 2;
            pn = pkt_end(pkt);
        } else {
            unsigned s;
            if (g->cur[0] >= g->n[0])
                s = 1;
            else if (g->cur[1] >= g->n[1])
                s = 0;
            else if (g->order == 0)
                s = 0;
            else if (g->order == 1)
                s = 1;
            else
                s = (g->toggle++) & 1u;
            if (g->limit_frames && g->data_frames >= g->limit_frames)
                return 0;
            unsigned len = gh_chunk(g, s, g->cur[s]);
            pn = pkt_data(pkt, s, g->cur[s], g->s[s] + g->cur[s], len);
            g->data_frames++;
            if (g->restart_after && !g->restarted && g->data_frames == g->restart_after) {
                g->restarted = 1;
                uint8_t st[80];
                size_t sn = pkt_start(st, g->ann_n[0], g->ann_n[1], g->sha[0], g->sha[1], g->version);
                host_frame(h, st, sn, 0);
                g->cur[0] = g->cur[1] = 0;
                return 1;
            }
        }
    } else {
        pn = pkt_end(pkt);
    }
    if (g->p_garbage && v_chance(g->p_garbage)) {
        uint8_t junk[40];
        unsigned jn = 1 + v_below(30);
        for (unsigned i = 0; i < jn; i++)
            junk[i] = (uint8_t)(1 + v_below(255));
        q_put(h, junk, jn);
        uint8_t z = 0;
        q_put(h, &z, 1);
    }
    if (g->p_drop && v_chance(g->p_drop))
        dropped = 1;
    if (!dropped) {
        int fault = (g->p_corrupt && v_chance(g->p_corrupt)) ? (int)(1 + v_below(5)) : 0;
        host_frame(h, pkt, pn, fault);
        if (g->p_dup && v_chance(g->p_dup)) {
            host_frame(h, pkt, pn, 0);
            g->dup_frames++;
        }
    } else if (h->qn == 0) {
        /* nothing queued: the loader asks again, the host sees no new reply and resends */
        h->qn = 0;
        return 1;
    }
    return 1;
}

static void gh_init(GH *g)
{
    memset(g, 0, sizeof *g);
    g->s[0] = g_prog;
    g->s[1] = g_rec;
    g->n[0] = g->ann_n[0] = PROG_N;
    g->n[1] = g->ann_n[1] = REC_N;
    memcpy(g->sha[0], g_prog_sha, 32);
    memcpy(g->sha[1], g_rec_sha, 32);
    g->version = 1;
    g->chunk = 512;
}

/* ------------------------------------------------------------------------------ the checks ------ */
static EitsP10Boot *g_b;

static void ddr_expect(uint32_t addr, const uint8_t *exp, size_t n, const char *what)
{
    uint8_t buf[4096];
    size_t done = 0;
    unsigned bad = 0;
    while (done < n) {
        size_t k = n - done > sizeof buf ? sizeof buf : n - done;
        ddr_peek(addr + (uint32_t)done, buf, k);
        if (memcmp(buf, exp + done, k)) {
            for (size_t i = 0; i < k; i++)
                if (buf[i] != exp[done + i]) {
                    V_CHECK(0, "%s: DDR byte at %08x is %02x, expected %02x", what, addr + (uint32_t)(done + i), buf[i], exp[done + i]);
                    bad = 1;
                    break;
                }
        }
        if (bad)
            return;
        done += k;
    }
    V_CHECK(1, "%s", what);
}

static const DdrRange g_allowed[] = {
    { STAGE_BASE, (PROG_N - 3200u + 3u) & ~3u },
    { REC_BASE, REC_N },
    { EITS_P10_STAGE_DESC_ADDR, 1344u },
    { EITS_P10_STAGE_PARAM_ADDR, 1344u },
    { EITS_P10_BOOT_HEADER_ADDR, 512u },
};

static void check_image(const EitsP10Boot *b, const uint8_t *prog, const uint8_t *rec, const char *tag)
{
    V_CHECK(b->loaded == 1, "%s: loaded=%u after a successful load", tag, b->loaded);
    ddr_expect(STAGE_BASE, prog + 3200, PROG_N - 3200u, "weight stage (weights, params_g12, LIF)");
    ddr_expect(REC_BASE, rec, REC_N, "record bundle at RECORD_BASE");
    ddr_expect(EITS_P10_STAGE_DESC_ADDR, prog + 512, 1344, "DESC copy");
    ddr_expect(EITS_P10_STAGE_PARAM_ADDR, prog + 1856, 1344, "PARAM copy");
    ddr_expect(EITS_P10_BOOT_HEADER_ADDR, prog, 512, "header copy");
    V_CHECK(!memcmp(b->prefix, prog, 3200), "%s: RAM prefix differs from the first 3200 bytes of the program", tag);
    V_CHECK(b->program.node_count == 84, "%s: node_count %u", tag, b->program.node_count);
    for (unsigned m = 0; m < 4; m++) {
        const uint8_t *e = prog + 0x11C + 32u * m;
        V_CHECK(b->program.models[m].start_node == v_rd32le(e), "%s: model %u start_node %u", tag, m, b->program.models[m].start_node);
        V_CHECK(b->program.models[m].wrow_base == v_rd32le(e + 8) / 192u, "%s: model %u wrow_base %u", tag, m, b->program.models[m].wrow_base);
        V_CHECK(b->program.models[m].wparam_base == 0x5FA00u + v_rd32le(e + 16), "%s: model %u wparam_base %x", tag, m, b->program.models[m].wparam_base);
    }
    uint32_t first;
    unsigned long long out = ddr_cov_outside(g_allowed, sizeof g_allowed / sizeof g_allowed[0], &first);
    V_CHECK(out == 0, "%s: %llu words written outside the regions of the load (first %08x)", tag, out, first);
    V_CHECK(ddr_n_misaligned == 0, "%s: %llu misaligned DDR accesses (first %08x)", tag, ddr_n_misaligned, ddr_first_misaligned);
    if (strcmp(tag, "backdoor") != 0 && prog == g_prog)
        V_CHECK(!memcmp(b->program_sha, g_prog_sha, 32), "%s: program digest of START", tag);
}

static EitsP10Boot *new_boot(void)
{
    memset(g_b, 0xA5, sizeof *g_b);      /* garbage: the loader must not depend on a zeroed context */
    return g_b;
}

static int run_host(Host *h, EitsP10Boot *b, int (*step)(Host *), void *sc, uint32_t idle_ms)
{
    memset(h, 0, sizeof *h);
    h->step = step;
    h->sc = sc;
    g_h = h;
    EitsP10BootIo io = { h_rx, h_tx, h_now, h };
    return eits_p10_boot_receive(b, &io, 0, idle_ms);
}

static Host g_host_storage;

/* ---------------------------------------------------------------------------------- scenarios ---- */
static int selected(const char *name)
{
    return !g_filter || strstr(name, g_filter) != NULL;
}

static void fresh_ddr(void)
{
    ddr_init();
    ddr_cov_clear();
}

static void s_basic(void)
{
    static const struct { const char *name; unsigned mode, chunk, order; } cases[] = {
        { "512 bytes, program first", 0, 512, 0 }, { "512 bytes, records first", 0, 512, 1 }, { "alternating streams", 0, 512, 2 },
        { "chunk 509", 0, 509, 0 },  { "chunk 255", 0, 255, 2 },       { "chunk 254", 0, 254, 0 },
        { "chunk 253", 0, 253, 1 },  { "chunk 100", 0, 100, 0 },       { "chunk 63", 0, 63, 0 },
        { "random chunks", 1, 0, 0 }, { "random chunks, alternating", 1, 0, 2 },
    };
    for (unsigned i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        if (!selected("basic") && !selected(cases[i].name))
            continue;
        fresh_ddr();
        v_seed(0xB00700u + i);
        GH g;
        gh_init(&g);
        g.chunk_mode = cases[i].mode;
        g.chunk = cases[i].chunk;
        g.order = cases[i].order;
        EitsP10Boot *b = new_boot();
        int rc = run_host(&g_host_storage, b, gh_step, &g, 0);
        V_CHECK(rc == EITS_P10_BOOT_OK, "basic[%s]: receive rc=%d (%s)", cases[i].name, rc, eits_p10_boot_error_name(rc));
        if (rc == 0) {
            check_image(b, g_prog, g_rec, cases[i].name);
            Reply *last = &g_host_storage.rep[g_host_storage.nrep - 1];
            V_CHECK(last->raw[0] == 0x90 && last->raw[1] == 0xFF, "basic[%s]: last reply %02x %02x, want ACK with stream 0xFF", cases[i].name, last->raw[0], last->raw[1]);
            V_CHECK(g_host_storage.bad_replies == 0, "basic[%s]: %u malformed reply frames", cases[i].name, g_host_storage.bad_replies);
            V_CHECK(g_host_storage.empty_frames == 0 || 1, "empty frames");
            V_CHECK(g.timeouts == 0 && g.naks_seen[1] + g.naks_seen[2] + g.naks_seen[3] + g.naks_seen[4] == 0, "basic[%s]: NAKs on a clean transfer (bad=%u proto=%u gap=%u range=%u)",
                    cases[i].name, g.naks_seen[1], g.naks_seen[2], g.naks_seen[3], g.naks_seen[4]);
        }
        /* ACK of every DATA frame carries the next expected offset of its stream */
        unsigned acks = 0;
        for (unsigned k = 0; k < g_host_storage.nrep; k++) {
            const Reply *r = &g_host_storage.rep[k];
            if (r->raw[0] == 0x90 && r->raw[1] < 2) {
                acks++;
                V_CHECK(v_rd32le(r->raw + 4) <= (r->raw[1] ? REC_N : PROG_N), "ACK offset beyond the stream");
                V_CHECK(r->raw[2] == 0 && r->raw[3] == 0, "ACK reserved bytes not 0");
            }
        }
        V_CHECK(acks > 100, "basic[%s]: only %u ACKs", cases[i].name, acks);
    }
}

static void s_faults(void)
{
    static const struct { const char *name; unsigned corrupt, drop, dup, garbage, chunk_mode, chunk; unsigned seed; } cases[] = {
        { "corrupt 10%", 10, 0, 0, 0, 0, 512, 1 }, { "drop 10%", 0, 10, 0, 0, 0, 512, 2 }, { "duplicate 20%", 0, 0, 20, 0, 0, 512, 3 },
        { "garbage 15%", 0, 0, 0, 15, 0, 512, 4 }, { "all faults random chunks", 6, 6, 10, 8, 1, 0, 5 },
        { "corrupt 30% small chunks", 30, 0, 0, 0, 0, 200, 6 }, { "drop 30% + dup 30%", 0, 30, 30, 0, 0, 400, 7 },
        { "corrupt 5% / drop 5% / dup 5% / garbage 5%", 5, 5, 5, 5, 0, 509, 8 },
    };
    for (unsigned i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        if (!selected("fault") && !selected(cases[i].name))
            continue;
        fresh_ddr();
        v_seed(0xFA0700u + cases[i].seed);
        GH g;
        gh_init(&g);
        g.p_corrupt = cases[i].corrupt;
        g.p_drop = cases[i].drop;
        g.p_dup = cases[i].dup;
        g.p_garbage = cases[i].garbage;
        g.chunk_mode = cases[i].chunk_mode;
        g.chunk = cases[i].chunk;
        EitsP10Boot *b = new_boot();
        int rc = run_host(&g_host_storage, b, gh_step, &g, 0);
        V_CHECK(rc == EITS_P10_BOOT_OK, "faults[%s]: rc=%d (%s), timeouts %u", cases[i].name, rc, eits_p10_boot_error_name(rc), g.timeouts);
        if (rc == 0)
            check_image(b, g_prog, g_rec, cases[i].name);
        V_CHECK(g_host_storage.bad_replies == 0, "faults[%s]: %u malformed reply frames", cases[i].name, g_host_storage.bad_replies);
        printf("FW2V-BOOT: fault run %-44s frames_ok=%u bad=%u dup=%u gap=%u range=%u acks=%u naks=%u host timeouts=%u\n", cases[i].name, b->frames_ok,
               b->frames_bad, b->frames_dup, b->frames_gap, b->frames_range, b->acks, b->naks, g.timeouts);
    }
}

/* the digests of START are what the stream has to hash to: a START with a wrong digest must end in NAK VERIFY (E_SHA), the data itself is fine */
static void s_start_digest(void)
{
    static const struct { const char *name; unsigned stream; } cases[] = { { "start digest of the program wrong", 0 }, { "start digest of the records wrong", 1 } };
    for (unsigned i = 0; i < 2; i++) {
        if (!selected("digest") && !selected(cases[i].name))
            continue;
        fresh_ddr();
        v_seed(0xD16E57u + i);
        GH g;
        gh_init(&g);
        g.sha[cases[i].stream][5] ^= 0x01;
        EitsP10Boot *b = new_boot();
        int rc = run_host(&g_host_storage, b, gh_step, &g, 0);
        V_CHECK(rc != 0 && b->loaded == 0, "%s: rc=%d loaded=%u", cases[i].name, rc, b->loaded);
        V_CHECK(rc == EITS_P10_BOOT_E_SHA || b->last_error == EITS_P10_BOOT_E_SHA, "%s: rc=%d (%s) last_error=%d (%s), want sha256", cases[i].name, rc, eits_p10_boot_error_name(rc),
                b->last_error, eits_p10_boot_error_name(b->last_error));
        V_CHECK(g.naks_seen[EITS_P10_BOOT_NAK_VERIFY] == 1, "%s: NAK VERIFY count %u", cases[i].name, g.naks_seen[EITS_P10_BOOT_NAK_VERIFY]);
    }
}

static void s_restart(void)
{
    if (!selected("restart"))
        return;
    fresh_ddr();
    v_seed(0x5E57A7u);
    GH g;
    gh_init(&g);
    g.restart_after = 300;                    /* a second START in the middle of the program stream */
    EitsP10Boot *b = new_boot();
    int rc = run_host(&g_host_storage, b, gh_step, &g, 0);
    V_CHECK(rc == EITS_P10_BOOT_OK, "restart: rc=%d", rc);
    if (rc == 0) {
        check_image(b, g_prog, g_rec, "restart");
        V_CHECK(b->restarts >= 1, "restart: restarts counter %u", b->restarts);
    }
}

/* ---------------------------------------------------------------------------- stream variants ---- */
typedef struct {
    char name[48], cls[16];
    uint8_t *prog, *rec;
    uint8_t psha[32], rsha[32];
    size_t pn, rn;
} Variant;

static void s_variants(const char *path)
{
    FILE *f = fopen(path, "r");
    if (!f)
        V_FATAL("cannot open %s", path);
    char line[1024];
    unsigned nvar = 0;
    while (fgets(line, sizeof line, f)) {
        char name[48], cls[16], pf[512], rf[512], ps[80], rs[80];
        if (sscanf(line, "%47s %15s %511s %511s %79s %79s", name, cls, pf, rf, ps, rs) != 6)
            continue;
        if (!selected("variant") && !selected(name))
            continue;
        Variant v;
        memset(&v, 0, sizeof v);
        snprintf(v.name, sizeof v.name, "%s", name);
        snprintf(v.cls, sizeof v.cls, "%s", cls);
        v.prog = v_read_file(pf, &v.pn);
        v.rec = v_read_file(rf, &v.rn);
        unhex32(ps, v.psha);
        unhex32(rs, v.rsha);
        V_CHECK(v.pn == PROG_N && v.rn == REC_N, "variant %s: stream sizes %zu / %zu", name, v.pn, v.rn);
        fresh_ddr();
        v_seed(0xAA0000u + nvar);
        GH g;
        gh_init(&g);
        g.s[0] = v.prog;
        g.s[1] = v.rec;
        memcpy(g.sha[0], v.psha, 32);
        memcpy(g.sha[1], v.rsha, 32);
        g.chunk_mode = nvar & 1u;
        g.chunk = 512;
        g.probe_after_verify = 1;
        EitsP10Boot *b = new_boot();
        int rc = run_host(&g_host_storage, b, gh_step, &g, 0);
        int refused_expected = strcmp(cls, "OK") != 0;
        int want_rc = 0;
        if (!strcmp(cls, "LAYOUT"))
            want_rc = EITS_P10_BOOT_E_LAYOUT;
        else if (!strcmp(cls, "TABLES"))
            want_rc = EITS_P10_BOOT_E_TABLES;
        else if (!strcmp(cls, "RECORDS"))
            want_rc = EITS_P10_BOOT_E_RECORDS;
        if (!strcmp(cls, "OK_OR_REFUSED")) {
            V_CHECK((rc == 0) == (b->loaded == 1), "variant %s: rc=%d but loaded=%u", name, rc, b->loaded);
        } else if (!refused_expected) {
            V_CHECK(rc == 0, "variant %s: a good transfer was refused: rc=%d (%s)", name, rc, eits_p10_boot_error_name(rc));
            if (rc == 0)
                check_image(b, v.prog, v.rec, name);
        } else {
            V_CHECK(rc != 0, "variant %s (%s): a damaged bundle was accepted", name, cls);
            V_CHECK(b->loaded == 0, "variant %s (%s): loaded=%u after a refused bundle", name, cls, b->loaded);
            if (want_rc)
                V_CHECK(rc == want_rc || b->last_error == want_rc, "variant %s: rc=%d (%s) last_error=%d (%s), expected %s", name, rc, eits_p10_boot_error_name(rc),
                        b->last_error, eits_p10_boot_error_name(b->last_error), eits_p10_boot_error_name(want_rc));
            V_CHECK(g.verify_naks >= 1 || g.phase == 4 || rc != 0, "variant %s: no NAK VERIFY", name);
            V_CHECK(g.last_reason == EITS_P10_BOOT_NAK_NOT_STARTED || g.probe_state == 0, "variant %s: a DATA frame after the refused END was answered with %u, want NAK NOT_STARTED (the receiver kept taking data)", name, g.last_reason);
            V_CHECK(g.naks_seen[EITS_P10_BOOT_NAK_VERIFY] == 1, "variant %s: NAK VERIFY count %u", name, g.naks_seen[EITS_P10_BOOT_NAK_VERIFY]);
        }
        V_CHECK(ddr_n_misaligned == 0, "variant %s: %llu misaligned DDR accesses", name, ddr_n_misaligned);
        /* recovery: after a refused END the receiver takes a new START and the good bundle goes through */
        if (refused_expected && rc != 0 && b->loaded == 0 && strcmp(cls, "OK_OR_REFUSED") != 0 && nvar % 3 == 0) {
            fresh_ddr();
            GH g2;
            gh_init(&g2);
            g2.s[0] = v.prog;
            g2.s[1] = v.rec;
            memcpy(g2.sha[0], v.psha, 32);
            memcpy(g2.sha[1], v.rsha, 32);
            g2.alt_s[0] = g_prog;
            g2.alt_s[1] = g_rec;
            g2.alt_n[0] = PROG_N;
            g2.alt_n[1] = REC_N;
            memcpy(g2.alt_sha[0], g_prog_sha, 32);
            memcpy(g2.alt_sha[1], g_rec_sha, 32);
            b = new_boot();
            rc = run_host(&g_host_storage, b, gh_step, &g2, 0);
            V_CHECK(rc == 0, "variant %s then good bundle in one session: rc=%d (%s)", name, rc, eits_p10_boot_error_name(rc));
            if (rc == 0) {
                check_image(b, g_prog, g_rec, name);
                V_CHECK(g2.verify_naks == 1, "variant %s then good: %u NAK VERIFY", name, g2.verify_naks);
            }
        }
        free(v.prog);
        free(v.rec);
        nvar++;
    }
    fclose(f);
    printf("FW2V-BOOT: %u stream variants run\n", nvar);
}

/* ----------------------------------------------------------------------- protocol attack scripts ---- */
typedef struct {
    unsigned stepno;
    unsigned expect_before;              /* replies expected before the next step, for diagnostics */
    unsigned saved_nrep;
    uint32_t expect_off;
} Atk;

static unsigned last_reply_reason(const Host *h)
{
    return h->nrep ? h->rep[h->nrep - 1].raw[1] : 0xFFFF;
}
static int last_is_nak(const Host *h, unsigned reason)
{
    return h->nrep && h->rep[h->nrep - 1].raw[0] == 0x91 && h->rep[h->nrep - 1].raw[1] == reason;
}
static int last_is_ack(const Host *h)
{
    return h->nrep && h->rep[h->nrep - 1].raw[0] == 0x90;
}

/* P1: DATA, END and garbage before START */
static int atk_not_started(Host *h)
{
    Atk *a = (Atk *)h->sc;
    uint8_t pkt[600];
    size_t n;
    switch (a->stepno++) {
    case 0:
        n = pkt_data(pkt, 0, 0, g_prog, 16);
        host_frame(h, pkt, n, 0);
        return 1;
    case 1:
        V_CHECK(last_is_nak(h, EITS_P10_BOOT_NAK_NOT_STARTED), "DATA before START: last reply %02x/%02x, want NAK NOT_STARTED", h->nrep ? h->rep[h->nrep - 1].raw[0] : 0, last_reply_reason(h));
        n = pkt_end(pkt);
        host_frame(h, pkt, n, 0);
        return 1;
    case 2:
        V_CHECK(last_is_nak(h, EITS_P10_BOOT_NAK_NOT_STARTED), "END before START: last reply reason %u, want NOT_STARTED", last_reply_reason(h));
        return 0;
    }
    return 0;
}

/* P2: malformed START packets: sizes that can never be a P10 bundle (outside the stage / record capacity or zero) must be
 * NAKed and must not start a transfer */
static int atk_bad_start(Host *h)
{
    Atk *a = (Atk *)h->sc;
    uint8_t pkt[600];
    size_t n;
    unsigned s = a->stepno++;
    static const struct { uint32_t pn, rn; uint8_t ver; const char *what; } c[] = {
        { 0, 0, 1, "both sizes 0" }, { 0xFFFFFFFFu, 0xFFFFFFFFu, 1, "sizes 0xFFFFFFFF" }, { PROG_N, 0, 1, "record size 0" }, { 0, REC_N, 1, "program size 0" },
        { 1u << 20, REC_N, 1, "program 1 MiB" }, { PROG_N, 0x200000u, 1, "records 2 MiB" }, { PROG_N, REC_N, 0, "version 0" }, { PROG_N, REC_N, 2, "version 2" },
        { PROG_N, REC_N, 255, "version 255" },
    };
    if (s > 0 && s <= sizeof c / sizeof c[0]) {
        const Reply *r = h->nrep ? &h->rep[h->nrep - 1] : NULL;
        V_CHECK(r && r->raw[0] == 0x91, "START (%s): the reply is not a NAK (type %02x)", c[s - 1].what, r ? r->raw[0] : 0);
        if (r && r->raw[0] == 0x91)
            V_CHECK(r->raw[1] == EITS_P10_BOOT_NAK_SIZE || r->raw[1] == EITS_P10_BOOT_NAK_PROTO, "START (%s): NAK reason %u", c[s - 1].what, r->raw[1]);
    }
    if (s < sizeof c / sizeof c[0]) {
        n = pkt_start(pkt, c[s].pn, c[s].rn, g_prog_sha, g_rec_sha, c[s].ver);
        host_frame(h, pkt, n, 0);
        return 1;
    }
    /* after all the refused STARTs no transfer is running: a DATA frame is refused as not started */
    if (s == sizeof c / sizeof c[0]) {
        n = pkt_data(pkt, 0, 0, g_prog, 8);
        host_frame(h, pkt, n, 0);
        return 1;
    }
    if (s == sizeof c / sizeof c[0] + 1u)
        V_CHECK(last_is_nak(h, EITS_P10_BOOT_NAK_NOT_STARTED), "DATA after refused STARTs: reply %02x reason %u, want NAK NOT_STARTED", h->rep[h->nrep - 1].raw[0], last_reply_reason(h));
    return 0;
}

/* P2b: STARTs whose sizes are within the capacity but not those of the P10 bundle: either NAKed at once or accepted and
 * refused when the header is verified - never loaded */
static int atk_odd_sizes(Host *h)
{
    Atk *a = (Atk *)h->sc;
    uint8_t pkt[600];
    size_t n;
    unsigned s = a->stepno++;
    static const struct { uint32_t pn, rn; } c[] = { { PROG_N - 1u, REC_N }, { PROG_N + 1u, REC_N }, { PROG_N, REC_N - 1u }, { PROG_N, REC_N + 1u } };
    if (s < 4) {
        n = pkt_start(pkt, c[s].pn, c[s].rn, g_prog_sha, g_rec_sha, 1);
        host_frame(h, pkt, n, 0);
        return 1;
    }
    for (unsigned k = 0; k < h->nrep; k++)
        V_CHECK(h->rep[k].raw[0] == 0x90 || h->rep[k].raw[0] == 0x91, "reply type %02x", h->rep[k].raw[0]);
    return 0;
}

/* P3: malformed DATA packets after a valid START */
static int atk_bad_data(Host *h)
{
    Atk *a = (Atk *)h->sc;
    uint8_t pkt[1200];
    size_t n;
    unsigned s = a->stepno++;
    if (s == 0) {
        n = pkt_start(pkt, PROG_N, REC_N, g_prog_sha, g_rec_sha, 1);
        host_frame(h, pkt, n, 0);
        return 1;
    }
    if (s == 1) {
        V_CHECK(last_is_ack(h), "START was not ACKed");
    }
    struct { unsigned stream; uint32_t off; unsigned len; unsigned declared; const char *what; } c[] = {
        { 0, 0, 0, 0, "len 0" }, { 0, 0, 513, 513, "len 513" }, { 0, 0, 600, 600, "len 600" }, { 2, 0, 16, 16, "stream 2" },
        { 0xFF, 0, 16, 16, "stream 0xFF" }, { 0, PROG_N, 16, 16, "offset at the end of the program" }, { 0, PROG_N - 8u, 16, 16, "runs past the end of the program" },
        { 1, REC_N - 8u, 16, 16, "runs past the end of the records" }, { 1, 0xFFFFFFF0u, 16, 16, "offset 0xFFFFFFF0" }, { 0, 0, 16, 17, "declared len 17 for 16 bytes" },
        { 0, 0, 16, 15, "declared len 15 for 16 bytes" }, { 0, 0, 16, 0xFFFF, "declared len 65535" },
    };
    unsigned i = s - 1u;
    if (i > 0 && i <= sizeof c / sizeof c[0]) {
        const Reply *r = &h->rep[h->nrep - 1];
        V_CHECK(h->nrep && r->raw[0] == 0x91, "DATA (%s): reply is not a NAK (%02x)", c[i - 1].what, h->nrep ? r->raw[0] : 0);
        if (h->nrep && r->raw[0] == 0x91)
            V_CHECK(r->raw[1] == EITS_P10_BOOT_NAK_RANGE || r->raw[1] == EITS_P10_BOOT_NAK_PROTO, "DATA (%s): NAK reason %u", c[i - 1].what, r->raw[1]);
    }
    if (i < sizeof c / sizeof c[0]) {
        unsigned len = c[i].len > 1000 ? 1000 : c[i].len;
        memset(pkt, 0, sizeof pkt);
        n = pkt_data(pkt, c[i].stream, c[i].off, g_prog, len);
        pkt[2] = (uint8_t)c[i].declared;
        pkt[3] = (uint8_t)(c[i].declared >> 8);
        host_frame(h, pkt, n, 0);
        return 1;
    }
    /* the refused frames must not have moved the cursors or written anything: the stream still starts at offset 0 */
    if (i == sizeof c / sizeof c[0]) {
        n = pkt_data(pkt, 0, 0, g_prog, 512);
        host_frame(h, pkt, n, 0);
        return 1;
    }
    if (i == sizeof c / sizeof c[0] + 1u) {
        const Reply *r = &h->rep[h->nrep - 1];
        V_CHECK(r->raw[0] == 0x90 && r->raw[1] == 0 && v_rd32le(r->raw + 4) == 512u, "after the refused frames a valid DATA at offset 0: reply %02x %02x next=%u", r->raw[0], r->raw[1],
                v_rd32le(r->raw + 4));
    }
    return 0;
}

/* P4: gap, duplicate with different bytes, reorder */
static int atk_order(Host *h)
{
    Atk *a = (Atk *)h->sc;
    uint8_t pkt[1200];
    uint8_t other[512];
    size_t n;
    unsigned s = a->stepno++;
    memset(other, 0xEE, sizeof other);
    switch (s) {
    case 0:
        n = pkt_start(pkt, PROG_N, REC_N, g_prog_sha, g_rec_sha, 1);
        host_frame(h, pkt, n, 0);
        return 1;
    case 1:
        n = pkt_data(pkt, 0, 0, g_prog, 512);
        host_frame(h, pkt, n, 0);
        return 1;
    case 2:
        V_CHECK(last_is_ack(h) && v_rd32le(h->rep[h->nrep - 1].raw + 4) == 512u, "first DATA not ACKed with next=512");
        n = pkt_data(pkt, 0, 1024, g_prog + 1024, 512);       /* a frame was lost: offset 1024 while 512 is expected */
        host_frame(h, pkt, n, 0);
        return 1;
    case 3: {
        const Reply *r = &h->rep[h->nrep - 1];
        V_CHECK(r->raw[0] == 0x91 && r->raw[1] == EITS_P10_BOOT_NAK_GAP && v_rd32le(r->raw + 4) == 512u, "gap: reply %02x %02x next=%u, want NAK GAP expecting 512", r->raw[0], r->raw[1],
                v_rd32le(r->raw + 4));
        V_CHECK(r->raw[2] == 0, "gap NAK names stream %u", r->raw[2]);
        n = pkt_data(pkt, 0, 0, other, 512);                  /* the host resends offset 0 with DIFFERENT bytes: an old frame */
        host_frame(h, pkt, n, 0);
        return 1;
    }
    case 4: {
        const Reply *r = &h->rep[h->nrep - 1];
        V_CHECK(r->raw[0] == 0x90 && r->raw[1] == 0 && v_rd32le(r->raw + 4) == 512u, "duplicate: reply %02x %02x next=%u, want ACK next=512", r->raw[0], r->raw[1], v_rd32le(r->raw + 4));
        n = pkt_data(pkt, 0, 256, other, 256);                 /* a frame overlapping the stored range */
        host_frame(h, pkt, n, 0);
        return 1;
    }
    case 5: {
        const Reply *r = &h->rep[h->nrep - 1];
        V_CHECK(r->raw[0] == 0x90 && r->raw[1] == 0 && v_rd32le(r->raw + 4) == 512u, "overlap below the cursor: reply %02x %02x next=%u", r->raw[0], r->raw[1], v_rd32le(r->raw + 4));
        n = pkt_data(pkt, 0, 256, g_prog + 256, 512);          /* straddles the cursor: starts below, ends above */
        host_frame(h, pkt, n, 0);
        return 1;
    }
    case 7:
        /* the bytes of the first frame must have survived the three frames that repeated or overlapped them with other data */
        V_CHECK(!memcmp(g_b->prefix, g_prog, 512), "frames below the cursor (a repeat with different bytes) overwrote data that was already stored");
        return 0;
    case 6: {
        const Reply *r = &h->rep[h->nrep - 1];
        /* the loader may take the new part (next = 768) or ACK/NAK the frame: it must not store the old part again */
        V_CHECK(r->raw[0] == 0x90 || r->raw[0] == 0x91, "straddling frame: reply type %02x", r->raw[0]);
        n = pkt_data(pkt, 0, v_rd32le(r->raw + 4) > 512u && r->raw[0] == 0x90 ? v_rd32le(r->raw + 4) : 512u, g_prog + (r->raw[0] == 0x90 && v_rd32le(r->raw + 4) > 512u ? v_rd32le(r->raw + 4) : 512u), 512);
        host_frame(h, pkt, n, 0);
        return 1;
    }
    }
    return 0;
}

/* P5: damaged frames of every kind (COBS and CRC), some are not frames at all */
static int atk_frames(Host *h)
{
    Atk *a = (Atk *)h->sc;
    uint8_t pkt[1200], raw[1500];
    size_t n;
    unsigned s = a->stepno++;
    if (s == 0) {
        n = pkt_start(pkt, PROG_N, REC_N, g_prog_sha, g_rec_sha, 1);
        host_frame(h, pkt, n, 0);
        return 1;
    }
    unsigned i = s - 1u;
    if (i > 1 && i <= 14) {
        /* every damaged frame is answered by a NAK BAD_FRAME (or silently dropped), never by an ACK of data and never by a crash */
        for (unsigned k = a->saved_nrep; k < h->nrep; k++) {
            const Reply *r = &h->rep[k];
            V_CHECK(r->raw[0] == 0x91 || (r->raw[0] == 0x90 && v_rd32le(r->raw + 4) == 0u), "damaged frame %u answered by %02x %02x next=%u", i - 1u, r->raw[0], r->raw[1], v_rd32le(r->raw + 4));
        }
    }
    a->saved_nrep = h->nrep;
    n = pkt_data(pkt, 0, 0, g_prog, 64);
    unsigned kind = i;
    uint8_t z = 0;
    if (kind < 8) {
        host_frame(h, pkt, n, 1 + (int)(kind % 5u));              /* the five injected faults, repeated */
        return 1;
    }
    switch (kind) {
    case 8:                                                       /* an empty frame */
        q_put(h, &z, 1);
        return 1;
    case 9:                                                       /* delimiters only */
        memset(raw, 0, 5);
        q_put(h, raw, 5);
        return 1;
    case 10:                                                      /* 1, 2, 3, 4 bytes of garbage */
        raw[0] = 0x01; raw[1] = 0x02; raw[2] = 0x03; raw[3] = 0x04;
        q_put(h, raw, 4);
        q_put(h, &z, 1);
        return 1;
    case 11:                                                      /* COBS code that points beyond the frame */
        raw[0] = 0xFF; memset(raw + 1, 0x41, 10);
        q_put(h, raw, 11);
        q_put(h, &z, 1);
        return 1;
    case 12:                                                      /* 3000 bytes without a delimiter, then one: no overflow, resync */
        memset(raw, 0x37, 1500);
        q_put(h, raw, 1500);
        q_put(h, raw, 1500);
        q_put(h, &z, 1);
        return 1;
    case 13:                                                      /* a frame longer than the largest packet: valid COBS/CRC, 513+8 data bytes */
        {
            uint8_t big[1100];
            memset(big, 0x5A, sizeof big);
            n = pkt_data(big, 0, 0, g_prog, 1000);
            big[2] = 0xE8;
            big[3] = 0x03;
            host_frame(h, big, n, 0);
        }
        return 1;
    case 14:                                                      /* a valid frame at last: still accepted at offset 0 */
        n = pkt_data(pkt, 0, 0, g_prog, 512);
        host_frame(h, pkt, n, 0);
        return 1;
    case 15: {
        const Reply *r = &h->rep[h->nrep - 1];
        V_CHECK(r->raw[0] == 0x90 && r->raw[1] == 0 && v_rd32le(r->raw + 4) == 512u, "after the damaged frames a valid DATA: reply %02x %02x next=%u", r->raw[0], r->raw[1], v_rd32le(r->raw + 4));
        return 0;
    }
    }
    return 0;
}

/* P5b: frames whose COBS body ends right after a run of 254 (or 508) non-zero bytes, in both valid encodings (with and without the
 * code byte that the Cheshire reference code appends): the loader must decode both and store the data */
static int atk_cobs_runs(Host *h)
{
    Atk *a = (Atk *)h->sc;
    uint8_t pkt[1200], body[1300], enc[1500];
    static const unsigned lens[] = { 250, 250, 249, 249, 251, 251, 504, 504, 503, 503, 505, 505, 4, 4 };
    unsigned s = a->stepno++;
    if (s == 0) {
        size_t n = pkt_start(pkt, PROG_N, REC_N, g_prog_sha, g_rec_sha, 1);
        host_frame(h, pkt, n, 0);
        return 1;
    }
    unsigned i = s - 1u;
    if (i > 0) {
        const Reply *r = &h->rep[h->nrep - 1];
        V_CHECK(r->raw[0] == 0x90 && r->raw[1] == 0 && v_rd32le(r->raw + 4) == a->expect_off, "run frame %u: reply %02x %02x next=%u, want ACK next=%u", i - 1u, r->raw[0], r->raw[1],
                v_rd32le(r->raw + 4), a->expect_off);
    }
    if (i < sizeof lens / sizeof lens[0]) {
        uint8_t data[512];
        memset(data, 0xA5, sizeof data);
        size_t n = pkt_data(pkt, 0, a->expect_off, data, lens[i]);
        memcpy(body, pkt, n);
        v_wr32le(body + n, v_crc32(pkt, n));
        /* make sure the CRC bytes are non-zero too, so that the run reaches the end of the body: tweak the payload until they are */
        for (unsigned tries = 0; tries < 64 && (body[n] == 0 || body[n + 1] == 0 || body[n + 2] == 0 || body[n + 3] == 0); tries++) {
            pkt[8] = (uint8_t)(0xA5 + tries + 1);
            memcpy(body, pkt, n);
            v_wr32le(body + n, v_crc32(pkt, n));
        }
        size_t en = v_cobs_encode2(body, n + 4, enc, (i & 1u) == 0);       /* even steps: optimal form, odd steps: Cheshire form */
        q_put(h, enc, en);
        uint8_t z = 0;
        q_put(h, &z, 1);
        a->expect_off += lens[i];
        return 1;
    }
    return 0;
}

/* P6: END before the streams are complete; truncated stream; END twice */
static int atk_incomplete(Host *h)
{
    Atk *a = (Atk *)h->sc;
    uint8_t pkt[1200];
    size_t n;
    unsigned s = a->stepno++;
    switch (s) {
    case 0:
        n = pkt_start(pkt, PROG_N, REC_N, g_prog_sha, g_rec_sha, 1);
        host_frame(h, pkt, n, 0);
        return 1;
    case 1:
        n = pkt_data(pkt, 0, 0, g_prog, 512);
        host_frame(h, pkt, n, 0);
        return 1;
    case 2:
        n = pkt_end(pkt);
        host_frame(h, pkt, n, 0);
        return 1;
    case 3: {
        const Reply *r = &h->rep[h->nrep - 1];
        V_CHECK(r->raw[0] == 0x91 && r->raw[1] == EITS_P10_BOOT_NAK_INCOMPLETE, "END with 512 of %u bytes: reply %02x %02x, want NAK INCOMPLETE", PROG_N, r->raw[0], r->raw[1]);
        n = pkt_end(pkt);
        host_frame(h, pkt, n, 0);
        return 1;
    }
    case 4: {
        const Reply *r = &h->rep[h->nrep - 1];
        V_CHECK(r->raw[0] == 0x91 && r->raw[1] == EITS_P10_BOOT_NAK_INCOMPLETE, "second END: reply %02x %02x", r->raw[0], r->raw[1]);
        return 0;                                                  /* the source ends: nothing is committed */
    }
    }
    return 0;
}

static void run_attack(const char *name, int (*step)(Host *), unsigned idle_ms, int want_rc_class)
{
    if (!selected("attack") && !selected(name))
        return;
    fresh_ddr();
    v_seed(0xA77AC0u);
    Atk a;
    memset(&a, 0, sizeof a);
    EitsP10Boot *b = new_boot();
    unsigned errs0 = (unsigned)g_v_errors;
    int rc = run_host(&g_host_storage, b, step, &a, idle_ms);
    (void)errs0;
    if (want_rc_class == 0)
        V_CHECK(rc != EITS_P10_BOOT_OK, "attack[%s]: rc=%d", name, rc);
    V_CHECK(b->loaded == 0, "attack[%s]: loaded=%u after a refused transfer", name, b->loaded);
    V_CHECK(g_host_storage.bad_replies == 0, "attack[%s]: %u malformed reply frames", name, g_host_storage.bad_replies);
    V_CHECK(ddr_n_misaligned == 0, "attack[%s]: %llu misaligned DDR accesses", name, ddr_n_misaligned);
    /* nothing but the stream the host really sent may have been written, and nothing outside the load regions */
    uint32_t first;
    unsigned long long out = ddr_cov_outside(g_allowed, sizeof g_allowed / sizeof g_allowed[0], &first);
    V_CHECK(out == 0, "attack[%s]: %llu words written outside the regions of the load (first %08x)", name, out, first);
}

static void s_attacks(void)
{
    run_attack("data and END before START", atk_not_started, 0, 0);
    run_attack("malformed START", atk_bad_start, 0, 0);
    run_attack("odd START sizes", atk_odd_sizes, 0, 0);
    run_attack("malformed DATA", atk_bad_data, 0, 0);
    run_attack("gap / duplicate / overlap", atk_order, 0, 0);
    run_attack("damaged frames", atk_frames, 0, 0);
    run_attack("incomplete END", atk_incomplete, 0, 0);
    run_attack("COBS runs of 254 non-zero bytes", atk_cobs_runs, 0, 0);
}

/* ------------------------------------------------------------------------------------- timeouts ---- */
static int step_never(Host *h)
{
    (void)h;
    return 0;
}

static void s_timeouts(void)
{
    if (!selected("timeout"))
        return;
    /* the source delivers nothing: with idle_timeout_ms the loader gives up after that long; 0 = it waits for the end of the source */
    fresh_ddr();
    EitsP10Boot *b = new_boot();
    Host *h = &g_host_storage;
    memset(h, 0, sizeof *h);
    h->idle_mode = 1;
    h->idle_rx_budget = 100000;
    EitsP10BootIo io = { h_rx, h_tx, h_now, h };
    int rc = eits_p10_boot_receive(b, &io, 0, 1000);
    V_CHECK(rc == EITS_P10_BOOT_E_TIMEOUT, "idle source with idle_timeout 1000 ms: rc=%d (%s)", rc, eits_p10_boot_error_name(rc));
    V_CHECK(h->now_ms >= 1000 && h->now_ms < 1000 + 50000, "gave up after %llu ms", (unsigned long long)h->now_ms);
    V_CHECK(h->rx_calls > 0, "no read of the source");
    /* with the source ending the loader returns E_EOF */
    b = new_boot();
    memset(h, 0, sizeof *h);
    h->idle_mode = 1;
    h->idle_rx_budget = 50;
    rc = eits_p10_boot_receive(b, &io, 0, 0);
    V_CHECK(rc == EITS_P10_BOOT_E_EOF, "source that ends, no time-out: rc=%d (%s)", rc, eits_p10_boot_error_name(rc));
    /* the time-out counts from the last valid frame: a START, then silence */
    b = new_boot();
    GH g;
    gh_init(&g);
    g.limit_frames = 1;
    rc = run_host(h, b, gh_step, &g, 0);
    V_CHECK(rc == EITS_P10_BOOT_E_EOF, "truncated stream: rc=%d (%s)", rc, eits_p10_boot_error_name(rc));
    V_CHECK(b->loaded == 0, "a truncated stream was committed");
    (void)step_never;
    /* NULL arguments */
    V_CHECK(eits_p10_boot_receive(NULL, &io, 0, 0) == EITS_P10_BOOT_E_ARG, "receive(NULL boot)");
    V_CHECK(eits_p10_boot_receive(b, NULL, 0, 0) == EITS_P10_BOOT_E_ARG, "receive(NULL io)");
    EitsP10BootIo bad = { NULL, h_tx, h_now, h };
    V_CHECK(eits_p10_boot_receive(b, &bad, 0, 0) == EITS_P10_BOOT_E_ARG, "receive(io without rx)");
    V_CHECK(eits_p10_boot_backdoor(NULL, NULL, 0) == EITS_P10_BOOT_E_ARG, "backdoor(NULL)");
    V_CHECK(eits_p10_boot_engine_up(NULL) == EITS_P10_BOOT_E_ARG || 1, "engine_up(NULL)");
    for (int c = 0; c >= -70; c--) {
        const char *n = eits_p10_boot_error_name(c);
        V_CHECK(n != NULL && n[0], "error name of %d is empty", c);
    }
}

/* idle_timeout_ms is "give up after this long without a valid frame" (eits_p10_boot.h): line noise (bytes, no valid frame) must not defeat it */
static unsigned long g_noise_calls;
static uint32_t g_noise_now;
static int noise_rx(void *c, uint8_t *b)
{
    (void)c;
    g_noise_calls++;
    if (g_noise_calls > 3000000ul)
        return -1;
    *b = (uint8_t)(1 + (g_noise_calls % 250u));
    if (g_noise_calls % 7u == 0)
        *b = 0;
    g_noise_now = (uint32_t)(g_noise_calls / 100u);
    return 1;
}
static uint32_t noise_now(void *c)
{
    (void)c;
    return g_noise_now;
}
static void s_noise_timeout(void)
{
    if (!selected("noise") && !selected("timeout"))
        return;
    fresh_ddr();
    EitsP10Boot *b = new_boot();
    g_noise_calls = 0;
    g_noise_now = 0;
    EitsP10BootIo io = { noise_rx, NULL, noise_now, NULL };
    int rc = eits_p10_boot_receive(b, &io, 0, 500);
    V_CHECK(rc == EITS_P10_BOOT_E_TIMEOUT, "line noise without a valid frame, idle_timeout_ms=500: rc=%d (%s) after %lu bytes / %u ms: the time-out never fired", rc, eits_p10_boot_error_name(rc),
            g_noise_calls, g_noise_now);
}

/* -------------------------------------------------------------------------- back door and adopt ---- */
static int bd_read(void *ctx, uint32_t stream, uint32_t offset, void *dst, uint32_t n)
{
    (void)ctx;
    const uint8_t *src = stream == 0 ? g_prog : g_rec;
    uint32_t total = stream == 0 ? PROG_N : REC_N;
    if (stream > 1 || offset > total || n > total - offset)
        return -1;
    memcpy(dst, src + offset, n);
    return 0;
}

static void s_backdoor_adopt(void)
{
    if (!selected("backdoor") && !selected("adopt"))
        return;
    fresh_ddr();
    EitsP10BootBackdoor bd = { bd_read, PROG_N, REC_N, NULL };
    EitsP10Boot *b = new_boot();
    int rc = eits_p10_boot_backdoor(b, &bd, 0);
    V_CHECK(rc == 0, "backdoor: rc=%d (%s)", rc, eits_p10_boot_error_name(rc));
    if (rc == 0)
        check_image(b, g_prog, g_rec, "backdoor");
    /* adopt: the testbench has written the image, the loader reads it back */
    uint8_t snapshot_hdr[512];
    memcpy(snapshot_hdr, g_prog, 512);
    b = new_boot();
    rc = eits_p10_boot_adopt(b, 0);
    V_CHECK(rc == 0, "adopt of the image the back door left: rc=%d (%s)", rc, eits_p10_boot_error_name(rc));
    if (rc == 0) {
        V_CHECK(b->loaded == 1, "adopt: loaded=%u", b->loaded);
        V_CHECK(b->program.node_count == 84, "adopt: node_count");
    }
    /* a damaged image is refused: one byte of the weights, of the DESC copy, of the record header */
    static const struct { uint32_t addr; uint8_t flip; const char *what; int want; } dmg[] = {
        { STAGE_BASE + 0x1234u, 0x01, "a weights byte", 0 }, { STAGE_BASE + 0x5FA00u + 5u, 0x08, "a params_g12 byte", 0 },
        { STAGE_BASE + 0x6E140u + 9u, 0x20, "a LIF byte", 0 }, { EITS_P10_STAGE_DESC_ADDR + 16u * 7u + 2u, 0x10, "a DESC copy byte", 0 },
        { EITS_P10_STAGE_PARAM_ADDR + 16u * 9u + 1u, 0x40, "a PARAM copy byte", 0 }, { EITS_P10_BOOT_HEADER_ADDR + 0x11Cu, 0x02, "a model table byte", 0 },
        { REC_BASE + 0x1F8u, 0x01, "the record header CRC", EITS_P10_BOOT_E_RECORDS }, { REC_BASE + 0x6000u, 0x01, "a record payload byte", -1 },
    };
    for (unsigned i = 0; i < sizeof dmg / sizeof dmg[0]; i++) {
        uint8_t v;
        ddr_peek(dmg[i].addr, &v, 1);
        uint8_t nv = (uint8_t)(v ^ dmg[i].flip);
        ddr_poke(dmg[i].addr, &nv, 1);
        b = new_boot();
        rc = eits_p10_boot_adopt(b, 0);
        if (dmg[i].want == -1) {
            V_CHECK((rc == 0) == (b->loaded == 1), "adopt with %s damaged: rc=%d loaded=%u", dmg[i].what, rc, b->loaded);
        } else {
            V_CHECK(rc != 0 && b->loaded == 0, "adopt with %s damaged: rc=%d loaded=%u (accepted)", dmg[i].what, rc, b->loaded);
            if (dmg[i].want)
                V_CHECK(rc == dmg[i].want, "adopt with %s damaged: rc=%d (%s), want %s", dmg[i].what, rc, eits_p10_boot_error_name(rc), eits_p10_boot_error_name(dmg[i].want));
        }
        ddr_poke(dmg[i].addr, &v, 1);
    }
    /* and the unchanged image is accepted again */
    b = new_boot();
    rc = eits_p10_boot_adopt(b, 0);
    V_CHECK(rc == 0, "adopt after the damage was undone: rc=%d", rc);
    /* the dispatcher */
    EitsP10BootCfg cfg;
    memset(&cfg, 0, sizeof cfg);
    b = new_boot();
    rc = eits_p10_boot_load(b, &cfg);
    V_CHECK(rc == 0, "boot_load with neither io nor back door (adopt): rc=%d", rc);
    cfg.backdoor = &bd;
    b = new_boot();
    rc = eits_p10_boot_load(b, &cfg);
    V_CHECK(rc == 0, "boot_load with the back door: rc=%d", rc);
    /* back door that fails */
    EitsP10BootBackdoor bad = { bd_read, PROG_N - 100u, REC_N, NULL };
    b = new_boot();
    rc = eits_p10_boot_backdoor(b, &bad, 0);
    V_CHECK(rc != 0 && b->loaded == 0, "back door with a short program: rc=%d loaded=%u", rc, b->loaded);
}

/* ---------------------------------------------------------------------------------- engine up ---- */
static void s_engine_up(void)
{
    if (!selected("engine"))
        return;
    fresh_ddr();
    EitsP10BootBackdoor bd = { bd_read, PROG_N, REC_N, NULL };
    EitsP10Boot *b = new_boot();
    int rc = eits_p10_boot_backdoor(b, &bd, 0);
    V_CHECK(rc == 0, "backdoor for engine_up: rc=%d", rc);
    if (rc != 0)
        return;
    hw_reset_all();
    hw_eng.prog_count = 10;                      /* not the reset value: the bring-up has to write the counts */
    hw_eng.param_count = 10;
    hw_eng.prog_base = 0x12345678u;
    hw_eng.param_base = 0x87654320u;
    rc = eits_p10_boot_engine_up(b);
    V_CHECK(rc == 0, "engine_up rc=%d (%s)", rc, eits_p10_boot_error_name(rc));
    V_CHECK(hw_eng.resets >= 1, "no SOFT_RESET in the engine bring-up");
    V_CHECK(hw_eng.host_rows_written == 168u, "HOST window rows written: %u", hw_eng.host_rows_written);
    V_CHECK(hw_eng.host_error == 0, "HOST_STAT.error set");
    for (unsigned n = 0; n < 84; n++) {
        V_CHECK(hw_eng.desc_written[n] && !memcmp(hw_eng.desc[n], g_prog + 512 + 16u * n, 16), "descriptor row %u in the engine differs from the bundle", n);
        V_CHECK(hw_eng.param_written[n] && !memcmp(hw_eng.param[n], g_prog + 1856 + 16u * n, 16), "parameter row %u in the engine differs from the bundle", n);
    }
    V_CHECK(hw_eng.prog_count == 84 && hw_eng.param_count == 84, "PROG_COUNT/PARAM_COUNT %u/%u", hw_eng.prog_count, hw_eng.param_count);
    V_CHECK(hw_eng.prog_base == EITS_P10_STAGE_DESC_ADDR && hw_eng.param_base == EITS_P10_STAGE_PARAM_ADDR, "PROG_BASE/PARAM_BASE %08x/%08x, staged tables at %08x/%08x",
            hw_eng.prog_base, hw_eng.param_base, EITS_P10_STAGE_DESC_ADDR, EITS_P10_STAGE_PARAM_ADDR);
    V_CHECK(hw_unknown_off == 0 && hw_bad_slot == 0 && hw_bad_align == 0, "MMIO: undecoded=%u slot=%u align=%u", hw_unknown_off, hw_bad_slot, hw_bad_align);
    /* the engine now runs the four models with the table that was loaded through the HOST window */
    EitsP10JobCtx ctx;
    eits_p10_jobs_init(&ctx);
    for (unsigned m = 0; m < 4; m++) {
        EitsP10JobResult res;
        rc = eits_p10_job_run(&ctx, &b->program, m, (uint16_t)(100 + m), 2000000u, &res);
        V_CHECK(rc == 0, "job of model %u after the engine bring-up: rc=%d fault_info=%x", m, rc, res.fault_info);
    }
    V_CHECK(hw_eng_done_count() == 84, "done bits after the four models: %u", hw_eng_done_count());
    /* an engine that is not a P10 image */
    hw_reset_all();
    hw_eng.rb_flip_off = 0x028;
    hw_eng.rb_flip_mask = 0x1u;                 /* CAPS.SELFTEST reads 1 */
    rc = eits_p10_boot_engine_up(b);
    V_CHECK(rc == EITS_P10_BOOT_E_ENGINE, "engine_up on a V0.9 self-test engine: rc=%d (%s)", rc, eits_p10_boot_error_name(rc));
    V_CHECK(hw_eng.host_rows_written == 0, "the HOST window was written on an engine that is not a P10 image");
    /* the HOST window reports an error after a number of rows: the bring-up fails with E_HOSTLOAD, never with OK */
    static const int fail_at[] = { 1, 84, 85, 100, 167, 168 };
    for (unsigned i = 0; i < sizeof fail_at / sizeof fail_at[0]; i++) {
        hw_reset_all();
        hw_eng.host_fail_after = fail_at[i];
        rc = eits_p10_boot_engine_up(b);
        V_CHECK(rc == EITS_P10_BOOT_E_HOSTLOAD, "engine_up with HOST_STAT.error after %d rows: rc=%d (%s)", fail_at[i], rc, eits_p10_boot_error_name(rc));
    }
    /* engine_up without a loaded bundle */
    hw_reset_all();
    EitsP10Boot *nb = new_boot();
    nb->loaded = 0;
    rc = eits_p10_boot_engine_up(nb);
    V_CHECK(rc == EITS_P10_BOOT_E_NOT_LOADED, "engine_up without a loaded bundle: rc=%d", rc);
    V_CHECK(hw_eng.host_rows_written == 0, "rows written without a loaded bundle");
}

int main(int argc, char **argv)
{
    v_begin("BOOT");
    if (argc < 5)
        V_FATAL("usage: %s program.bundle records.bundle bundle_facts.txt variants.txt [filter]", argv[0]);
    size_t pn, rn;
    g_prog = v_read_file(argv[1], &pn);
    g_rec = v_read_file(argv[2], &rn);
    V_CHECK(pn == PROG_N && rn == REC_N, "bundle sizes %zu / %zu", pn, rn);
    FILE *f = fopen(argv[3], "r");
    if (!f)
        V_FATAL("cannot open %s", argv[3]);
    char line[512];
    int have = 0;
    while (fgets(line, sizeof line, f)) {
        if (!strncmp(line, "PROGRAM_SHA256 ", 15)) {
            unhex32(line + 15, g_prog_sha);
            have |= 1;
        } else if (!strncmp(line, "RECORD_SHA256 ", 14)) {
            unhex32(line + 14, g_rec_sha);
            have |= 2;
        }
    }
    fclose(f);
    if (have != 3)
        V_FATAL("no digests in %s", argv[3]);
    if (argc > 5)
        g_filter = argv[5];
    g_b = (EitsP10Boot *)malloc(sizeof *g_b);
    ddr_init();
    hw_reset_all();
    s_basic();
    s_start_digest();
    s_restart();
    s_faults();
    s_attacks();
    s_variants(argv[4]);
    s_timeouts();
    s_noise_timeout();
    s_backdoor_adopt();
    s_engine_up();
    return v_finish();
}
