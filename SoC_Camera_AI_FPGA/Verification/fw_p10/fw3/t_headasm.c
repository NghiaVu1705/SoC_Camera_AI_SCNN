/*
 * t_headasm.c - verification of src/eits_p10_headasm.c (F6-07, fragment reassembly, Spec D.8) on an independent model of
 * the output ring and of the AHB64 bridge.  Usage: t_headasm <vector dir> [quick]
 *
 * Ring model (this file): payload written first, head last, the write counter moves after the head (the commit); the
 * engine waits when 32 + padded bytes do not fit; ACK releases bytes and poisons them (use-after-ACK shows up as a CRC
 * error); every ACK must be exactly the size of the oldest unreleased record; every bridge read must lie inside the
 * committed region of the ring and nothing may be written to the ring.  Streams: valid.manifest (golden heads in several
 * orders, synthetic geometries), fill.manifest (ring exactly full), fuzz.manifest (mutated streams with the verdict of the
 * reference acceptor).  Verdicts: ok / reject at record N (records ACKed before the first error) / incomplete.
 */
#include "fw3_check.h"
#include "fw3_bus.h"
#include "fw3_manifest.h"

#include "eits_p10_headasm.h"

#define RING_BASE 0x10300000u
#define HEAP_BASE 0x10000000u
#define HEAP_BYTES 0x200000u
#define QN 32768u

static uint32_t crc32_c(const uint8_t *d, size_t n)
{
    uint32_t c = 0xFFFFFFFFu;
    for (size_t i = 0; i < n; i++) {
        c ^= d[i];
        for (int k = 0; k < 8; k++)
            c = (c >> 1) ^ ((c & 1u) ? 0xEDB88320u : 0u);
    }
    return ~c;
}

/* ------------------------------------------------------------------------------------------------ ring model */
typedef struct {
    uint8_t *mem;
    uint32_t base, size;
    uint32_t wr, rd;            /* the CSR view: monotonic 32-bit byte counters */
    uint32_t woff, roff;        /* ring offsets */
    uint32_t *q;                /* sizes of the records written and not yet released */
    unsigned qh, qt;
    unsigned long acks, bad_acks;
    uint64_t acked_bytes, written_bytes;
    uint32_t max_used;
    int capped;                 /* report at most avail_cap bytes (partial commit model) */
    uint32_t avail_cap;
    int forced;                 /* report forced_avail whatever the counters say (a broken CSR) */
    uint32_t forced_avail;
} Ring;

static Ring g_ring;

static uint32_t ring_used(const Ring *r) { return r->wr - r->rd; }
static uint32_t ring_avail(void *c)
{
    Ring *r = (Ring *)c;
    uint32_t u = ring_used(r);
    if (r->forced)
        return r->forced_avail;
    return (r->capped && u > r->avail_cap) ? r->avail_cap : u;
}

static void ring_ack(void *c, uint32_t n)
{
    Ring *r = (Ring *)c;
    r->acks++;
    if (r->qh == r->qt) {
        r->bad_acks++;
        return;
    }
    uint32_t want = r->q[r->qt % QN];
    if (n != want) {
        r->bad_acks++;
        return;                   /* the stream is lost anyway; nothing is released */
    }
    for (uint32_t i = 0; i < n; i++)
        r->mem[(r->roff + i) % r->size] = 0xA5;          /* the engine reuses the space */
    r->roff = (r->roff + n) % r->size;
    r->rd += n;
    r->acked_bytes += n;
    r->qt++;
}

static int ring_put(Ring *r, const uint8_t *wire, uint32_t total)
{
    uint32_t used = ring_used(r);
    if (r->size - used < total)
        return 0;                                        /* engine backpressure: waits */
    for (uint32_t i = 32; i < total; i++)
        r->mem[(r->woff + i) % r->size] = wire[i];       /* payload first (wrapping with the ring) */
    for (uint32_t i = 0; i < 32; i++)
        r->mem[(r->woff + i) % r->size] = wire[i];       /* head last: the commit marker */
    r->woff = (r->woff + total) % r->size;
    r->wr += total;
    r->q[r->qh % QN] = total;
    r->qh++;
    r->written_bytes += total;
    if (ring_used(r) > r->max_used)
        r->max_used = ring_used(r);
    return 1;
}

/* every bus access of the firmware: reads inside the committed region only, no writes to the ring */
static int ring_hook(void *c, uintptr_t a, int wr)
{
    Ring *r = (Ring *)c;
    if (a >= r->base && a < (uintptr_t)r->base + r->size) {
        if (wr)
            return 1;
        uint32_t off = (uint32_t)(a - r->base);
        uint32_t rel = (off + r->size - r->roff) % r->size;
        return rel >= ring_avail(r);
    }
    return 0;
}

/* ------------------------------------------------------------------------------------------------ run one stream */
typedef struct {
    uint32_t ring_size, start_off, counter0;
    int mode;           /* 0 eager, 1 lazy (poll when blocked/at end), 2 random, 3 every 3 */
    int dst_mode;       /* 0 local, 1 DDR (bridge model), 2 none (sink only) */
    int sink;           /* install a sink as well */
} Cfg;

typedef struct {
    int status, complete, deadlock;
    unsigned accepted;
    unsigned long acks, bad_acks, bus_err, hook_bad, sink_calls, sink_bad;
    uint64_t acked_bytes, written_bytes;
    uint32_t max_avail, max_used;
    unsigned bad_heads;
    unsigned long rd, wr;
} Res;

typedef struct { char name[160]; uint8_t *data; size_t len; } TCache;
static TCache g_tc[256];
static unsigned g_ntc;
static const uint8_t *tensor(const char *dir, const char *name, size_t *len)
{
    for (unsigned i = 0; i < g_ntc; i++)
        if (strcmp(g_tc[i].name, name) == 0) {
            *len = g_tc[i].len;
            return g_tc[i].data;
        }
    char p[600];
    snprintf(p, sizeof p, "%s/%s", dir, name);
    TCache *t = &g_tc[g_ntc++ % 256u];
    free(t->data);
    snprintf(t->name, sizeof t->name, "%s", name);
    t->data = fw3_slurp(p, &t->len);
    *len = t->len;
    return t->data;
}

typedef struct { unsigned long calls, bad; } SinkCtx;
static void sink_fn(void *ctx, const EitsHeadRecord *r, const EitsHeadGeometry *g, const uint8_t *payload)
{
    SinkCtx *s = (SinkCtx *)ctx;
    s->calls++;
    uint8_t pad[6208];
    uint32_t bl = r->byte_len;
    if (bl == 0 || bl > 6144 || g->lanes * g->pixels * 4u != bl) {
        s->bad++;
        return;
    }
    memcpy(pad, payload, bl);
    memset(pad + bl, 0, ((bl + 31u) & ~31u) - bl);
    if (crc32_c(pad, (bl + 31u) & ~31u) != r->crc32)
        s->bad++;
}

static uint32_t cover_ref(uint32_t C, uint32_t H, uint32_t W)
{
    uint32_t groups = (C + 11u) / 12u;
    uint64_t bits = (uint64_t)groups * H * W;
    return (uint32_t)((bits + 7u) / 8u);
}

static Res run_stream(const char *dir, const MStream *s, const uint8_t *blob, const Cfg *cfg)
{
    Res res;
    memset(&res, 0, sizeof res);
    bus_unmap_all();
    bus_clear_counters();
    g_bus.hook = NULL;
    memset(&g_ring, 0, sizeof g_ring);
    static uint32_t qbuf[QN];
    g_ring.q = qbuf;
    g_ring.base = RING_BASE;
    g_ring.size = cfg->ring_size;
    g_ring.mem = bus_map(RING_BASE, cfg->ring_size, "ring");
    for (uint32_t i = 0; i < cfg->ring_size; i++)
        g_ring.mem[i] = (uint8_t)(0x30u + (i * 131u));            /* stale data, not zeros */
    uint8_t *heap = bus_map(HEAP_BASE, HEAP_BYTES, "heap");
    g_ring.woff = g_ring.roff = cfg->start_off;
    g_ring.wr = g_ring.rd = cfg->counter0;
    g_bus.hook = ring_hook;
    g_bus.hook_ctx = &g_ring;

    static EitsHeadAsm a;
    EitsHeadRing ops = { ring_avail, ring_ack, &g_ring };
    int rc = eits_p10_headasm_init(&a, RING_BASE, cfg->ring_size, &ops);
    CHECK(rc == 0, "%s: init rc=%d (ring %u)", s->name, rc, cfg->ring_size);
    rc = eits_p10_headasm_ring_seek(&a, cfg->start_off);
    CHECK(rc == 0, "%s: seek rc=%d", s->name, rc);
    rc = eits_p10_headasm_begin(&a, s->frame, (uint8_t)s->model);
    CHECK(rc == 0, "%s: begin rc=%d", s->name, rc);

    int32_t *loc[4] = { NULL, NULL, NULL, NULL };
    uint8_t *cover[4] = { NULL, NULL, NULL, NULL };
    uint32_t ddr_off[4] = { 0, 0, 0, 0 };
    uint32_t cur = 0;
    SinkCtx sc[4];
    memset(sc, 0, sizeof sc);
    for (unsigned h = 0; h < s->nheads; h++) {
        const MHead *mh = &s->head[h];
        uint32_t bytes = 4u * mh->C * mh->H * mh->W;
        uint32_t cb = eits_p10_headasm_cover_bytes(mh->C, mh->H, mh->W);
        CHECK(cb >= cover_ref(mh->C, mh->H, mh->W) && cb < cover_ref(mh->C, mh->H, mh->W) + 8u,
              "%s: cover_bytes(%u,%u,%u)=%u, one bit per (group,pixel) = %u bytes", s->name, mh->C, mh->H, mh->W, cb,
              cover_ref(mh->C, mh->H, mh->W));
        cover[h] = (uint8_t *)malloc(cb + 8u);
        memset(cover[h], 0xFF, cb);                           /* the reader must clear it */
        EitsHeadExpect e;
        memset(&e, 0, sizeof e);
        e.node_id = (uint8_t)mh->node;
        e.C = (uint16_t)mh->C; e.H = (uint16_t)mh->H; e.W = (uint16_t)mh->W;
        e.cover = cover[h];
        e.cover_bytes = cb;
        e.dst_bytes = bytes;
        if (cfg->dst_mode == 0) {
            loc[h] = (int32_t *)malloc(bytes);
            memset(loc[h], 0x5A, bytes);
            e.dst = loc[h];
        } else if (cfg->dst_mode == 1) {
            ddr_off[h] = cur;
            cur += (bytes + 63u) & ~63u;
            if (cur > HEAP_BYTES) {
                printf("FW3: heap window too small\n");
                exit(3);
            }
            memset(heap + ddr_off[h], 0x5A, bytes);
            e.dst = (void *)(uintptr_t)(HEAP_BASE + ddr_off[h]);
        } else {
            e.dst = NULL;
            e.dst_bytes = 0;
        }
        if (cfg->dst_mode == 2 || cfg->sink) {
            e.sink = sink_fn;
            e.sink_ctx = &sc[h];
        }
        rc = eits_p10_headasm_expect(&a, &e);
        CHECK(rc == 0, "%s: expect head %u rc=%d", s->name, h, rc);
    }

    unsigned next = 0, guard = 0;
    int n = 0;
    while (guard++ < 8u * s->nrecs + 64u) {
        int blocked = 0, wrote = 0;
        unsigned burst = cfg->mode == 0 ? 1u : cfg->mode == 1 ? 1000000u : cfg->mode == 2 ? 1u + rndn(4) : 3u;
        while (burst && next < s->nrecs) {
            if (!ring_put(&g_ring, blob + s->rec[next].off, s->rec[next].len)) {
                blocked = 1;
                break;
            }
            next++;
            wrote++;
            burst--;
        }
        int all_written = (next == s->nrecs);
        int do_poll = 0;
        switch (cfg->mode) {
        case 0: do_poll = 1; break;
        case 1: do_poll = blocked || all_written; break;
        case 2: do_poll = blocked || all_written || rndn(3) == 0; break;
        default: do_poll = blocked || all_written || wrote >= 3; break;
        }
        n = 0;
        if (do_poll) {
            if (ring_used(&g_ring) > res.max_avail)
                res.max_avail = ring_used(&g_ring);
            n = eits_p10_headasm_poll(&a);
            if (n < 0)
                break;
            if (blocked && n == 0 && ring_used(&g_ring) > 0) {
                res.deadlock = 1;
                break;
            }
        }
        if (all_written && (ring_used(&g_ring) == 0 || (do_poll && n == 0)))
            break;
    }
    res.status = eits_p10_headasm_status(&a);
    res.complete = eits_p10_headasm_complete(&a);
    res.accepted = a.records;
    res.acks = g_ring.acks;
    res.bad_acks = g_ring.bad_acks;
    res.acked_bytes = g_ring.acked_bytes;
    res.written_bytes = g_ring.written_bytes;
    res.max_used = g_ring.max_used;
    res.bus_err = g_bus.err;
    res.hook_bad = g_bus.hook_bad;
    res.rd = g_bus.rd;
    res.wr = g_bus.wr;
    if (g_bus.err)
        printf("  bus: %s\n", g_bus.first_err);
    if (g_bus.hook_bad)
        printf("  bus: forbidden access at 0x%08lX (outside the committed ring region, or a write to the ring)\n",
               (unsigned long)g_bus.first_bad);
    for (unsigned h = 0; h < s->nheads; h++) {
        res.sink_calls += sc[h].calls;
        res.sink_bad += sc[h].bad;
        if (strcmp(s->verdict, "ok") == 0 && strcmp(s->head[h].tfile, "-") != 0 && cfg->dst_mode != 2) {
            size_t n;
            const uint8_t *t = tensor(dir, s->head[h].tfile, &n);
            uint32_t bytes = 4u * s->head[h].C * s->head[h].H * s->head[h].W;
            const uint8_t *got = cfg->dst_mode == 0 ? (const uint8_t *)loc[h] : heap + ddr_off[h];
            if (n != bytes || memcmp(got, t, bytes) != 0)
                res.bad_heads++;
        }
        free(loc[h]);
        free(cover[h]);
    }
    return res;
}

static void judge(const MStream *s, const Cfg *cfg, const Res *r)
{
    char tag[300];
    snprintf(tag, sizeof tag, "%s [ring %u off %u mode %d dst %d]", s->name, cfg->ring_size, cfg->start_off, cfg->mode,
             cfg->dst_mode);
    uint64_t sum_first = 0, sum_all = 0;
    for (unsigned i = 0; i < s->nrecs; i++) {
        sum_all += s->rec[i].len;
        if (i < s->consumed)
            sum_first += s->rec[i].len;
    }
    CHECK(r->bus_err == 0, "%s: %lu AHB errors (sub-word / misaligned / unmapped access)", tag, r->bus_err);
    CHECK(r->hook_bad == 0, "%s: %lu accesses outside the committed ring region", tag, r->hook_bad);
    CHECK(r->bad_acks == 0, "%s: %lu ACKs that are not the size of the oldest record", tag, r->bad_acks);
    CHECK(!r->deadlock, "%s: firmware refused to consume while the ring was full (deadlock)", tag);
    if (strcmp(s->verdict, "ok") == 0) {
        CHECK(r->status == 0, "%s: status %d (%s), want 0", tag, r->status, eits_p10_headasm_error_name(r->status));
        CHECK(r->complete == 1, "%s: not complete", tag);
        CHECK(r->accepted == s->nrecs, "%s: accepted %u of %u records", tag, r->accepted, s->nrecs);
        CHECK(r->acked_bytes == sum_all, "%s: ACKed %llu bytes, stream is %llu", tag, (unsigned long long)r->acked_bytes,
              (unsigned long long)sum_all);
        CHECK(r->acks == s->nrecs, "%s: %lu ACKs for %u records", tag, r->acks, s->nrecs);
        CHECK(r->bad_heads == 0, "%s: %u heads differ from the tensor", tag, r->bad_heads);
        CHECK(r->max_used <= cfg->ring_size, "%s: ring over-full", tag);
        if (cfg->dst_mode == 2 || r->sink_calls) {
            CHECK(r->sink_calls == s->nrecs, "%s: sink called %lu times for %u records", tag, r->sink_calls, s->nrecs);
            CHECK(r->sink_bad == 0, "%s: %lu sink payloads with a wrong CRC/geometry", tag, r->sink_bad);
        }
    } else if (strcmp(s->verdict, "reject") == 0) {
        CHECK(r->status < 0, "%s: stream must be rejected (oracle: error at record %u), firmware status %d complete=%d accepted=%u",
              tag, s->consumed, r->status, r->complete, r->accepted);
        CHECK(r->accepted == s->consumed, "%s: accepted %u records before the error, oracle says %u (status %d %s)", tag,
              r->accepted, s->consumed, r->status, eits_p10_headasm_error_name(r->status));
        CHECK(r->acked_bytes == sum_first, "%s: ACKed %llu bytes, oracle says %llu (the bad record must not be ACKed)", tag,
              (unsigned long long)r->acked_bytes, (unsigned long long)sum_first);
        CHECK(r->acks == s->consumed, "%s: %lu ACK calls, oracle says %u", tag, r->acks, s->consumed);
        if (strcmp(s->code, "-") != 0)
            CHECK(strcmp(eits_p10_headasm_error_name(r->status), s->code) == 0, "%s: error %s, the defined code for this fault is %s", tag,
                  eits_p10_headasm_error_name(r->status), s->code);
    } else {
        CHECK(r->status == 0, "%s: incomplete stream is not an error, status %d (%s)", tag, r->status,
              eits_p10_headasm_error_name(r->status));
        CHECK(r->complete == 0, "%s: incomplete stream reported complete", tag);
        CHECK(r->accepted == s->nrecs && r->acked_bytes == sum_all, "%s: records accepted %u/%u", tag, r->accepted, s->nrecs);
    }
}

static int is_pow2(uint32_t v) { return v && !(v & (v - 1u)); }

static void pick_cfg(Cfg *c, unsigned k, int golden)
{
    static const uint32_t sizes[] = { 8192, 6176, 6208, 12288, 65536, 100000, 1u << 20, 16384 };
    c->ring_size = sizes[rndn(8)];
    unsigned kind = rndn(5);
    c->start_off = kind == 0 ? 0u : kind == 1 ? c->ring_size - 32u : kind == 2 ? c->ring_size - 64u : 32u * rndn(c->ring_size / 32u);
    c->mode = (int)rndn(4);
    c->dst_mode = (int)rndn(3);
    c->sink = (int)rndn(2);
    c->counter0 = c->start_off;
    if (is_pow2(c->ring_size) && rndn(2))
        c->counter0 = (uint32_t)(0u - (1u + rndn(9)) * c->ring_size) + c->start_off;      /* counters cross 2^32 */
    if (golden) {
        static const Cfg fixed[] = {
            { 8192, 8160, 8160, 1, 1, 0 },        /* head in the last 32 B, payload wraps to offset 0, ring fills up */
            { 1u << 20, 0, 0, 1, 0, 0 },          /* the design's ring, consumer asleep */
            { 6176, 4000, 4000, 2, 0, 1 },        /* smallest legal ring, random polling, sink too */
            { 65536, 65504, 65504, 0, 1, 0 },
            { 100000, 32, 32, 2, 2, 0 },          /* ring size that is not a power of two, sink only */
            { 12288, 12224, 12224, 3, 0, 0 },
            { 8192, 8160, 0u - 3u * 8192u + 8160u, 2, 1, 1 },    /* the 32-bit counters cross 2^32 */
            { 1u << 20, (1u << 20) - 32000u, (1u << 20) - 32000u, 0, 0, 0 },
        };
        *c = fixed[k % 8u];
    }
}

static void run_manifest(const char *dir, const char *manifest, const char *binname, unsigned cfgs_per_stream, int golden_fixed,
                         const char *label)
{
    char p[600];
    snprintf(p, sizeof p, "%s/%s", dir, manifest);
    MSet set = manifest_load(p);
    snprintf(p, sizeof p, "%s/%s", dir, binname);
    size_t blen;
    uint8_t *blob = fw3_slurp(p, &blen);
    unsigned long runs = 0, rd = 0, wr = 0;
    unsigned long verdicts[3] = { 0, 0, 0 };
    for (unsigned si = 0; si < set.n; si++) {
        MStream *s = &set.s[si];
        unsigned reps = cfgs_per_stream;
        int golden = golden_fixed && strncmp(s->name, "golden_", 7) == 0;
        if (golden)
            reps = (strstr(s->name, "coarse") ? 6u : 8u);
        for (unsigned k = 0; k < reps; k++) {
            Cfg cfg;
            pick_cfg(&cfg, k, golden);
            Res r = run_stream(dir, s, blob, &cfg);
            judge(s, &cfg, &r);
            runs++;
            rd += r.rd;
            wr += r.wr;
        }
        verdicts[strcmp(s->verdict, "ok") == 0 ? 0 : strcmp(s->verdict, "reject") == 0 ? 1 : 2]++;
    }
    printf("t_headasm: %s: streams=%u runs=%lu (ok %lu / reject %lu / incomplete %lu) bridge reads=%lu writes=%lu\n", label,
           set.n, runs, verdicts[0], verdicts[1], verdicts[2], rd, wr);
}

/* ------------------------------------------------------------------------------------------------ targeted tests */
static void test_api_arguments(void)
{
    static EitsHeadAsm a;
    static Ring ring;
    static uint32_t qb[QN];
    ring.q = qb;
    ring.size = 8192;
    EitsHeadRing ops = { ring_avail, ring_ack, &ring };
    EitsHeadRing no_avail = { NULL, ring_ack, &ring }, no_ack = { ring_avail, NULL, &ring };
    CHECK(eits_p10_headasm_init(&a, RING_BASE, 8192, &ops) == 0, "init 8192");
    CHECK(eits_p10_headasm_init(&a, RING_BASE, 1u << 20, &ops) == 0, "init 1 MiB");
    CHECK(eits_p10_headasm_init(&a, RING_BASE, 6176, &ops) == 0, "init with the largest record size (32 + 6144)");
    CHECK(eits_p10_headasm_init(&a, RING_BASE, 6144, &ops) == EITS_HEADASM_E_ARG, "ring smaller than the largest record");
    CHECK(eits_p10_headasm_init(&a, RING_BASE, 0, &ops) == EITS_HEADASM_E_ARG, "ring size 0");
    CHECK(eits_p10_headasm_init(&a, RING_BASE, 8192 + 16, &ops) == EITS_HEADASM_E_ARG, "ring size not a multiple of 32");
    CHECK(eits_p10_headasm_init(&a, RING_BASE, 8191, &ops) == EITS_HEADASM_E_ARG, "ring size 8191");
    CHECK(eits_p10_headasm_init(NULL, RING_BASE, 8192, &ops) == EITS_HEADASM_E_ARG, "init(NULL)");
    CHECK(eits_p10_headasm_init(&a, RING_BASE, 8192, NULL) == EITS_HEADASM_E_ARG, "init without ring ops");
    CHECK(eits_p10_headasm_init(&a, RING_BASE, 8192, &no_avail) == EITS_HEADASM_E_ARG, "init without avail()");
    CHECK(eits_p10_headasm_init(&a, RING_BASE, 8192, &no_ack) == EITS_HEADASM_E_ARG, "init without ack()");
    CHECK(eits_p10_headasm_init(&a, RING_BASE, 8192, &ops) == 0, "re-init");
    {
        bus_unmap_all();
        bus_clear_counters();
        static Ring bad;
        static uint32_t bq[QN];
        memset(&bad, 0, sizeof bad);
        bad.q = bq; bad.base = RING_BASE; bad.size = 8192;
        bad.mem = bus_map(RING_BASE, 8192, "ring");
        EitsHeadRing bops = { ring_avail, ring_ack, &bad };
        /* the same for sink-only heads whose tensor does not fit 32 bits: the size check must not depend on a destination */
        static EitsHeadAsm sa;
        CHECK(eits_p10_headasm_init(&sa, RING_BASE, 8192, &bops) == 0 && eits_p10_headasm_begin(&sa, 1, 0) == 0, "reader for the sink test");
        EitsHeadExpect f;
        memset(&f, 0, sizeof f);
        f.node_id = 70; f.C = 4096; f.H = 4096; f.W = 256;      /* 4*C*H*W = 2^34 */
        f.dst = NULL; f.dst_bytes = 0; f.sink = sink_fn;
        static uint8_t small_cover[64];
        f.cover = small_cover; f.cover_bytes = 1u << 30;        /* claims a bitmap that does not exist: refused before it is cleared */
        CHECK(eits_p10_headasm_expect(&sa, &f) == EITS_HEADASM_E_ARG, "sink-only head of 2^34 bytes must be refused");
    }
    /* poll before begin */
    CHECK(eits_p10_headasm_poll(&a) == EITS_HEADASM_E_STATE, "poll without an open job is E_STATE");
    CHECK(eits_p10_headasm_complete(&a) == 0, "nothing armed is not complete");
    /* seek */
    CHECK(eits_p10_headasm_ring_seek(&a, 8192) == EITS_HEADASM_E_ARG, "seek == size");
    CHECK(eits_p10_headasm_ring_seek(&a, 16) == EITS_HEADASM_E_ARG, "seek not a multiple of 32");
    CHECK(eits_p10_headasm_ring_seek(&a, 0xFFFFFFE0u) == EITS_HEADASM_E_ARG, "seek far beyond");
    CHECK(eits_p10_headasm_ring_seek(&a, 8160) == 0, "seek to the last 32 B");
    CHECK(eits_p10_headasm_ring_seek(&a, 0) == 0, "seek 0");
    eits_p10_headasm_ring_reset(&a);
    /* begin */
    CHECK(eits_p10_headasm_begin(&a, 0x10000u, 0) == EITS_HEADASM_E_ARG, "frame_id above 16 bits");
    CHECK(eits_p10_headasm_begin(&a, 0xFFFFFFFFu, 0) == EITS_HEADASM_E_ARG, "frame_id 0xFFFFFFFF");
    CHECK(eits_p10_headasm_begin(&a, 1, 4) == EITS_HEADASM_E_ARG, "model 4");
    CHECK(eits_p10_headasm_begin(&a, 1, 255) == EITS_HEADASM_E_ARG, "model 255");
    CHECK(eits_p10_headasm_begin(&a, 0xFFFFu, 3) == 0, "frame 0xFFFF model 3");
    CHECK(eits_p10_headasm_begin(&a, 0, 0) == 0, "frame 0 model 0");
    /* expect */
    int32_t buf[3 * 4 * 5];
    uint8_t cov[64];
    EitsHeadExpect e;
    memset(&e, 0, sizeof e);
    e.node_id = 59; e.C = 3; e.H = 4; e.W = 5;
    e.dst = buf; e.dst_bytes = sizeof buf;
    e.cover = cov; e.cover_bytes = eits_p10_headasm_cover_bytes(3, 4, 5);
    CHECK(eits_p10_headasm_expect(&a, &e) == 0, "expect a 3x4x5 head");
    CHECK(eits_p10_headasm_expect(NULL, &e) == EITS_HEADASM_E_ARG, "expect(NULL a)");
    CHECK(eits_p10_headasm_expect(&a, NULL) == EITS_HEADASM_E_ARG, "expect(NULL e)");
    {
        EitsHeadExpect f = e;
        f.node_id = 60;
        f.dst_bytes = sizeof buf - 4u;
        CHECK(eits_p10_headasm_expect(&a, &f) == EITS_HEADASM_E_ARG, "dst one word short");
        f = e; f.node_id = 61; f.cover_bytes = e.cover_bytes - 1u;
        CHECK(e.cover_bytes < 2u || eits_p10_headasm_expect(&a, &f) == EITS_HEADASM_E_ARG, "coverage bitmap one byte short");
        f = e; f.node_id = 62; f.C = 0;
        CHECK(eits_p10_headasm_expect(&a, &f) == EITS_HEADASM_E_ARG, "C = 0");
        f = e; f.node_id = 63; f.H = 0;
        CHECK(eits_p10_headasm_expect(&a, &f) == EITS_HEADASM_E_ARG, "H = 0");
        f = e; f.node_id = 64; f.W = 0;
        CHECK(eits_p10_headasm_expect(&a, &f) == EITS_HEADASM_E_ARG, "W = 0");
        f = e; f.node_id = 65; f.cover = NULL;
        CHECK(eits_p10_headasm_expect(&a, &f) == EITS_HEADASM_E_ARG, "no coverage buffer");
        f = e; f.node_id = 66; f.dst = (uint8_t *)buf + 2;
        CHECK(eits_p10_headasm_expect(&a, &f) == EITS_HEADASM_E_ARG, "destination not 4-byte aligned");
        f = e; f.node_id = 67; f.dst = NULL; f.dst_bytes = 0; f.sink = sink_fn;
        CHECK(eits_p10_headasm_expect(&a, &f) == 0, "no store, sink only");
    }
    /* integer overflow of 4*C*H*W / cover size must be refused, never wrapped */
    {
        EitsHeadExpect f = e;
        f.node_id = 70; f.C = 4096; f.H = 4096; f.W = 256; f.dst_bytes = 0u;            /* 4*C*H*W = 2^34 = 0 mod 2^32 */
        f.cover_bytes = 1u << 30;
        CHECK(eits_p10_headasm_expect(&a, &f) == EITS_HEADASM_E_ARG, "4*C*H*W = 2^34 wraps to 0 in 32 bits");
        f.C = 65535; f.H = 65535; f.W = 65535; f.dst_bytes = 0xFFFFFFFFu; f.cover_bytes = 0xFFFFFFFFu;
        CHECK(eits_p10_headasm_expect(&a, &f) == EITS_HEADASM_E_ARG, "C=H=W=65535");
        f.C = 3; f.H = 65535; f.W = 65535; f.dst_bytes = (uint32_t)(4ull * 3 * 65535 * 65535); f.cover_bytes = 1u << 30;
        CHECK(eits_p10_headasm_expect(&a, &f) == EITS_HEADASM_E_ARG, "3x65535x65535: size wraps in 32 bits");
        uint32_t cb = eits_p10_headasm_cover_bytes(65535, 65535, 65535);
        printf("t_headasm: observation: cover_bytes(65535,65535,65535) = %u\n", cb);
    }
    /* the number of heads is bounded */
    {
        EitsHeadAsm *b = (EitsHeadAsm *)calloc(1, sizeof *b);
        CHECK(eits_p10_headasm_init(b, RING_BASE, 8192, &ops) == 0 && eits_p10_headasm_begin(b, 1, 0) == 0, "second reader");
        unsigned okc = 0;
        int last = 0;
        for (unsigned k = 0; k < 8; k++) {
            EitsHeadExpect f = e;
            f.node_id = (uint8_t)(100 + k);
            last = eits_p10_headasm_expect(b, &f);
            okc += (last == 0);
        }
        CHECK(okc == EITS_HEADASM_MAX_HEADS, "exactly %u heads can be armed, got %u", EITS_HEADASM_MAX_HEADS, okc);
        CHECK(last == EITS_HEADASM_E_ARG, "arming one head too many is E_ARG");
        /* arming the same node twice */
        CHECK(eits_p10_headasm_begin(b, 1, 0) == 0, "begin clears the slots");
        EitsHeadExpect f = e;
        f.node_id = 7;
        CHECK(eits_p10_headasm_expect(b, &f) == 0, "arm node 7");
        int dup = eits_p10_headasm_expect(b, &f);
        CHECK(dup == EITS_HEADASM_E_ARG, "the same node armed twice must be refused (it could never complete), got %d", dup);
        free(b);
    }
    /* error names */
    {
        const char *seen[20];
        unsigned n = 0;
        for (int code = 0; code >= -17; code--) {
            const char *nm = eits_p10_headasm_error_name(code);
            CHECK(nm != NULL && nm[0] != '\0', "error_name(%d) is non-empty", code);
            if (nm) {
                for (unsigned k = 0; k < n; k++)
                    CHECK(strcmp(seen[k], nm) != 0, "error_name(%d) = %s duplicates another code", code, nm);
                seen[n++] = nm;
            }
        }
        CHECK(eits_p10_headasm_error_name(-99) != NULL && eits_p10_headasm_error_name(5) != NULL, "unknown codes have a name too");
    }
}

/* a sticky error stays until begin(); begin() clears it and keeps the ring position */
static void test_error_sticky_and_recovery(const char *dir)
{
    char p[600];
    snprintf(p, sizeof p, "%s/valid.manifest", dir);
    MSet set = manifest_load(p);
    snprintf(p, sizeof p, "%s/valid.bin", dir);
    size_t bl;
    uint8_t *blob = fw3_slurp(p, &bl);
    MStream *plate = NULL, *helmet = NULL;
    for (unsigned i = 0; i < set.n; i++) {
        if (!plate && strcmp(set.s[i].name, "golden_plate_case00_natural") == 0) plate = &set.s[i];
        if (!helmet && strcmp(set.s[i].name, "golden_helmet_case00_natural") == 0) helmet = &set.s[i];
    }
    CHECK(plate && helmet, "golden plate/helmet streams present");
    if (!plate || !helmet)
        return;
    /* job 1: plate with a corrupt payload in record 2 -> error at record 2, records 0..1 ACKed;
     * recovery: ring reset (SOFT_RESET model), job 2 (helmet) completes on the same reader */
    bus_unmap_all();
    bus_clear_counters();
    static Ring ring;
    static uint32_t qb[QN];
    memset(&ring, 0, sizeof ring);
    ring.q = qb;
    ring.base = RING_BASE;
    ring.size = 16384;
    ring.mem = bus_map(RING_BASE, 16384, "ring");
    g_bus.hook = ring_hook;
    g_bus.hook_ctx = &ring;
    static EitsHeadAsm a;
    EitsHeadRing ops = { ring_avail, ring_ack, &ring };
    CHECK(eits_p10_headasm_init(&a, RING_BASE, 16384, &ops) == 0, "init");
    CHECK(eits_p10_headasm_begin(&a, plate->frame, (uint8_t)plate->model) == 0, "begin plate");
    static int32_t dst[10 * 16 * 24];
    uint8_t cov[256];
    EitsHeadExpect e;
    memset(&e, 0, sizeof e);
    e.node_id = (uint8_t)plate->head[0].node; e.C = 10; e.H = 16; e.W = 24;
    e.dst = dst; e.dst_bytes = sizeof dst; e.cover = cov; e.cover_bytes = eits_p10_headasm_cover_bytes(10, 16, 24);
    CHECK(eits_p10_headasm_expect(&a, &e) == 0, "expect plate");
    uint8_t *bad = (uint8_t *)malloc(plate->rec[2].len);
    memcpy(bad, blob + plate->rec[2].off, plate->rec[2].len);
    bad[32 + 100] ^= 0x04;
    for (unsigned i = 0; i < plate->nrecs; i++)
        CHECK(ring_put(&ring, i == 2 ? bad : blob + plate->rec[i].off, plate->rec[i].len), "put %u", i);
    int n = eits_p10_headasm_poll(&a);
    CHECK(n == EITS_HEADASM_E_CRC, "corrupt payload -> E_CRC (got %d %s)", n, eits_p10_headasm_error_name(n));
    CHECK(a.records == 2 && ring.acks == 2, "records before the bad one are ACKed (%u records, %lu ACKs)", a.records, ring.acks);
    CHECK(eits_p10_headasm_poll(&a) == EITS_HEADASM_E_CRC, "the error is sticky");
    CHECK(eits_p10_headasm_status(&a) == EITS_HEADASM_E_CRC, "status shows it");
    CHECK(ring.acks == 2, "nothing is ACKed after the error");
    CHECK(eits_p10_headasm_complete(&a) == 0, "an errored job is never complete");
    /* SOFT_RESET: the ring is emptied by the engine side, the reader is re-seated */
    ring.wr = ring.rd = 0; ring.woff = ring.roff = 0; ring.qh = ring.qt = 0;
    eits_p10_headasm_ring_reset(&a);
    CHECK(eits_p10_headasm_begin(&a, helmet->frame, (uint8_t)helmet->model) == 0, "begin clears the error");
    CHECK(eits_p10_headasm_status(&a) == 0, "status cleared");
    int32_t hd[3];
    uint8_t hcov[16];
    memset(&e, 0, sizeof e);
    e.node_id = (uint8_t)helmet->head[0].node; e.C = 3; e.H = 1; e.W = 1;
    e.dst = hd; e.dst_bytes = sizeof hd; e.cover = hcov; e.cover_bytes = eits_p10_headasm_cover_bytes(3, 1, 1);
    CHECK(eits_p10_headasm_expect(&a, &e) == 0, "expect helmet");
    CHECK(ring_put(&ring, blob + helmet->rec[0].off, helmet->rec[0].len), "put helmet");
    n = eits_p10_headasm_poll(&a);
    CHECK(n == 1 && eits_p10_headasm_complete(&a) == 1, "helmet job completes after the recovery (poll %d)", n);
    CHECK(eits_p10_headasm_head_complete(&a, e.node_id) == 1, "head_complete(node)");
    CHECK(eits_p10_headasm_head_complete(&a, 200) == 0, "head_complete(unknown node)");
    size_t tl;
    const uint8_t *t = tensor(dir, helmet->head[0].tfile, &tl);
    CHECK(tl == 12 && memcmp(t, hd, 12) == 0, "helmet logits reassembled");
    CHECK(g_bus.err == 0 && g_bus.hook_bad == 0, "no bus violations in the recovery test");
    free(bad);
}

/* the ring reports less than a whole record committed: nothing may be read beyond it and nothing ACKed */
static void test_partial_commit(const char *dir)
{
    char p[600];
    snprintf(p, sizeof p, "%s/valid.manifest", dir);
    MSet set = manifest_load(p);
    snprintf(p, sizeof p, "%s/valid.bin", dir);
    size_t bl;
    uint8_t *blob = fw3_slurp(p, &bl);
    MStream *pl = NULL;
    for (unsigned i = 0; i < set.n; i++)
        if (!pl && strcmp(set.s[i].name, "golden_plate_case00_natural") == 0) pl = &set.s[i];
    if (!pl)
        return;
    static const uint32_t caps[] = { 0, 1, 31, 32, 33, 5151, 5152, 5183 };
    for (unsigned k = 0; k < sizeof caps / 4; k++) {
        bus_unmap_all();
        bus_clear_counters();
        static Ring ring;
        static uint32_t qb[QN];
        memset(&ring, 0, sizeof ring);
        ring.q = qb; ring.base = RING_BASE; ring.size = 16384;
        ring.mem = bus_map(RING_BASE, 16384, "ring");
        g_bus.hook = ring_hook; g_bus.hook_ctx = &ring;
        static EitsHeadAsm a;
        EitsHeadRing ops = { ring_avail, ring_ack, &ring };
        eits_p10_headasm_init(&a, RING_BASE, 16384, &ops);
        eits_p10_headasm_begin(&a, pl->frame, (uint8_t)pl->model);
        static int32_t dst[10 * 16 * 24];
        uint8_t cov[256];
        EitsHeadExpect e;
        memset(&e, 0, sizeof e);
        e.node_id = (uint8_t)pl->head[0].node; e.C = 10; e.H = 16; e.W = 24;
        e.dst = dst; e.dst_bytes = sizeof dst; e.cover = cov; e.cover_bytes = eits_p10_headasm_cover_bytes(10, 16, 24);
        eits_p10_headasm_expect(&a, &e);
        ring_put(&ring, blob + pl->rec[0].off, pl->rec[0].len);          /* 32 + 5120 = 5152 bytes */
        ring.capped = 1;
        ring.avail_cap = caps[k];
        int n = eits_p10_headasm_poll(&a);
        int whole = caps[k] >= pl->rec[0].len;
        if (!whole) {
            /* eits_p10_headasm.h: E_RING = a record is longer than the bytes the ring reports committed; with fewer than 32 bytes no head is visible */
            int want = caps[k] < 32u ? 0 : EITS_HEADASM_E_RING;
            CHECK(n == want, "cap %u of a %u byte record: poll returned %d, want %d", caps[k], pl->rec[0].len, n, want);
            CHECK(ring.acks == 0 && a.records == 0, "cap %u: a partial record must not be consumed or ACKed", caps[k]);
        } else {
            CHECK(n == 1 && ring.acks == 1, "cap %u: the whole record is committed", caps[k]);
        }
        CHECK(g_bus.hook_bad == 0, "cap %u: read beyond the committed bytes (0x%08lX)", caps[k], (unsigned long)g_bus.first_bad);
        CHECK(g_bus.err == 0, "cap %u: bus error", caps[k]);
    }
}

/* a CSR value above the ring size cannot be right: even with a valid record in the ring nothing may be consumed */
static void test_avail_over(const char *dir)
{
    char p[600];
    snprintf(p, sizeof p, "%s/valid.manifest", dir);
    MSet set = manifest_load(p);
    snprintf(p, sizeof p, "%s/valid.bin", dir);
    size_t bl;
    uint8_t *blob = fw3_slurp(p, &bl);
    MStream *he = NULL;
    for (unsigned i = 0; i < set.n; i++)
        if (!he && strcmp(set.s[i].name, "golden_helmet_case00_natural") == 0) he = &set.s[i];
    if (!he)
        return;
    for (unsigned variant = 0; variant < 3; variant++) {
        bus_unmap_all();
        bus_clear_counters();
        static Ring ring;
        static uint32_t qb[QN];
        memset(&ring, 0, sizeof ring);
        ring.q = qb; ring.base = RING_BASE; ring.size = 8192;
        ring.mem = bus_map(RING_BASE, 8192, "ring");
        g_bus.hook = NULL;
        CHECK(ring_put(&ring, blob + he->rec[0].off, he->rec[0].len), "put helmet record");
        ring.forced = 1;
        ring.forced_avail = variant == 0 ? 8192u + 32u : variant == 1 ? 8192u * 2u : 0xFFFFFFFFu;     /* more than the ring can hold */
        EitsHeadRing ops = { ring_avail, ring_ack, &ring };
        static EitsHeadAsm a;
        int32_t t3[3];
        uint8_t c3[16];
        EitsHeadExpect e;
        memset(&e, 0, sizeof e);
        e.node_id = (uint8_t)he->head[0].node; e.C = 3; e.H = 1; e.W = 1; e.dst = t3; e.dst_bytes = 12; e.cover = c3;
        e.cover_bytes = eits_p10_headasm_cover_bytes(3, 1, 1);
        CHECK(eits_p10_headasm_init(&a, RING_BASE, 8192, &ops) == 0 && eits_p10_headasm_begin(&a, he->frame, (uint8_t)he->model) == 0 &&
                  eits_p10_headasm_expect(&a, &e) == 0, "reader for the avail test");
        int pn = eits_p10_headasm_poll(&a);
        CHECK(pn == EITS_HEADASM_E_RING && ring.acks == 0 && a.records == 0, "avail %u (> ring 8192) with a valid record present: poll %d, %lu ACKs", ring.forced_avail, pn, ring.acks);
        CHECK(g_bus.err == 0, "no bus error while refusing the CSR value");
    }
}

/* two jobs back to back on one reader: the ring position carries over, wrap included */
static void test_back_to_back_jobs(const char *dir)
{
    char p[600];
    snprintf(p, sizeof p, "%s/valid.manifest", dir);
    MSet set = manifest_load(p);
    snprintf(p, sizeof p, "%s/valid.bin", dir);
    size_t bl;
    uint8_t *blob = fw3_slurp(p, &bl);
    MStream *job[3] = { NULL, NULL, NULL };
    const char *names[3] = { "golden_plate_case01_natural", "golden_ocr_case00_group_major", "golden_helmet_case01_natural" };
    for (unsigned i = 0; i < set.n; i++)
        for (unsigned k = 0; k < 3; k++)
            if (!job[k] && strcmp(set.s[i].name, names[k]) == 0) job[k] = &set.s[i];
    for (unsigned k = 0; k < 3; k++)
        if (!job[k]) { CHECK(0, "stream %s missing", names[k]); return; }
    for (uint32_t rsz = 8192; rsz <= 16384; rsz += 8192) {
        for (uint32_t off = 0; off < rsz; off += rsz / 4u + 32u) {
            bus_unmap_all();
            bus_clear_counters();
            static Ring ring;
            static uint32_t qb[QN];
            memset(&ring, 0, sizeof ring);
            ring.q = qb; ring.base = RING_BASE; ring.size = rsz;
            ring.mem = bus_map(RING_BASE, rsz, "ring");
            ring.woff = ring.roff = off;
            g_bus.hook = ring_hook; g_bus.hook_ctx = &ring;
            static EitsHeadAsm a;
            EitsHeadRing ops = { ring_avail, ring_ack, &ring };
            eits_p10_headasm_init(&a, RING_BASE, rsz, &ops);
            eits_p10_headasm_ring_seek(&a, off);
            for (unsigned j = 0; j < 3; j++) {
                MStream *s = job[j];
                static int32_t dst[36 * 40 + 10 * 16 * 24 + 8];
                uint8_t cov[512];
                EitsHeadExpect e;
                memset(&e, 0, sizeof e);
                MHead *h = &s->head[0];
                e.node_id = (uint8_t)h->node; e.C = (uint16_t)h->C; e.H = (uint16_t)h->H; e.W = (uint16_t)h->W;
                e.dst = dst; e.dst_bytes = 4u * h->C * h->H * h->W; e.cover = cov;
                e.cover_bytes = eits_p10_headasm_cover_bytes(h->C, h->H, h->W);
                CHECK(eits_p10_headasm_begin(&a, s->frame, (uint8_t)s->model) == 0, "begin job %u", j);
                CHECK(eits_p10_headasm_expect(&a, &e) == 0, "expect job %u", j);
                unsigned i = 0;
                int guard = 0;
                while (i < s->nrecs && guard++ < 1000) {
                    while (i < s->nrecs && ring_put(&ring, blob + s->rec[i].off, s->rec[i].len)) i++;
                    CHECK(eits_p10_headasm_poll(&a) >= 0, "poll job %u ring %u off %u", j, rsz, off);
                }
                eits_p10_headasm_poll(&a);
                CHECK(eits_p10_headasm_complete(&a) == 1, "job %u complete (ring %u off %u)", j, rsz, off);
                size_t tl;
                const uint8_t *t = tensor(dir, h->tfile, &tl);
                CHECK(tl == e.dst_bytes && memcmp(t, dst, tl) == 0, "job %u tensor (ring %u off %u)", j, rsz, off);
            }
            CHECK(ring_used(&ring) == 0 && ring.qh == ring.qt, "everything ACKed after three jobs");
            CHECK(g_bus.err == 0 && g_bus.hook_bad == 0 && ring.bad_acks == 0, "bus clean in the back-to-back run");
        }
    }
}

/* a coarse-sized stream into the 1 MiB ring of the design with the consumer asleep until the end: avail reaches 930,240 */
static void test_full_ring_1mib(const char *dir)
{
    char p[600];
    snprintf(p, sizeof p, "%s/valid.manifest", dir);
    MSet set = manifest_load(p);
    snprintf(p, sizeof p, "%s/valid.bin", dir);
    size_t bl;
    uint8_t *blob = fw3_slurp(p, &bl);
    for (unsigned i = 0; i < set.n; i++) {
        MStream *s = &set.s[i];
        if (strcmp(s->name, "golden_coarse_case00_natural") != 0)
            continue;
        Cfg cfg = { 1u << 20, 0, 0, 1, 1, 0 };
        Res r = run_stream(dir, s, blob, &cfg);
        judge(s, &cfg, &r);
        CHECK(r.max_avail == 930240u, "a coarse pass leaves 930,240 B in the ring when nobody ACKs (Spec D.8): got %u", r.max_avail);
        printf("t_headasm: coarse pass in the 1 MiB ring: records=%u written=%llu B, bridge reads=%lu (%.1f words/record)\n",
               r.accepted, (unsigned long long)r.written_bytes, r.rd, (double)r.rd / (r.accepted ? r.accepted : 1u));
        /* second frame right behind the first on the same ring offset: wraps the 1 MiB ring */
        Cfg cfg2 = { 1u << 20, 1048576u - 32u * 1000u, 1048576u - 32u * 1000u, 0, 0, 0 };
        Res r2 = run_stream(dir, s, blob, &cfg2);
        judge(s, &cfg2, &r2);
        break;
    }
}

/* the harness itself can fail: a deliberately wrong expectation must be reported (negative control) */
static void test_harness_controls(const char *dir)
{
    char p[600];
    snprintf(p, sizeof p, "%s/valid.manifest", dir);
    MSet set = manifest_load(p);
    snprintf(p, sizeof p, "%s/valid.bin", dir);
    size_t bl;
    uint8_t *blob = fw3_slurp(p, &bl);
    MStream *s = NULL;
    for (unsigned i = 0; i < set.n; i++)
        if (!s && strcmp(set.s[i].name, "golden_plate_case00_natural") == 0) s = &set.s[i];
    if (!s)
        return;
    Cfg cfg = { 8192, 0, 0, 0, 0, 0 };
    /* (1) flip a payload bit in the stream while still declaring it ok: judge() must complain */
    uint8_t *bad = (uint8_t *)malloc(bl);
    memcpy(bad, blob, bl);
    bad[s->rec[1].off + 32 + 7] ^= 1;
    unsigned long e0 = g_errors, c0 = g_checks;
    g_quiet = 1;
    Res r = run_stream(dir, s, bad, &cfg);
    judge(s, &cfg, &r);
    g_quiet = 0;
    unsigned long caught = g_errors - e0;
    /* the failures are expected here: undo their effect on the global verdict, keep a note of the control */
    g_errors = e0;
    g_checks = c0 + 1;
    CHECK(caught > 0, "negative control 1: a corrupted stream declared 'ok' must be flagged by the harness");
    /* (2) the bridge model rejects sub-word and misaligned accesses */
    CHECK(bus_selftest() == 0, "negative control 2: bridge model rejects byte/halfword/misaligned/unmapped accesses");
    free(bad);
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        printf("usage: t_headasm <vector dir> [quick]\n");
        return 2;
    }
    const char *dir = argv[1];
    int quick = argc > 2 && strcmp(argv[2], "quick") == 0;
    if (bus_install() != 0) {
        printf("FW3: host address space cannot hold the fake DDR window\n");
        return 3;
    }
    CHECK(bus_selftest() == 0, "bridge model self-test");
    test_api_arguments();
    test_error_sticky_and_recovery(dir);
    test_partial_commit(dir);
    test_avail_over(dir);
    test_back_to_back_jobs(dir);
    test_full_ring_1mib(dir);
    run_manifest(dir, "valid.manifest", "valid.bin", 3, 1, "valid streams");
    run_manifest(dir, "fill.manifest", "fill.bin", 4, 0, "ring-full streams");
    {   /* the ring exactly full: avail == size must be consumed */
        char p[600];
        snprintf(p, sizeof p, "%s/fill.manifest", dir);
        MSet set = manifest_load(p);
        snprintf(p, sizeof p, "%s/fill.bin", dir);
        size_t bl;
        uint8_t *blob = fw3_slurp(p, &bl);
        for (unsigned i = 0; i < set.n; i++) {
            for (uint32_t off = 0; off < 8192; off += 1024u + 32u) {
                Cfg cfg = { 8192, off, off, 1, 0, 0 };
                Res r = run_stream(dir, &set.s[i], blob, &cfg);
                judge(&set.s[i], &cfg, &r);
                CHECK(r.max_avail == 8192u, "%s off %u: the ring was exactly full (avail %u)", set.s[i].name, off, r.max_avail);
            }
        }
    }
    run_manifest(dir, "fuzz.manifest", "fuzz.bin", quick ? 1 : 1, 0, "mutated streams");
    test_harness_controls(dir);
    return fw3_verdict("FW3-T-HEADASM");
}
