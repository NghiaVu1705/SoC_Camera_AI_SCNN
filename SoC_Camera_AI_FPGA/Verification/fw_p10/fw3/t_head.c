/*
 * t_head.c - verification of src/eits_head.c (F7-04, head record v2, Spec D.8) against the vectors of fw3_gen.py.
 * Usage: t_head <vector dir>
 *   valid.manifest   every record of every legal stream (golden heads, synthetic geometries): parse / check / geometry /
 *                    CRC / ACK / pack against the fields the oracle wrote
 *   fuzz.manifest    mutated records: check / check_fragment / validate verdicts equal the oracle's per-record expectation
 *   single-fault records built here from the Spec D.8 byte offsets: the exact error code of each rule
 */
#include "fw3_check.h"
#include "fw3_manifest.h"

#include "eits_head.h"

static uint8_t *g_blob;
static size_t g_blob_len;

static uint32_t ref_pad32(uint32_t n) { return ((n + 31u) / 32u) * 32u; }

/* ---- the Spec D.8 byte offsets, written here independently of eits_head_pack() */
static void wire_set(uint8_t *w, uint32_t model, uint32_t flags, uint32_t frame, uint32_t node, uint32_t group, uint32_t C,
                     uint32_t H, uint32_t W, uint32_t byte_len, uint32_t ty, uint32_t tx, uint32_t crc)
{
    memset(w, 0, 32);
    w[0] = 0x52; w[1] = 0x44; w[2] = 0x48; w[3] = 0x45;      /* u32 LE 0x45484452 */
    w[4] = 2; w[5] = (uint8_t)model; w[6] = 1; w[7] = (uint8_t)flags;
    for (int i = 0; i < 4; i++) w[8 + i] = (uint8_t)(frame >> (8 * i));
    w[12] = (uint8_t)node; w[13] = (uint8_t)group;
    w[14] = (uint8_t)C; w[15] = (uint8_t)(C >> 8);
    w[16] = (uint8_t)H; w[17] = (uint8_t)(H >> 8);
    w[18] = (uint8_t)W; w[19] = (uint8_t)(W >> 8);
    for (int i = 0; i < 4; i++) w[20 + i] = (uint8_t)(byte_len >> (8 * i));
    w[24] = (uint8_t)ty; w[25] = (uint8_t)(ty >> 8);
    w[26] = (uint8_t)tx; w[27] = (uint8_t)(tx >> 8);
    for (int i = 0; i < 4; i++) w[28 + i] = (uint8_t)(crc >> (8 * i));
}

static int parse_chk(const uint8_t *w, EitsHeadRecord *r) { return eits_head_parse(w, 32u, r); }

static void test_constants(void)
{
    CHECK(EITS_HEAD_VERSION == 2u, "version constant");
    CHECK(EITS_HEAD_FLAG_LAST == 1u && EITS_HEAD_FLAG_FIRST == 2u, "flag bits: bit0 LAST, bit1 FIRST");
    CHECK(EITS_HEAD_LANES == 12u && EITS_HEAD_TILE_COLS == 16u && EITS_HEAD_MAX_PAYLOAD == 6144u && EITS_HEAD_ALIGN == 32u,
          "geometry constants");
    CHECK(EITS_HEAD_DTYPE_S32 == 1u, "dtype S32 code 1 (RTL head writer DTYPE=1)");
    CHECK((EITS_HEAD_FLAGS_RESERVED & 0x03u) == 0u && (EITS_HEAD_FLAGS_RESERVED & 0xFCu) == 0xFCu, "reserved flag mask is bits 7:2");
    CHECK(EITS_P10_HEAD_BYTES == 32u, "head is 32 bytes");
    int codes[] = { EITS_HEAD_E_ARG, EITS_HEAD_E_MAGIC, EITS_HEAD_E_VERSION, EITS_HEAD_E_DTYPE, EITS_HEAD_E_FLAGS,
                    EITS_HEAD_E_SHAPE, EITS_HEAD_E_GROUP, EITS_HEAD_E_LENGTH, EITS_HEAD_E_CRC, EITS_HEAD_E_GEOMETRY,
                    EITS_HEAD_E_SIZE };
    for (unsigned i = 0; i < sizeof codes / sizeof codes[0]; i++) {
        CHECK(codes[i] < 0, "error code %u is negative", i);
        for (unsigned j = i + 1; j < sizeof codes / sizeof codes[0]; j++)
            CHECK(codes[i] != codes[j], "error codes %u and %u are distinct", i, j);
    }
}

static void test_helpers(void)
{
    for (uint32_t c = 0; c <= 300; c++) {
        uint32_t g = (c + 11u) / 12u;
        CHECK(eits_head_groups(c) == g, "groups(%u) = %u, got %u", c, g, eits_head_groups(c));
        for (uint32_t k = 0; k <= g + 2u; k++) {
            uint32_t exp = (12u * k < c) ? (c - 12u * k < 12u ? c - 12u * k : 12u) : 0u;
            CHECK(eits_head_lanes(c, k) == exp, "lanes(%u, %u) = %u, got %u", c, k, exp, eits_head_lanes(c, k));
        }
    }
    for (uint32_t b = 0; b <= 6300; b++) {
        CHECK(eits_head_pad32(b) == ref_pad32(b), "pad32(%u) = %u, got %u", b, ref_pad32(b), eits_head_pad32(b));
        CHECK(eits_head_ack_len(b) == 32u + ref_pad32(b), "ack_len(%u) = %u, got %u", b, 32u + ref_pad32(b), eits_head_ack_len(b));
    }
}

/* scatter one fragment into a CHW tensor using only what the API reports (lanes, pixels, cols, rows) */
static void scatter(int32_t *chw, const EitsHeadRecord *r, const EitsHeadGeometry *g, const uint8_t *payload)
{
    uint32_t p, l;
    for (p = 0; p < g->pixels; p++) {
        uint32_t y = r->tile_y + p / g->cols, x = r->tile_x + p % g->cols;
        for (l = 0; l < g->lanes; l++) {
            uint32_t c = 12u * r->group + l;
            const uint8_t *s = payload + 4u * (p * g->lanes + l);
            chw[((size_t)c * r->H + y) * r->W + x] = (int32_t)fw3_le32(s);
        }
    }
}

static unsigned long g_seen_n;
static uint32_t *g_seen;
static unsigned g_seen_cap;
static int seen_add(uint32_t off)
{
    if (!g_seen) {
        g_seen_cap = 1u << 18;
        g_seen = (uint32_t *)malloc(g_seen_cap * sizeof(uint32_t));
        memset(g_seen, 0xFF, g_seen_cap * sizeof(uint32_t));
    }
    unsigned h = (off * 2654435761u) >> 14;
    for (;;) {
        h &= g_seen_cap - 1u;
        if (g_seen[h] == 0xFFFFFFFFu) {
            g_seen[h] = off;
            g_seen_n++;
            return 1;
        }
        if (g_seen[h] == off)
            return 0;
        h++;
    }
}

static void test_valid(const char *dir)
{
    char path[512];
    snprintf(path, sizeof path, "%s/valid.manifest", dir);
    MSet set = manifest_load(path);
    snprintf(path, sizeof path, "%s/valid.bin", dir);
    g_blob = fw3_slurp(path, &g_blob_len);
    unsigned long recs = 0, scattered_heads = 0;
    for (unsigned si = 0; si < set.n; si++) {
        MStream *s = &set.s[si];
        CHECK(strcmp(s->verdict, "ok") == 0, "valid stream %s must carry verdict ok", s->name);
        /* CHW reconstruction through the API geometry, compared with the golden / synthetic tensor */
        int32_t *chw[4] = { NULL, NULL, NULL, NULL };
        size_t ne[4];
        for (unsigned h = 0; h < s->nheads; h++) {
            ne[h] = (size_t)s->head[h].C * s->head[h].H * s->head[h].W;
            chw[h] = (int32_t *)calloc(ne[h], 4u);
        }
        for (unsigned i = 0; i < s->nrecs; i++) {
            MRec *m = &s->rec[i];
            const uint8_t *w = g_blob + m->off;
            const uint8_t *pay = w + 32;
            recs++;
            EitsHeadRecord r;
            memset(&r, 0xA5, sizeof r);
            r.ddr_offset = 0x12345678u;
            CHECK(eits_head_parse(w, 32u, &r) == 0, "%s r%u: parse", s->name, i);
            CHECK(r.magic == 0x45484452u && r.version == 2 && r.model == m->model && r.dtype == 1 && r.flags == m->flags &&
                      r.frame_id == m->frame && r.node_id == m->node && r.group == m->group && r.C == m->C && r.H == m->H &&
                      r.W == m->W && r.byte_len == m->byte_len && r.tile_y == m->ty && r.tile_x == m->tx && r.crc32 == m->crc,
                  "%s r%u: parsed fields differ from the oracle's", s->name, i);
            CHECK(r.ddr_offset == 0x12345678u, "%s r%u: parse must leave ddr_offset untouched", s->name, i);
            CHECK(eits_head_check(&r) == 0, "%s r%u: check", s->name, i);
            EitsHeadGeometry g;
            memset(&g, 0, sizeof g);
            int rc = eits_head_check_fragment(&r, &g);
            CHECK(rc == 0, "%s r%u: check_fragment rc=%d", s->name, i, rc);
            CHECK((int)g.lanes == m->lanes && (int)g.pixels == m->pixels && (int)g.cols == m->cols && (int)g.rows == m->rows,
                  "%s r%u: geometry %u/%u/%u/%u vs oracle %d/%d/%d/%d", s->name, i, g.lanes, g.pixels, g.cols, g.rows, m->lanes,
                  m->pixels, m->cols, m->rows);
            CHECK(eits_head_validate(&r, pay, r.byte_len) == 0, "%s r%u: validate", s->name, i);
            CHECK(eits_head_payload_crc(pay, r.byte_len) == m->crc, "%s r%u: payload_crc", s->name, i);
            CHECK(eits_head_ack_len(r.byte_len) == m->len, "%s r%u: ack_len %u vs record size %u", s->name, i,
                  eits_head_ack_len(r.byte_len), m->len);
            CHECK(m->len == 32u + ref_pad32(m->byte_len), "%s r%u: manifest consistency", s->name, i);
            /* pack: the wire image must be identical to the oracle's record */
            EitsHeadRecord pr = r;
            pr.magic = 0; pr.version = 0; pr.byte_len = 0; pr.crc32 = 0;        /* pack must set these itself */
            uint8_t out[40];
            memset(out, 0xEE, sizeof out);
            CHECK(eits_head_pack(&pr, pay, r.byte_len, out, 40u) == 0, "%s r%u: pack rc", s->name, i);
            CHECK(memcmp(out, w, 32) == 0, "%s r%u: pack output differs from the oracle's head bytes", s->name, i);
            CHECK(out[32] == 0xEE, "%s r%u: pack wrote beyond 32 bytes", s->name, i);
            /* scatter for the reconstruction */
            unsigned h;
            for (h = 0; h < s->nheads; h++)
                if (s->head[h].node == r.node_id)
                    break;
            if (h < s->nheads && rc == 0)
                scatter(chw[h], &r, &g, pay);
        }
        for (unsigned h = 0; h < s->nheads; h++) {
            if (strcmp(s->head[h].tfile, "-") != 0) {
                char tp[600];
                snprintf(tp, sizeof tp, "%s/%s", dir, s->head[h].tfile);
                size_t n;
                uint8_t *t = fw3_slurp(tp, &n);
                CHECK(n == ne[h] * 4u, "%s: tensor file size", s->name);
                CHECK(n == ne[h] * 4u && memcmp(t, chw[h], n) == 0, "%s head %u: CHW rebuilt through the API geometry differs from the tensor",
                      s->name, h);
                free(t);
                scattered_heads++;
            }
            free(chw[h]);
        }
    }
    printf("t_head: valid records=%lu heads rebuilt=%lu streams=%u\n", recs, scattered_heads, set.n);
}

static void test_fuzz(const char *dir)
{
    char path[512];
    snprintf(path, sizeof path, "%s/fuzz.manifest", dir);
    MSet set = manifest_load(path);
    snprintf(path, sizeof path, "%s/fuzz.bin", dir);
    size_t blen;
    uint8_t *blob = fw3_slurp(path, &blen);
    unsigned long recs = 0, accepted = 0, rejected = 0;
    for (unsigned si = 0; si < set.n; si++) {
        MStream *s = &set.s[si];
        for (unsigned i = 0; i < s->nrecs; i++) {
            MRec *m = &s->rec[i];
            if (!seen_add(m->off))
                continue;
            const uint8_t *w = blob + m->off;
            EitsHeadRecord r;
            recs++;
            CHECK(eits_head_parse(w, 32u, &r) == 0, "%s r%u: parse", s->name, i);
            int chk = eits_head_check(&r);
            CHECK((chk == 0) == (m->chk_ok == 1), "%s r%u: check()=%d, oracle says well-formed=%d", s->name, i, chk, m->chk_ok);
            EitsHeadGeometry g;
            int fr = eits_head_check_fragment(&r, &g);
            CHECK((fr == 0) == (m->frag_ok == 1), "%s r%u: check_fragment()=%d, oracle says fragment ok=%d", s->name, i, fr,
                  m->frag_ok);
            if (fr == 0 && m->frag_ok)
                CHECK((int)g.lanes == m->lanes && (int)g.pixels == m->pixels && (int)g.cols == m->cols && (int)g.rows == m->rows,
                      "%s r%u: geometry", s->name, i);
            if (m->crc_ok != -1 && r.byte_len <= m->len - 32u) {
                int vr = eits_head_validate(&r, w + 32, r.byte_len);
                int want_ok = (m->chk_ok == 1) && (m->crc_ok == 1);
                CHECK((vr == 0) == want_ok, "%s r%u: validate()=%d, oracle ok=%d (chk=%d crc=%d)", s->name, i, vr, want_ok,
                      m->chk_ok, m->crc_ok);
            }
            if (m->frag_ok && m->crc_ok == 1)
                accepted++;
            else
                rejected++;
        }
    }
    printf("t_head: fuzz records (unique)=%lu well-formed+crc=%lu rejected=%lu\n", recs, accepted, rejected);
    CHECK(accepted > 100 && rejected > 1000, "fuzz corpus must contain both classes");
}

/* exact error code of every single-field fault, built from the Spec byte offsets */
static void test_single_faults(void)
{
    uint8_t w[32], p[6400];
    EitsHeadRecord r;
    EitsHeadGeometry g;
    uint32_t i;
    for (i = 0; i < sizeof p; i++) p[i] = (uint8_t)(i * 7u + 3u);
    /* base A: rider group 1 (lanes 1), 128 pixels */
    uint32_t pcrc = 0;
    {
        uint8_t b[512];
        memcpy(b, p, 512);
        pcrc = eits_head_payload_crc(b, 512);
    }
    wire_set(w, 0, 3, 77, 46, 1, 13, 96, 160, 512, 8, 16, pcrc);
    CHECK(parse_chk(w, &r) == 0 && eits_head_check(&r) == 0 && eits_head_check_fragment(&r, &g) == 0, "base A is a valid fragment");
    CHECK(g.lanes == 1 && g.pixels == 128 && g.cols == 16 && g.rows == 8, "base A geometry");
    CHECK(eits_head_validate(&r, p, 512) == 0, "base A validates");
    CHECK(eits_head_validate(&r, p, 511) != 0, "payload_bytes != byte_len");
    CHECK(eits_head_validate(&r, p, 511) == EITS_HEAD_E_LENGTH, "payload_bytes != byte_len is E_LENGTH");
    {   /* CRC fault */
        EitsHeadRecord q = r;
        q.crc32 ^= 0x00000100u;
        CHECK(eits_head_validate(&q, p, 512) == EITS_HEAD_E_CRC, "wrong crc -> E_CRC");
        uint8_t pp[512];
        memcpy(pp, p, 512);
        pp[300] ^= 0x10;
        CHECK(eits_head_validate(&r, pp, 512) == EITS_HEAD_E_CRC, "payload bit flip -> E_CRC");
    }
    /* magic / version / dtype / flags */
    for (int b = 0; b < 32; b++) {
        wire_set(w, 0, 3, 77, 46, 1, 13, 96, 160, 512, 8, 16, pcrc);
        w[b / 8] ^= (uint8_t)(1u << (b % 8));
        parse_chk(w, &r);
        CHECK(eits_head_check(&r) == EITS_HEAD_E_MAGIC, "magic bit %d flipped -> E_MAGIC (got %d)", b, eits_head_check(&r));
    }
    uint8_t vers[] = { 0, 1, 3, 4, 0x82, 255 };
    for (unsigned k = 0; k < sizeof vers; k++) {
        wire_set(w, 0, 3, 77, 46, 1, 13, 96, 160, 512, 8, 16, pcrc);
        w[4] = vers[k];
        parse_chk(w, &r);
        CHECK(eits_head_check(&r) == EITS_HEAD_E_VERSION, "version %u -> E_VERSION (got %d)", vers[k], eits_head_check(&r));
    }
    uint8_t dts[] = { 0, 2, 3, 4, 0x81, 255 };
    for (unsigned k = 0; k < sizeof dts; k++) {
        wire_set(w, 0, 3, 77, 46, 1, 13, 96, 160, 512, 8, 16, pcrc);
        w[6] = dts[k];
        parse_chk(w, &r);
        CHECK(eits_head_check(&r) == EITS_HEAD_E_DTYPE, "dtype %u -> E_DTYPE (got %d)", dts[k], eits_head_check(&r));
    }
    for (int bit = 2; bit < 8; bit++) {
        for (int base = 0; base < 4; base++) {
            wire_set(w, 0, (uint32_t)base | (1u << bit), 77, 46, 1, 13, 96, 160, 512, 8, 16, pcrc);
            parse_chk(w, &r);
            CHECK(eits_head_check(&r) == EITS_HEAD_E_FLAGS, "flags bit %d set -> E_FLAGS (got %d)", bit, eits_head_check(&r));
        }
    }
    for (int fl = 0; fl < 4; fl++) {
        wire_set(w, 0, (uint32_t)fl, 77, 46, 1, 13, 96, 160, 512, 8, 16, pcrc);
        parse_chk(w, &r);
        CHECK(eits_head_check(&r) == 0, "flags %d is legal (neither/LAST/FIRST/both)", fl);
    }
    /* shape */
    for (int which = 0; which < 3; which++) {
        uint32_t c = which == 0 ? 0 : 13, h = which == 1 ? 0 : 96, ww = which == 2 ? 0 : 160;
        wire_set(w, 0, 3, 77, 46, 1, c, h, ww, 512, 8, 16, pcrc);
        parse_chk(w, &r);
        CHECK(eits_head_check(&r) == EITS_HEAD_E_SHAPE, "C/H/W zero (%d) -> E_SHAPE (got %d)", which, eits_head_check(&r));
    }
    /* group: exists iff 12*g < C */
    uint32_t groups_bad[] = { 2, 3, 200, 255 };
    for (unsigned k = 0; k < sizeof groups_bad / 4; k++) {
        wire_set(w, 0, 3, 77, 46, groups_bad[k], 13, 96, 160, 512, 8, 16, pcrc);
        parse_chk(w, &r);
        CHECK(eits_head_check(&r) == EITS_HEAD_E_GROUP, "group %u of C=13 -> E_GROUP (got %d)", groups_bad[k], eits_head_check(&r));
    }
    wire_set(w, 0, 3, 77, 46, 1, 12, 96, 160, 512, 8, 16, pcrc);          /* C = 12: one group only */
    parse_chk(w, &r);
    CHECK(eits_head_check(&r) == EITS_HEAD_E_GROUP, "group 1 of C=12 -> E_GROUP");
    wire_set(w, 0, 3, 77, 46, 0, 12, 96, 160, 6144, 8, 16, pcrc);
    parse_chk(w, &r);
    CHECK(eits_head_check(&r) == 0, "group 0 of C=12 with 128 pixels of 12 lanes is fine");
    /* length: zero, not whole pixels */
    uint32_t bad_len[] = { 0, 1, 2, 3, 511, 513 };
    for (unsigned k = 0; k < sizeof bad_len / 4; k++) {
        wire_set(w, 0, 3, 77, 46, 1, 13, 96, 160, bad_len[k], 8, 16, pcrc);
        parse_chk(w, &r);
        int want = (bad_len[k] % 4u == 0 && bad_len[k] != 0) ? 0 : EITS_HEAD_E_LENGTH;
        CHECK(eits_head_check(&r) == want, "lanes=1 byte_len %u -> %d (got %d)", bad_len[k], want, eits_head_check(&r));
    }
    for (uint32_t k = 1; k <= 130; k++) {          /* lanes = 12: every multiple of 48 is whole pixels, nothing else is */
        uint32_t bl = 4u * k;
        wire_set(w, 0, 3, 77, 46, 0, 24, 96, 160, bl, 0, 0, pcrc);
        parse_chk(w, &r);
        int want = (bl % 48u == 0) ? 0 : EITS_HEAD_E_LENGTH;
        CHECK(eits_head_check(&r) == want, "lanes=12 byte_len %u -> %d (got %d)", bl, want, eits_head_check(&r));
    }
    /* geometry */
    struct { uint32_t ty, tx, bl; } geo[] = {
        { 96, 0, 512 },      /* tile_y == H */
        { 200, 0, 512 },     /* tile_y beyond */
        { 0, 160, 512 },     /* tile_x == W */
        { 0, 65535, 512 },   /* tile_x huge: 16-bit wrap must not hide it */
        { 65535, 0, 512 },
        { 65530, 65530, 512 },
        { 90, 0, 512 },      /* 128 px = 8 rows from row 90: 98 > 96 */
        { 0, 157, 512 },     /* cols = 3, 128 % 3 != 0 */
        { 95, 0, 64 },       /* 16 px = 1 row from row 95 fits (positive control, see below) */
    };
    for (unsigned k = 0; k < sizeof geo / sizeof geo[0]; k++) {
        wire_set(w, 0, 3, 77, 46, 1, 13, 96, 160, geo[k].bl, geo[k].ty, geo[k].tx, pcrc);
        parse_chk(w, &r);
        int fr = eits_head_check_fragment(&r, &g);
        int want_ok = (k == 8);
        CHECK((fr == 0) == want_ok, "geometry case %u: tile (%u,%u) bl %u -> rc %d, want ok=%d", k, geo[k].ty, geo[k].tx,
              geo[k].bl, fr, want_ok);
        if (!want_ok)
            CHECK(fr == EITS_HEAD_E_GEOMETRY, "geometry case %u is E_GEOMETRY (got %d)", k, fr);
        CHECK(eits_head_check(&r) == 0, "geometry case %u: the header alone is well formed", k);
    }
    /* size: above the 6144 B writer limit with a tile that fits (C=1, H=200, W=16) */
    struct { uint32_t bl; int ok; } sz[] = { { 6144, 1 }, { 6208, 0 }, { 6400, 0 }, { 4u * 16u * 96u, 1 }, { 4u * 16u * 97u, 0 } };
    for (unsigned k = 0; k < sizeof sz / sizeof sz[0]; k++) {
        wire_set(w, 0, 3, 77, 46, 0, 1, 200, 16, sz[k].bl, 0, 0, pcrc);
        parse_chk(w, &r);
        int fr = eits_head_check_fragment(&r, &g);
        CHECK((fr == 0) == sz[k].ok, "byte_len %u (C=1 W=16): rc %d, want ok=%d", sz[k].bl, fr, sz[k].ok);
        if (!sz[k].ok)
            CHECK(fr == EITS_HEAD_E_SIZE, "byte_len %u -> E_SIZE (got %d)", sz[k].bl, fr);
    }
    /* null / short arguments */
    EitsHeadRecord q;
    wire_set(w, 0, 3, 77, 46, 1, 13, 96, 160, 512, 8, 16, pcrc);
    CHECK(eits_head_parse(NULL, 32u, &q) == EITS_HEAD_E_ARG, "parse(NULL)");
    CHECK(eits_head_parse(w, 31u, &q) == EITS_HEAD_E_ARG, "parse with 31 bytes");
    CHECK(eits_head_parse(w, 0u, &q) == EITS_HEAD_E_ARG, "parse with 0 bytes");
    CHECK(eits_head_parse(w, 32u, NULL) == EITS_HEAD_E_ARG, "parse into NULL");
    CHECK(eits_head_check(NULL) == EITS_HEAD_E_ARG, "check(NULL)");
    CHECK(eits_head_check_fragment(NULL, &g) == EITS_HEAD_E_ARG, "check_fragment(NULL)");
    parse_chk(w, &q);
    CHECK(eits_head_validate(NULL, p, 512) == EITS_HEAD_E_ARG, "validate(NULL record)");
    {
        int vn = eits_head_validate(&q, NULL, 512);
        CHECK(vn != 0, "validate(NULL payload, 512) must fail");
        OBSERVE(vn == EITS_HEAD_E_ARG, "validate(record, NULL, 512) returns %d, not E_ARG (-1): eits_head.h documents E_ARG as 'null pointer'", vn);
    }
    uint8_t o[64];
    CHECK(eits_head_pack(NULL, p, 512, o, 32u) == EITS_HEAD_E_ARG, "pack(NULL record)");
    CHECK(eits_head_pack(&q, p, 512, NULL, 32u) == EITS_HEAD_E_ARG, "pack(NULL wire)");
    CHECK(eits_head_pack(&q, p, 512, o, 31u) == EITS_HEAD_E_ARG, "pack with 31 byte capacity");
    CHECK(eits_head_pack(&q, NULL, 512, o, 32u) == EITS_HEAD_E_ARG, "pack(NULL payload, 512)");
    /* a LAST|FIRST head of one 12-byte helmet payload: padded CRC differs from the unpadded one */
    uint8_t hp[12] = { 1, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0 };
    uint8_t hpad[32] = { 1, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0 };
    EitsHeadRecord hr;
    memset(&hr, 0, sizeof hr);
    hr.model = 1; hr.dtype = 1; hr.flags = 3; hr.frame_id = 5; hr.node_id = 59; hr.C = 3; hr.H = 1; hr.W = 1;
    uint8_t hw_[32];
    CHECK(eits_head_pack(&hr, hp, 12, hw_, 32u) == 0, "pack helmet");
    EitsHeadRecord hq;
    parse_chk(hw_, &hq);
    CHECK(hq.byte_len == 12 && hq.crc32 == eits_head_payload_crc(hpad, 12), "helmet byte_len 12, crc over the 32-byte padded payload");
    CHECK(eits_head_payload_crc(hp, 12) == eits_head_payload_crc(hpad, 12), "payload_crc pads internally");
    CHECK(eits_head_ack_len(12) == 64u, "helmet ACK 64");
    CHECK(eits_head_validate(&hq, hp, 12) == 0 && eits_head_check_fragment(&hq, &g) == 0 && g.lanes == 3 && g.pixels == 1 &&
              g.cols == 1 && g.rows == 1, "helmet record validates, geometry 3 lanes x 1 pixel");
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        printf("usage: t_head <vector dir>\n");
        return 2;
    }
    test_constants();
    test_helpers();
    test_single_faults();
    test_valid(argv[1]);
    test_fuzz(argv[1]);
    return fw3_verdict("FW3-T-HEAD");
}
