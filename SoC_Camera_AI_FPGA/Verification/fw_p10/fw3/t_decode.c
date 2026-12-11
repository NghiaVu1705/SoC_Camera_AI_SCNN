/*
 * t_decode.c - verification of src/eits_decode.c (F6-12 constants applied, F6-08 scan cost) against the float reference of
 * fw3_oracle.py (written from the contract meta.json 'decode' rule), on golden coarse heads and on synthetic fields.
 * Usage: t_decode <vector dir> [quick]
 * Build twice: plain, and with -DT_BUS -DEITS_DECODE_BUS_MODEL where the tensor lives behind the AHB64 model (fw3_bus.h) so
 * that the number of bridge reads of one decode is counted.
 */
#include <math.h>

#include "fw3_check.h"
#ifdef T_BUS
#include "fw3_bus.h"
#endif

#include "eits_decode.h"
#include "eits_decode_consts.h"
#include "eits_math.h"

typedef struct {
    char name[32];
    int C, H, W, stride, obj, cls, base, w, h, cx, cy, vis, topk, thr, clo, chi, nms;
    double unit[16];
} MetaExp;

typedef struct {
    int cls, cell, vis, icx, icy, iw, ih, ix, iy;
    double score, cx, cy, w, h;
} DetExp;

typedef struct {
    char name[96], target[32], file[160];
    int thr, topk, capacity, ndet;
    DetExp *det;
} DecExp;

static MetaExp g_meta[3];
static unsigned g_nmeta;

static int target_index(const char *n)
{
    return strcmp(n, "vehicle") == 0 ? 0 : strcmp(n, "rider") == 0 ? 1 : 2;
}

static unsigned parse_ref(const char *path, DecExp **out)
{
    FILE *f = fopen(path, "r");
    if (!f) {
        printf("FW3: cannot open %s\n", path);
        exit(3);
    }
    char line[1024];
    unsigned n = 0, cap = 0;
    DecExp *list = NULL;
    while (fgets(line, sizeof line, f)) {
        if (line[0] == '#' || line[0] == '\n')
            continue;
        if (strncmp(line, "META ", 5) == 0) {
            MetaExp *m = &g_meta[g_nmeta++];
            char *p = line + 5;
            int adv = 0;
            sscanf(p, "%31s%n", m->name, &adv);
            p += adv;
            int *fields[] = { &m->C, &m->H, &m->W, &m->stride, &m->obj, &m->cls, &m->base, &m->w, &m->h, &m->cx, &m->cy, &m->vis,
                              &m->topk, &m->thr, &m->clo, &m->chi, &m->nms };
            for (unsigned i = 0; i < sizeof fields / sizeof fields[0]; i++) {
                sscanf(p, "%d%n", fields[i], &adv);
                p += adv;
            }
            for (int c = 0; c < m->C; c++) {
                sscanf(p, "%lf%n", &m->unit[c], &adv);
                p += adv;
            }
        } else if (strncmp(line, "DEC ", 4) == 0) {
            if (n == cap) {
                cap = cap ? cap * 2u : 64u;
                list = (DecExp *)realloc(list, cap * sizeof(DecExp));
            }
            DecExp *d = &list[n++];
            memset(d, 0, sizeof *d);
            if (sscanf(line, "DEC %95s %31s %159s %d %d %d %d", d->name, d->target, d->file, &d->thr, &d->topk, &d->capacity,
                       &d->ndet) != 7) {
                printf("FW3: bad DEC line %s", line);
                exit(3);
            }
            d->det = (DetExp *)calloc((size_t)d->ndet + 1u, sizeof(DetExp));
            for (int i = 0; i < d->ndet; i++) {
                if (!fgets(line, sizeof line, f))
                    exit(3);
                DetExp *e = &d->det[i];
                if (sscanf(line, "D %d %d %lf %lf %lf %lf %lf %d %d %d %d %d %d %d", &e->cls, &e->cell, &e->score, &e->cx, &e->cy,
                           &e->w, &e->h, &e->vis, &e->icx, &e->icy, &e->iw, &e->ih, &e->ix, &e->iy) != 14) {
                    printf("FW3: bad D line %s", line);
                    exit(3);
                }
            }
        }
    }
    fclose(f);
    *out = list;
    return n;
}

/* ---------------------------------------------------------------------------------------------- tensor placement */
#ifdef T_BUS
#define TBASE 0x10000000u
static int32_t *place(const uint8_t *data, size_t bytes)
{
    bus_unmap_all();
    uint8_t *m = bus_map(TBASE, (bytes + 4095u) & ~4095u, "tensor");
    memcpy(m, data, bytes);
    bus_clear_counters();
    return (int32_t *)(uintptr_t)TBASE;
}
static int32_t *place_words(const int32_t *w, size_t n) { return place((const uint8_t *)w, n * 4u); }
#define WORD(p, i) ((int32_t)bus_peek((const int32_t *)(p), (i)))
static int32_t bus_peek(const int32_t *p, size_t i)
{
    BusWin *w = bus_find((uintptr_t)p + 4u * i, 4u);
    int32_t v;
    memcpy(&v, w->mem + ((uintptr_t)p + 4u * i - w->base), 4);
    return v;
}
#else
static int32_t *place(const uint8_t *data, size_t bytes)
{
    int32_t *p = (int32_t *)malloc(bytes + 8u);
    memcpy(p, data, bytes);
    return p;
}
static int32_t *place_words(const int32_t *w, size_t n) { return place((const uint8_t *)w, n * 4u); }
#define WORD(p, i) (((const int32_t *)(p))[i])
static void release(int32_t *p) { free(p); }
#endif

static EitsDecodeTarget tgt_enum(int idx)
{
    return idx == 0 ? EITS_DECODE_TARGET_VEHICLE : idx == 1 ? EITS_DECODE_TARGET_RIDER : EITS_DECODE_TARGET_HEAD;
}

static unsigned long g_golden_boxes, g_exact, g_round_slack, g_tie_swaps;
#ifdef T_BUS
static unsigned long g_bus_reads;
#endif


static void compare(const char *name, const EitsDetection *got, uint32_t n, const DecExp *e, int golden)
{
    CHECK(n == (uint32_t)e->ndet, "%s: %u detections, reference has %d", name, n, e->ndet);
    if (n != (uint32_t)e->ndet) {
        for (uint32_t i = 0; i < n && i < 6; i++)
            printf("    got  cls %u cell %u score %d box %d,%d %dx%d\n", got[i].class_id, got[i].cell, got[i].score_q16, got[i].x,
                   got[i].y, got[i].w, got[i].h);
        for (int i = 0; i < e->ndet && i < 6; i++)
            printf("    want cls %d cell %d score %.5f box %d,%d %dx%d\n", e->det[i].cls, e->det[i].cell, e->det[i].score,
                   e->det[i].ix, e->det[i].iy, e->det[i].iw, e->det[i].ih);
        return;
    }
    for (uint32_t i = 0; i + 1u < n; i++)
        CHECK(got[i].score_q16 >= got[i + 1u].score_q16, "%s: detections not sorted by score at %u", name, i);
    for (uint32_t i = 0; i < n; i++) {
        const DetExp *r = &e->det[i];
        const EitsDetection *g = &got[i];
        int match = (g->class_id == (uint16_t)r->cls && g->cell == (uint16_t)r->cell);
        if (!match && getenv("FW3_VERBOSE")) {
            printf("  %s: lists differ at #%u (got %u entries):\n", name, i, n);
            for (uint32_t k = 0; k < n && k < 24; k++)
                printf("    got  #%u cls %u cell %u score %d box %d,%d %dx%d\n", k, got[k].class_id, got[k].cell, got[k].score_q16, got[k].x, got[k].y, got[k].w, got[k].h);
            for (int k = 0; k < e->ndet && k < 24; k++)
                printf("    want #%d cls %d cell %d score %.6f (q16 %d) box %d,%d %dx%d real %.3f,%.3f %.3fx%.3f\n", k, e->det[k].cls, e->det[k].cell, e->det[k].score,
                       (int)floor(e->det[k].score * 65536.0 + 0.5), e->det[k].ix, e->det[k].iy, e->det[k].iw, e->det[k].ih, e->det[k].cx, e->det[k].cy, e->det[k].w, e->det[k].h);
        }
        if (!match) {
            /* tie order: two entries whose quantised scores are within 2 LSB may swap */
            unsigned j;
            for (j = 0; j < n; j++)
                if (got[j].class_id == (uint16_t)r->cls && got[j].cell == (uint16_t)r->cell)
                    break;
            CHECK(j < n && abs(got[j].score_q16 - g->score_q16) <= 2, "%s #%u: want class %d cell %d, got class %u cell %u", name, i,
                  r->cls, r->cell, g->class_id, g->cell);
            if (j < n && abs(got[j].score_q16 - g->score_q16) <= 2)
                g_tie_swaps++;
            if (j < n)
                g = &got[j];
            else
                continue;
        }
        double tolc = 0.002 + 2e-5 * fabs(r->cx), tolcy = 0.002 + 2e-5 * fabs(r->cy);
        double tolw = 0.002 + 6e-5 * r->w, tolh = 0.002 + 6e-5 * r->h;
        CHECK(fabs(g->cx - r->cx) <= 0.5 + tolc, "%s #%u: cx %d vs real %.4f", name, i, g->cx, r->cx);
        CHECK(fabs(g->cy - r->cy) <= 0.5 + tolcy, "%s #%u: cy %d vs real %.4f", name, i, g->cy, r->cy);
        CHECK(fabs(g->w - r->w) <= 0.5 + tolw || (r->w < 1.0 && g->w == 1), "%s #%u: w %d vs real %.4f", name, i, g->w, r->w);
        CHECK(fabs(g->h - r->h) <= 0.5 + tolh || (r->h < 1.0 && g->h == 1), "%s #%u: h %d vs real %.4f", name, i, g->h, r->h);
        CHECK(g->w >= 1 && g->h >= 1, "%s #%u: box size below one pixel", name, i);
        CHECK(g->x == g->cx - g->w / 2 && g->y == g->cy - g->h / 2, "%s #%u: x,y are not centre - size/2", name, i);
        CHECK(abs(g->score_q16 - (int)floor(r->score * 65536.0 + 0.5)) <= 8, "%s #%u: score %d vs real %.6f", name, i, g->score_q16,
              r->score);
        CHECK(g->head_visible == (uint8_t)r->vis, "%s #%u: visibility %u want %d", name, i, g->head_visible, r->vis);
        CHECK(g->track_id == 0u, "%s #%u: track_id must be 0 (unassigned)", name, i);
        if (golden) {
            g_golden_boxes++;
            int same = (g->cx == r->icx && g->cy == r->icy && g->w == r->iw && g->h == r->ih && g->x == r->ix && g->y == r->iy);
            g_exact += same;
            if (!same)
                g_round_slack++;
        }
    }
}

static MetaExp *meta_of(const char *target) { return &g_meta[target_index(target)]; }

static void test_meta_init(void)
{
    for (int t = 0; t < 3; t++) {
        const MetaExp *me = &g_meta[t];
        EitsHeadMeta m;
        memset(&m, 0xCC, sizeof m);
        int rc = eits_decode_meta_init(&m, tgt_enum(t));
        CHECK(rc == 0, "meta_init(%s) rc=%d", me->name, rc);
        CHECK(m.channels == me->C && m.height == me->H && m.width == me->W && m.stride == me->stride, "%s: shape/stride", me->name);
        CHECK(m.objectness_ch == me->obj && m.box_w_ch == me->w && m.box_h_ch == me->h && m.box_cx_ch == me->cx &&
                  m.box_cy_ch == me->cy, "%s: channel roles", me->name);
        CHECK(m.class_ch == me->cls, "%s: class channel %u want %d", me->name, m.class_ch, me->cls);
        CHECK(m.visibility_ch == me->vis, "%s: visibility channel %u want %d", me->name, m.visibility_ch, me->vis);
        CHECK(m.base_class == me->base, "%s: base class %u want %d", me->name, m.base_class, me->base);
        CHECK(m.topk == me->topk, "%s: top-k %u want %d", me->name, m.topk, me->topk);
        CHECK(m.threshold_q16 == me->thr, "%s: threshold %d want %d", me->name, m.threshold_q16, me->thr);
        int used[] = { me->obj, me->w, me->h, me->cx, me->cy, me->cls, me->vis };
        for (unsigned k = 0; k < sizeof used / sizeof used[0]; k++) {
            int ch = used[k];
            if (ch < 0 || ch == 255)
                continue;
            double want = me->unit[ch] * 4294967296.0;
            CHECK(m.unit_q32[ch] != 0u && fabs((double)m.unit_q32[ch] - want) <= 0.51, "%s ch%d: unit_q32 %u vs contract %.3f", me->name, ch,
                  m.unit_q32[ch], want);
        }
        CHECK((m.clamp_lo_q16 == 0 && m.clamp_hi_q16 == 0) || (m.clamp_lo_q16 == me->clo && m.clamp_hi_q16 == me->chi),
              "%s: clamp %d..%d", me->name, m.clamp_lo_q16, m.clamp_hi_q16);
        CHECK(m.nms_iou_q16 == 0 || m.nms_iou_q16 == me->nms, "%s: nms %d", me->name, m.nms_iou_q16);
    }
    EitsHeadMeta m;
    CHECK(eits_decode_meta_init(NULL, EITS_DECODE_TARGET_VEHICLE) == -1, "meta_init(NULL)");
    CHECK(eits_decode_meta_init(&m, (EitsDecodeTarget)7) == -1, "meta_init(bad target)");
    CHECK(eits_decode_meta_init(&m, (EitsDecodeTarget)-1) == -1, "meta_init(negative target)");
    /* class names */
    const char *names[] = { "vehicle", "motorcycle", "rider", "head", "plate" };
    for (unsigned k = 0; k < 5; k++)
        CHECK(strcmp(eits_decode_class_name((uint16_t)k), names[k]) == 0, "class name %u", k);
    CHECK(strcmp(eits_decode_class_name(5), "?") == 0 && strcmp(eits_decode_class_name(65535), "?") == 0, "unknown class name");
}

static void run_one(const char *dir, const DecExp *e, int golden)
{
    char p[600];
    snprintf(p, sizeof p, "%s/%s", dir, e->file);
    size_t n;
    uint8_t *t = fw3_slurp(p, &n);
    const MetaExp *me = meta_of(e->target);
    CHECK(n == 4u * (size_t)me->C * me->H * me->W, "%s: tensor size", e->name);
    int32_t *raw = place(t, n);
    EitsHeadMeta m;
    CHECK(eits_decode_meta_init(&m, tgt_enum(target_index(e->target))) == 0, "meta_init");
    m.threshold_q16 = e->thr;
    m.topk = (uint8_t)(e->topk > 255 ? 255 : e->topk);
    uint32_t cap = (uint32_t)e->capacity;
    EitsDetection *out = (EitsDetection *)calloc(cap + 1u, sizeof(EitsDetection));
    uint32_t count = 0xDEADu;
    int rc = eits_decode_head(&m, raw, out, cap, &count);
    CHECK(rc == 0, "%s: decode rc=%d", e->name, rc);
#ifdef T_BUS
    unsigned long reads = g_bus.rd;
    unsigned long cells = (unsigned long)me->H * me->W;
    int64_t gate = eits_decode_score_gate(&m);
    unsigned long pass = 0;
    for (unsigned long i = 0; i < cells; i++)
        pass += ((int64_t)WORD(raw, (size_t)me->obj * cells + i) >= gate);
    CHECK(g_bus.err == 0, "%s: %lu AHB errors during decode", e->name, g_bus.err);
    CHECK(reads >= cells, "%s: %lu bridge reads for %lu objectness cells (every cell must be looked at)", e->name, reads, cells);
    CHECK(reads <= cells + 24ul * pass + 64ul, "%s: %lu bridge reads, %lu cells + %lu above the gate (budget cells + 24*pass + 64)", e->name,
          reads, cells, pass);
    g_bus_reads += reads;
    if (golden)
        printf("t_decode: %s: %lu bridge reads for %lu cells (%lu above the gate, %u detections)\n", e->name, reads, cells, pass, count);
#endif
    if (rc == 0)
        compare(e->name, out, count, e, golden);
    free(out);
    free(t);
#ifndef T_BUS
    release(raw);
#endif
}

/* planted isolated peaks on a ramp: the gate must be the exact threshold crossing of the score that a threshold-0 run reports */
static void test_gate(void)
{
    static const int thrs[] = { 32768, 19661, 6554, 45875, 58982, 65000, 65535, 65536, 3277, 1000 };
    for (int t = 0; t < 3; t++) {
        const MetaExp *me = &g_meta[t];
        size_t hw = (size_t)me->H * me->W, total = hw * me->C;
        for (unsigned ti = 0; ti < sizeof thrs / sizeof thrs[0]; ti++) {
            EitsHeadMeta m;
            eits_decode_meta_init(&m, tgt_enum(t));
            m.threshold_q16 = thrs[ti];
            m.topk = 255;
            int64_t gate = eits_decode_score_gate(&m);
            CHECK(gate != INT64_MAX, "%s thr %d: a threshold of at most 1.0 is reachable", me->name, thrs[ti]);
            if (gate == INT64_MAX || gate > 2000000000ll || gate < -2000000000ll)
                continue;
            int32_t *raw = (int32_t *)calloc(total, 4u);
            for (size_t i = 0; i < hw; i++)
                raw[(size_t)me->obj * hw + i] = -2000000000 + (int32_t)i;        /* strictly increasing ramp */
            int64_t vals[8] = { gate - 3, gate - 2, gate - 1, gate, gate + 1, gate + 2, gate + 3, gate + 40 };
            size_t cells[8];
            for (unsigned k = 0; k < 8; k++) {
                size_t row = 2u + 5u * (k / 4u), col = 3u + 8u * (k % 4u);
                cells[k] = row * me->W + col;
                raw[(size_t)me->obj * hw + cells[k]] = (int32_t)vals[k];
            }
            int32_t *p0 = place_words(raw, total);
            EitsHeadMeta m0 = m;
            m0.threshold_q16 = 0;                                               /* every peak passes: reveals the score of each */
            static EitsDetection all[512];
            uint32_t n0 = 0, n1 = 0;
            CHECK(eits_decode_head(&m0, p0, all, 512u, &n0) == 0, "decode thr 0");
            int32_t sc[8];
            int have[8] = { 0 };
            for (uint32_t i = 0; i < n0; i++)
                for (unsigned k = 0; k < 8; k++)
                    if (all[i].cell == cells[k]) {
                        sc[k] = all[i].score_q16;
                        have[k] = 1;
                    }
            for (unsigned k = 0; k < 8; k++)
                CHECK(have[k], "%s thr %d: planted peak %u missing from the threshold-0 run", me->name, thrs[ti], k);
            static EitsDetection sel[512];
            CHECK(eits_decode_head(&m, p0, sel, 512u, &n1) == 0, "decode thr");
            for (unsigned k = 0; k < 8; k++) {
                int found = 0;
                for (uint32_t i = 0; i < n1; i++)
                    found |= (sel[i].cell == cells[k]);
                if (have[k])
                    CHECK(found == (sc[k] >= thrs[ti]), "%s thr %d: raw %lld score %d: detected=%d (score >= threshold is %d)", me->name,
                          thrs[ti], (long long)vals[k], sc[k], found, sc[k] >= thrs[ti]);
            }
            /* monotonic around the gate */
            for (unsigned k = 0; k + 1 < 7; k++)
                if (have[k] && have[k + 1])
                    CHECK(sc[k] <= sc[k + 1], "%s thr %d: score not monotonic at raw %lld", me->name, thrs[ti], (long long)vals[k]);
#ifndef T_BUS
            release(p0);
#endif
            free(raw);
        }
        /* threshold 1/2 means raw >= 0 for every channel unit */
        EitsHeadMeta m;
        eits_decode_meta_init(&m, tgt_enum(t));
        CHECK(eits_decode_score_gate(&m) == 0, "%s: gate of the 1/2 threshold is raw 0 (got %lld)", me->name,
              (long long)eits_decode_score_gate(&m));
        m.threshold_q16 = 65537;
        CHECK(eits_decode_score_gate(&m) == INT64_MAX, "%s: threshold above 1.0 has no gate", me->name);
        m.threshold_q16 = 0;
        CHECK(eits_decode_score_gate(&m) <= (int64_t)INT32_MIN, "%s: threshold 0 passes every raw value", me->name);
    }
}

static void test_iou(void)
{
    EitsDetection a, b;
    memset(&a, 0, sizeof a);
    memset(&b, 0, sizeof b);
    for (int it = 0; it < 20000; it++) {
        a.x = (int16_t)((int)rndn(2000) - 500); a.y = (int16_t)((int)rndn(2000) - 500);
        a.w = (int16_t)(1 + rndn(it % 7 == 0 ? 32000 : 300)); a.h = (int16_t)(1 + rndn(it % 5 == 0 ? 32000 : 300));
        b.x = (int16_t)(a.x + (int)rndn(600) - 300); b.y = (int16_t)(a.y + (int)rndn(600) - 300);
        b.w = (int16_t)(1 + rndn(300)); b.h = (int16_t)(1 + rndn(300));
        int64_t ax2 = (int64_t)a.x + a.w, ay2 = (int64_t)a.y + a.h, bx2 = (int64_t)b.x + b.w, by2 = (int64_t)b.y + b.h;
        int64_t ix = (ax2 < bx2 ? ax2 : bx2) - (a.x > b.x ? a.x : b.x), iy = (ay2 < by2 ? ay2 : by2) - (a.y > b.y ? a.y : b.y);
        int64_t want = 0;
        if (ix > 0 && iy > 0) {
            int64_t inter = ix * iy, uni = (int64_t)a.w * a.h + (int64_t)b.w * b.h - inter;
            want = (inter * 65536) / uni;
        }
        int32_t got = eits_iou_q16(&a, &b);
        CHECK(got == (int32_t)want, "IoU (%d,%d,%d,%d) (%d,%d,%d,%d): %d want %lld", a.x, a.y, a.w, a.h, b.x, b.y, b.w, b.h, got,
              (long long)want);
        CHECK(eits_iou_q16(&b, &a) == got, "IoU symmetric");
    }
    a.x = 0; a.y = 0; a.w = 10; a.h = 10;
    CHECK(eits_iou_q16(&a, &a) == 65536, "IoU of a box with itself is 1.0");
    CHECK(eits_iou_q16(NULL, &a) == 0 && eits_iou_q16(&a, NULL) == 0, "IoU with NULL is 0");
    b = a; b.w = 0;
    CHECK(eits_iou_q16(&a, &b) == 0, "IoU with a zero width box is 0");
    b = a; b.h = -3;
    CHECK(eits_iou_q16(&a, &b) == 0, "IoU with a negative height box is 0");
    b = a; b.x = 10;
    CHECK(eits_iou_q16(&a, &b) == 0, "touching boxes do not overlap");
    /* exactly 1/2: w=30, shift 10 */
    a.x = 0; a.y = 0; a.w = 30; a.h = 20; b = a; b.x = 10;
    CHECK(eits_iou_q16(&a, &b) == 32768, "IoU exactly 1/2");
    b.x = 9;
    CHECK(eits_iou_q16(&a, &b) > 32768, "IoU above 1/2");
}

/* the contract: size is clamped, the centre offsets are not (rule: centre = (col + dx) * stride) */
static void test_argument_errors(void)
{
    EitsHeadMeta m;
    eits_decode_meta_init(&m, EITS_DECODE_TARGET_VEHICLE);
    int32_t zero[8 * 48 * 80];
    memset(zero, 0, sizeof zero);
    int32_t *raw = place_words(zero, sizeof zero / 4u);
    EitsDetection out[8];
    uint32_t n = 77;
    CHECK(eits_decode_head(NULL, raw, out, 8, &n) == -1 && n == 0, "meta NULL -> -1, count cleared");
    CHECK(eits_decode_head(&m, NULL, out, 8, &n) == -1, "raw NULL -> -1");
    CHECK(eits_decode_head(&m, raw, NULL, 8, &n) == -1, "out NULL -> -1");
    CHECK(eits_decode_head(&m, raw, out, 0, &n) == -1, "capacity 0 -> -1");
    CHECK(eits_decode_head(&m, raw, out, 8, NULL) == 0, "count may be NULL");
    EitsHeadMeta b = m;
    b.channels = 0;
    CHECK(eits_decode_head(&b, raw, out, 8, &n) == -2, "channels 0 -> -2");
    b = m; b.channels = 17;
    CHECK(eits_decode_head(&b, raw, out, 8, &n) == -2, "channels 17 -> -2");
    b = m; b.height = 0;
    CHECK(eits_decode_head(&b, raw, out, 8, &n) == -2, "height 0 -> -2");
    b = m; b.width = 0;
    CHECK(eits_decode_head(&b, raw, out, 8, &n) == -2, "width 0 -> -2");
    b = m; b.objectness_ch = m.channels;
    CHECK(eits_decode_head(&b, raw, out, 8, &n) == -2, "objectness channel out of range -> -2");
    b = m; b.box_w_ch = m.channels;
    CHECK(eits_decode_head(&b, raw, out, 8, &n) == -2, "box_w channel out of range -> -2");
    b = m; b.box_h_ch = 200;
    CHECK(eits_decode_head(&b, raw, out, 8, &n) == -2, "box_h channel 200 -> -2");
    b = m; b.box_cx_ch = m.channels;
    CHECK(eits_decode_head(&b, raw, out, 8, &n) == -2, "box_cx channel out of range -> -2");
    b = m; b.box_cy_ch = m.channels;
    CHECK(eits_decode_head(&b, raw, out, 8, &n) == -2, "box_cy channel out of range -> -2");
    b = m; b.class_ch = m.channels;
    CHECK(eits_decode_head(&b, raw, out, 8, &n) == -2, "class channel out of range -> -2");
    b = m; b.visibility_ch = m.channels;
    CHECK(eits_decode_head(&b, raw, out, 8, &n) == -2, "visibility channel out of range -> -2");
#ifndef T_BUS
    release(raw);
#endif
}

static void test_centre_and_capacity(const char *dir, const DecExp *list, unsigned nlist)
{
    for (unsigned i = 0; i < nlist; i++)
        if (strncmp(list[i].name, "centre_unclamped", 16) == 0) {
            /* centre offsets beyond [-4, 6] cells: the contract clamps the size only */
            run_one(dir, &list[i], 0);
        }
    /* capacity: a field with many peaks, capacity 3: at most 3 detections, the best survive */
    const MetaExp *me = &g_meta[0];
    size_t hw = (size_t)me->H * me->W, total = hw * me->C;
    int32_t *raw = (int32_t *)calloc(total, 4u);
    for (size_t i = 0; i < hw; i++)
        raw[(size_t)me->obj * hw + i] = -1000;
    for (unsigned k = 0; k < 10; k++)
        raw[(size_t)me->obj * hw + (3u + 4u * (k / 5u)) * me->W + 3u + 7u * (k % 5u)] = 100 * (int32_t)(k + 1);
    int32_t *p = place_words(raw, total);
    EitsHeadMeta m;
    eits_decode_meta_init(&m, EITS_DECODE_TARGET_VEHICLE);
    m.topk = 255;
    EitsDetection out[16];
    uint32_t n = 0;
    CHECK(eits_decode_head(&m, p, out, 16, &n) == 0 && n == 10, "ten isolated peaks -> ten detections (got %u)", n);
    CHECK(eits_decode_head(&m, p, out, 3, &n) == 0 && n <= 3, "capacity 3 never overflows (got %u)", n);
    for (uint32_t i = 0; i < n; i++)
        CHECK(out[i].score_q16 > 0, "kept detection %u has a score", i);
    m.topk = 4;
    CHECK(eits_decode_head(&m, p, out, 16, &n) == 0 && n == 4, "top-k 4 keeps four (got %u)", n);
    CHECK(out[0].score_q16 >= out[3].score_q16, "top-k keeps the best, sorted");
#ifndef T_BUS
    release(p);
#endif
    free(raw);
}

/* the fixture of the old code (unit 1.0, threshold 0.5) must NOT reproduce the contract decode: the tests have teeth */
static void test_fixture_is_detected(const char *dir, const DecExp *list, unsigned nlist)
{
    for (unsigned i = 0; i < nlist; i++) {
        const DecExp *e = &list[i];
        /* entries with detections only (case00 of the golden set has none for the rider and head targets) */
        if (e->ndet == 0 || !(strncmp(e->name, "golden_", 7) == 0 || strstr(e->name, "_sparse_0")))
            continue;
        char p[600];
        snprintf(p, sizeof p, "%s/%s", dir, e->file);
        size_t n;
        uint8_t *t = fw3_slurp(p, &n);
        int32_t *raw = place(t, n);
        EitsHeadMeta m;
        eits_decode_meta_init(&m, tgt_enum(target_index(e->target)));
        for (int c = 0; c < 16; c++) {
            m.unit_q32[c] = 0u;
            m.unit_q16[c] = 65536;                       /* the fixture: one raw step = 1.0 */
        }
        m.threshold_q16 = 32768;
        EitsDetection *out = (EitsDetection *)calloc(4097u, sizeof *out);
        uint32_t cnt = 0;
        eits_decode_head(&m, raw, out, 4096u, &cnt);
        unsigned long before = g_errors, cb = g_checks;
        g_quiet = 1;
        compare(e->name, out, cnt, e, 0);
        g_quiet = 0;
        unsigned long caught = g_errors - before;
        g_errors = before;
        g_checks = cb + 1;
        CHECK(caught > 0, "negative control: the old fixture (unit 1.0) decodes %s like the contract?!", e->name);
        free(out);
        free(t);
#ifndef T_BUS
        release(raw);
#endif
    }
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        printf("usage: t_decode <vector dir> [quick]\n");
        return 2;
    }
#ifdef T_BUS
    if (bus_install() != 0) {
        printf("FW3: cannot install the bridge model\n");
        return 3;
    }
#endif
    char path[600];
    snprintf(path, sizeof path, "%s/decode_ref.txt", argv[1]);
    DecExp *list;
    unsigned n = parse_ref(path, &list);
    CHECK(g_nmeta == 3, "three META lines");
    test_meta_init();
    unsigned golden = 0, synth = 0;
    for (unsigned i = 0; i < n; i++) {
        int is_golden = strncmp(list[i].name, "golden_", 7) == 0;
        if (strncmp(list[i].name, "centre_unclamped", 16) == 0)
            continue;
        run_one(argv[1], &list[i], is_golden);
        golden += is_golden;
        synth += !is_golden;
    }
    printf("t_decode: golden decodes=%u synthetic=%u golden boxes=%lu pixel-exact vs rounding of the real value=%lu "
           "(others within the fixed-point tolerance=%lu) tie swaps=%lu\n", golden, synth, g_golden_boxes, g_exact, g_round_slack, g_tie_swaps);
    CHECK(golden == 9 && g_golden_boxes >= 15, "golden coverage: %u decodes, %lu boxes", golden, g_golden_boxes);
    test_gate();
    test_iou();
    test_argument_errors();
    test_centre_and_capacity(argv[1], list, n);
    test_fixture_is_detected(argv[1], list, n);
#ifdef T_BUS
    printf("t_decode: total bridge reads in the decodes above: %lu\n", g_bus_reads);
#endif
    return fw3_verdict(
#ifdef T_BUS
        "FW3-T-DECODE-BUS"
#else
        "FW3-T-DECODE"
#endif
    );
}
