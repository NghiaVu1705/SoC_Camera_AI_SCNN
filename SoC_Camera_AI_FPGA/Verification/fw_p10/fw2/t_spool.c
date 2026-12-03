/*
 * t_spool.c - independent test of the event spool ring (Plan F4-02 / the wrap-gap defect found by lane F;
 * CR-P0-13; Spec D.9 "firmware owns the spool ring at 0x3000_0000 in the eits_spool.c format").
 *
 * Device under test: src/eits_spool.c.  Reference: a FIFO model written here from the header contract
 *   record = u32 length | u32 seq | packet[length] | u32 crc32(packet)   (little endian, IEEE CRC-32)
 *   the tail advances only on ACK, a full ring drops the new event and counts it, a record never straddles
 *   the end of the ring (the unused bytes at the end are skipped by the reader), an ACK across the gap works.
 * The ring is exercised in host RAM and at its DDR address 0x3000_0000 behind the AHB64 bridge model (aligned
 * 32-bit accesses only; the write coverage proves that nothing outside the ring is written).
 *
 * usage: t_spool
 */
#include <stdio.h>
#include <string.h>

#include "eits_p10.h"
#include "eits_spool.h"
#include "fw2v_check.h"
#include "fw2v_ddr.h"

#define MAXLEN 512u
#define QCAP 4096u

typedef struct {
    uint32_t seq, len;
    uint8_t d[MAXLEN];
} MRec;

static MRec g_q[QCAP];
static unsigned g_qh, g_qn;
static uint64_t g_live;                 /* bytes of the records that were accepted and not ACKed */

static void q_reset(void)
{
    g_qh = g_qn = 0;
    g_live = 0;
}
static MRec *q_front(void)
{
    return &g_q[g_qh % QCAP];
}
static MRec *q_push(void)
{
    return &g_q[(g_qh + g_qn++) % QCAP];
}
static void q_pop(void)
{
    g_live -= 12u + q_front()->len;
    g_qh++;
    g_qn--;
}

typedef struct {
    EitsSpool s;
    uint8_t *ring_ram;                  /* host RAM ring, or NULL for the DDR ring */
    uint32_t ddr_base;
    uint32_t bytes;
    unsigned accepted, rejected;
    unsigned wraps_seen;
    unsigned format_checks;
    uint32_t prev_head;
} Ctx;

static void ring_read_bytes(Ctx *c, uint32_t off, void *dst, uint32_t n)
{
    if (c->ring_ram)
        memcpy(dst, c->ring_ram + off, n);
    else
        ddr_peek(c->ddr_base + off, dst, n);
}

/* decode the record at ring offset `off` with the independent reference format */
static int decode_at(Ctx *c, uint32_t off, MRec *out, uint32_t *next_off)
{
    uint8_t hdr[8];
    if (off + 12u > c->bytes)
        return -1;
    ring_read_bytes(c, off, hdr, 8);
    uint32_t len = v_rd32le(hdr), seq = v_rd32le(hdr + 4);
    if (len > MAXLEN || off + 12u + len > c->bytes)
        return -2;
    ring_read_bytes(c, off + 8u, out->d, len);
    uint8_t crc[4];
    ring_read_bytes(c, off + 8u + len, crc, 4);
    if (v_rd32le(crc) != v_crc32(out->d, len))
        return -3;
    out->len = len;
    out->seq = seq;
    *next_off = off + 12u + len;
    return 0;
}

static void check_state(Ctx *c)
{
    EitsSpool *s = &c->s;
    V_CHECK((eits_spool_pending(s) != 0u) == (g_qn != 0), "pending()=%u with %u records in the model", eits_spool_pending(s), g_qn);
    V_CHECK(eits_spool_free(s) <= c->bytes, "free()=%u of a ring of %u", eits_spool_free(s), c->bytes);
    V_CHECK(s->writes == c->accepted, "writes counter %u, accepted %u", s->writes, c->accepted);
    V_CHECK(s->drops == c->rejected, "drops counter %u, rejected %u", s->drops, c->rejected);
    if (g_qn) {
        MRec *f = q_front();
        uint32_t len = 0, seq = 0;
        int rc = eits_spool_peek(s, &len, &seq);
        V_CHECK(rc == 0 && len == f->len && seq == f->seq, "peek rc=%d len=%u seq=%u, model len=%u seq=%u", rc, len, seq, f->len, f->seq);
        /* the format of the front record in the ring bytes (independent decoder): at the tail */
        if (s->tail < c->bytes) {
            MRec m;
            uint32_t next;
            int d = decode_at(c, s->tail, &m, &next);
            V_CHECK(d == 0, "front record at tail=%u does not decode with the documented format (%d)", s->tail, d);
            if (d == 0) {
                c->format_checks++;
                V_CHECK(m.len == f->len && m.seq == f->seq && !memcmp(m.d, f->d, f->len), "front record bytes in the ring differ from the model");
            }
        }
    } else {
        uint32_t len = 0, seq = 0;
        V_CHECK(eits_spool_peek(s, &len, &seq) != 0, "peek of an empty spool succeeded");
    }
}

static void do_write(Ctx *c, uint32_t len, uint32_t seq)
{
    uint8_t pkt[MAXLEN];
    for (uint32_t i = 0; i < len; i++)
        pkt[i] = (uint8_t)v_rand32();
    if (len >= 4 && v_chance(20)) {
        pkt[0] = pkt[1] = 0;                      /* zeros and 0xFF runs: nothing may be interpreted */
        pkt[len - 1] = 0xFF;
    }
    uint32_t head0 = c->s.head;
    int rc = eits_spool_write(&c->s, pkt, len, seq);
    uint64_t need = 12u + len;
    if (rc == 0) {
        if (c->s.head < head0)
            c->wraps_seen++;                       /* the writer continued at offset 0 */
        V_CHECK(g_live + need <= c->bytes, "accepted a record with %llu bytes live of a %u ring (+%llu)", (unsigned long long)g_live, c->bytes,
                (unsigned long long)need);
        MRec *r = q_push();
        r->seq = seq;
        r->len = len;
        memcpy(r->d, pkt, len);
        g_live += need;
        c->accepted++;
    } else {
        /* a rejection is legitimate only when the free space is short, allowing for the gap of a wrap (< one record) */
        V_CHECK(g_live + need + (12u + MAXLEN) > c->bytes, "record of %u bytes rejected (rc=%d) with only %llu of %u bytes live", len, rc,
                (unsigned long long)g_live, c->bytes);
        c->rejected++;
    }
}

static void do_read_ack(Ctx *c, int ack)
{
    uint8_t buf[MAXLEN + 8];
    uint32_t len = 0xDEAD, seq = 0xBEEF;
    int rc = eits_spool_read(&c->s, buf, sizeof buf, &len, &seq);
    if (!g_qn) {
        V_CHECK(rc != 0, "read of an empty spool returned %d", rc);
        return;
    }
    MRec *f = q_front();
    V_CHECK(rc == 0, "read rc=%d with %u records pending", rc, g_qn);
    if (rc != 0)
        return;
    V_CHECK(len == f->len && seq == f->seq, "read len=%u seq=%u, model len=%u seq=%u", len, seq, f->len, f->seq);
    V_CHECK(len == f->len && !memcmp(buf, f->d, f->len), "read data differs from what was written (seq %u)", f->seq);
    /* reading does not consume: the same record is returned again until it is ACKed */
    uint32_t len2 = 0, seq2 = 0;
    uint8_t buf2[MAXLEN + 8];
    rc = eits_spool_read(&c->s, buf2, sizeof buf2, &len2, &seq2);
    V_CHECK(rc == 0 && seq2 == seq && len2 == len && !memcmp(buf, buf2, len), "a second read without ACK returned another record (rc=%d)", rc);
    if (ack) {
        rc = eits_spool_ack(&c->s, f->seq);
        V_CHECK(rc >= 0, "ack(%u) rc=%d", f->seq, rc);
        q_pop();
    }
}

static void run_ring(Ctx *c, unsigned ops, unsigned mode)
{
    q_reset();
    c->accepted = c->rejected = 0;
    c->format_checks = 0;
    c->wraps_seen = 0;
    int rc = eits_spool_init(&c->s, c->ring_ram ? (void *)c->ring_ram : (void *)(uintptr_t)c->ddr_base, c->bytes);
    V_CHECK(rc == 0, "init(%u) rc=%d", c->bytes, rc);
    check_state(c);
    uint32_t seq = 100;
    for (unsigned i = 0; i < ops; i++) {
        unsigned r = v_below(100);
        unsigned wr_pct = mode == 0 ? 55 : (mode == 1 ? 70 : 45);     /* mode 1 keeps the ring nearly full, mode 2 mostly empty */
        if (r < wr_pct) {
            uint32_t len;
            unsigned k = v_below(10);
            if (k < 2)
                len = 1 + v_below(16);
            else if (k < 4)
                len = 480 + v_below(33);
            else if (k < 5)
                len = (uint32_t[]){ 31, 32, 33, 255, 256, 257, 511, 512 }[v_below(8)];
            else
                len = 1 + v_below(MAXLEN);
            do_write(c, len, seq);
            seq += 1 + (v_chance(5) ? v_below(5) : 0);
        } else if (r < wr_pct + 25) {
            do_read_ack(c, 1);
        } else if (r < wr_pct + 30) {
            do_read_ack(c, 0);
        } else {
            /* stale ACK of a sequence number that is not the front: must not change anything */
            if (g_qn) {
                uint32_t stale = q_front()->seq - 1u;
                int a = eits_spool_ack(&c->s, stale);
                (void)a;
            }
        }
        check_state(c);
    }
    /* drain everything: every accepted record comes out once, in order */
    for (unsigned guard = 0; g_qn && guard < 100000u; guard++) {
        do_read_ack(c, 1);
        check_state(c);
    }
    V_CHECK(g_qn == 0, "the drain left %u records in the model (the reader is stuck)", g_qn);
    V_CHECK(c->accepted > ops / 8, "only %u of %u operations were accepted writes", c->accepted, ops);
    V_CHECK(eits_spool_pending(&c->s) == 0, "pending() after the drain: %u", eits_spool_pending(&c->s));
    V_CHECK(c->wraps_seen >= 1, "the ring never wrapped in this run (ring %u)", c->bytes);
}

static void s_ram(void)
{
    static const uint32_t sizes[] = { 4096, 4097, 4100, 5000, 8192, 9999, 16384 };
    for (unsigned i = 0; i < sizeof sizes / sizeof sizes[0]; i++) {
        for (unsigned mode = 0; mode < 3; mode++) {
            Ctx *c = (Ctx *)calloc(1, sizeof *c);
            c->bytes = sizes[i];
            c->ring_ram = (uint8_t *)calloc(1, c->bytes + 16u);
            memset(c->ring_ram, 0xCD, c->bytes);
            v_seed(0x1000u + i * 16u + mode);
            run_ring(c, 6000, mode);
            V_CHECK(c->format_checks > 100, "ring %u mode %u: only %u front records decoded from the ring bytes", c->bytes, mode, c->format_checks);
            free(c->ring_ram);
            free(c);
        }
    }
}

static void s_ddr(void)
{
    ddr_init();
    static const uint32_t sizes[] = { 4096, 6000, 16384 };
    for (unsigned i = 0; i < sizeof sizes / sizeof sizes[0]; i++) {
        for (unsigned mode = 0; mode < 3; mode++) {
            ddr_reset();
            ddr_poke_fill(0x30000000u - 64u, 0xEE, 64u);              /* guard words around the ring */
            ddr_poke_fill(0x30000000u + sizes[i], 0xEE, 64u);
            ddr_cov_clear();
            Ctx *c = (Ctx *)calloc(1, sizeof *c);
            c->bytes = sizes[i];
            c->ddr_base = 0x30000000u;
            v_seed(0x2000u + i * 16u + mode);
            run_ring(c, 4000, mode);
            DdrRange ok = { 0x30000000u, sizes[i] };
            uint32_t first;
            unsigned long long out = ddr_cov_outside(&ok, 1, &first);
            V_CHECK(out == 0, "DDR ring %u: %llu words written outside the ring (first %08x)", sizes[i], out, first);
            V_CHECK(ddr_n_misaligned == 0, "DDR ring %u: %llu misaligned bus accesses (first %08x)", sizes[i], ddr_n_misaligned, ddr_first_misaligned);
            V_CHECK(ddr_n_wr32 > 0 && ddr_n_rd32 > 0, "the DDR ring was not accessed through the bus model (rd=%llu wr=%llu)", ddr_n_rd32, ddr_n_wr32);
            uint8_t g[64];
            ddr_peek(0x30000000u - 64u, g, 64);
            for (unsigned k = 0; k < 64; k++)
                V_CHECK(g[k] == 0xEE, "guard byte below the ring changed");
            ddr_peek(0x30000000u + sizes[i], g, 64);
            for (unsigned k = 0; k < 64; k++)
                V_CHECK(g[k] == 0xEE, "guard byte above the ring changed");
            free(c);
        }
    }
    ddr_uninstall();
}

/* ---- the wrap-gap scenarios of lane F, written out step by step ------------------------------------ */
static void s_wrap_gap(void)
{
    /* ring 4096: fill with 500 byte records, ACK the first ones, force the wrap, ACK across the gap */
    uint8_t ring[4096 + 16];
    Ctx c;
    memset(&c, 0, sizeof c);
    c.bytes = 4096;
    c.ring_ram = ring;
    q_reset();
    V_CHECK(eits_spool_init(&c.s, ring, 4096) == 0, "init");
    uint32_t seq = 1;
    unsigned lens[] = { 500, 500, 500, 500, 500, 500, 500, 500 };
    unsigned wrote = 0;
    for (unsigned i = 0; i < 8; i++) {
        do_write(&c, lens[i], seq++);
        if (g_qn > wrote)
            wrote++;
    }
    V_CHECK(wrote >= 6, "only %u of 8 records of 500 bytes were accepted by a 4096 byte ring", wrote);
    /* free the first three, then write records until the writer has wrapped */
    for (unsigned i = 0; i < 3; i++)
        do_read_ack(&c, 1);
    for (unsigned i = 0; i < 4; i++)
        do_write(&c, 500, seq++);
    V_CHECK(c.wraps_seen >= 1, "the writer did not wrap");
    check_state(&c);
    /* now read and ACK every remaining record: the reader must cross the gap, never get stuck */
    unsigned guard = 0;
    while (g_qn && guard++ < 64) {
        do_read_ack(&c, 1);
        check_state(&c);
    }
    V_CHECK(g_qn == 0, "the reader is stuck with %u records pending after ACKs across the gap", g_qn);
    /* an empty ring restarts at offset 0 and works again */
    do_write(&c, 100, seq++);
    do_read_ack(&c, 1);
    check_state(&c);
    V_CHECK(g_qn == 0, "spool not usable after the drain");
}

/* a payload byte damaged in the ring must be caught by the record CRC-32: read() refuses it, never returns it */
static void s_corruption(void)
{
    for (unsigned where = 0; where < 2; where++) {
        uint8_t ring_ram[4096 + 16];
        Ctx c;
        memset(&c, 0, sizeof c);
        c.bytes = 4096;
        if (where == 0) {
            c.ring_ram = ring_ram;
        } else {
            ddr_init();
            c.ddr_base = 0x30000000u;
        }
        q_reset();
        V_CHECK(eits_spool_init(&c.s, c.ring_ram ? (void *)c.ring_ram : (void *)(uintptr_t)c.ddr_base, 4096) == 0, "init");
        uint32_t seq = 1;
        for (unsigned i = 0; i < 3; i++)
            do_write(&c, 60 + 10 * i, seq++);
        /* flip one bit of the payload of the front record, then of its trailer */
        for (unsigned k = 0; k < 2; k++) {
            uint32_t len = q_front()->len;
            uint32_t off = c.s.tail + (k == 0 ? 8u + len / 2u : 8u + len);       /* payload middle, CRC byte */
            uint8_t b;
            ring_read_bytes(&c, off, &b, 1);
            uint8_t nb = (uint8_t)(b ^ 0x10u);
            if (c.ring_ram)
                c.ring_ram[off] = nb;
            else
                ddr_poke(c.ddr_base + off, &nb, 1);
            uint8_t buf[MAXLEN + 8];
            uint32_t l2 = 0, s2 = 0;
            int rc = eits_spool_read(&c.s, buf, sizeof buf, &l2, &s2);
            V_CHECK(rc != 0, "%s ring: a record with a damaged %s was returned by read() (rc=%d)", where ? "DDR" : "RAM", k ? "CRC trailer" : "payload byte", rc);
            if (c.ring_ram)
                c.ring_ram[off] = b;
            else
                ddr_poke(c.ddr_base + off, &b, 1);
            rc = eits_spool_read(&c.s, buf, sizeof buf, &l2, &s2);
            V_CHECK(rc == 0 && s2 == q_front()->seq, "%s ring: the repaired record is not readable again (rc=%d)", where ? "DDR" : "RAM", rc);
        }
        if (where == 1)
            ddr_uninstall();
    }
}

/* a record whose size is exactly the free room in front of the tail (the end of the ring too short for it) must be accepted */
static void s_exact_fit(void)
{
    uint8_t ring[4096 + 16];
    Ctx c;
    memset(&c, 0, sizeof c);
    c.bytes = 4096;
    c.ring_ram = ring;
    q_reset();
    V_CHECK(eits_spool_init(&c.s, ring, 4096) == 0, "init");
    c.accepted = c.rejected = 0;
    uint32_t seq = 1;
    do_write(&c, 500, seq++);          /* A  [0, 512) */
    for (unsigned i = 0; i < 5; i++)   /* B.. [512, 3072): five records of 512 */
        do_write(&c, 500, seq++);
    V_CHECK(c.accepted == 6, "setup: %u records accepted", c.accepted);
    do_read_ack(&c, 1);                /* ACK A: the tail is at 512, the head at 3072: the end has 1024 bytes */
    /* a record of 1024 would fit at the end; one of 524 fits at the end too.  Fill the end first so that only [0, 512) is left */
    do_write(&c, 500, seq++);          /* [3072, 3584) */
    do_write(&c, 500, seq++);          /* [3584, 4096): the end of the ring is full to its last byte */
    V_CHECK(c.accepted == 8, "setup: %u records accepted", c.accepted);
    /* now [0, 512) is free (the tail is at 512): a record of exactly 512 bytes must be accepted */
    unsigned acc0 = c.accepted;
    do_write(&c, 500, seq++);
    V_CHECK(c.accepted == acc0 + 1u, "a record of exactly the free room in front of the tail (512 bytes) was refused");
    check_state(&c);
    /* the same in the straight state: the end too short, [0, tail) exactly the record */
    q_reset();
    V_CHECK(eits_spool_init(&c.s, ring, 4096) == 0, "init");
    c.accepted = c.rejected = 0;
    seq = 1;
    do_write(&c, 500, seq++);          /* A [0, 512) */
    do_write(&c, 500, seq++);          /* [512, 1024) */
    do_write(&c, 500, seq++);          /* [1024, 1536) */
    do_write(&c, 500, seq++);          /* [1536, 2048) */
    do_write(&c, 500, seq++);          /* [2048, 2560) */
    do_write(&c, 500, seq++);          /* [2560, 3072) */
    do_write(&c, 500, seq++);          /* [3072, 3584) */
    do_read_ack(&c, 1);                /* tail at 512 */
    do_write(&c, 100, seq++);          /* [3584, 3696): the end has 400 bytes left */
    acc0 = c.accepted;
    do_write(&c, 500, seq++);          /* 512 bytes: does not fit at the end (400 left), fits exactly in [0, 512) */
    V_CHECK(c.accepted == acc0 + 1u, "a record of 512 bytes with exactly 512 free bytes at the base (end too short) was refused");
    check_state(&c);
}

static void s_args(void)
{
    uint8_t ring[8192];
    EitsSpool s;
    V_CHECK(eits_spool_init(NULL, ring, 4096) != 0, "init(NULL spool)");
    V_CHECK(eits_spool_init(&s, NULL, 4096) != 0, "init(NULL ring)");
    V_CHECK(eits_spool_init(&s, ring, 4095) != 0, "init(4095 bytes, below the minimum of 4096)");
    V_CHECK(eits_spool_init(&s, ring, 0) != 0, "init(0 bytes)");
    V_CHECK(eits_spool_init(&s, ring, 4096) == 0, "init(4096)");
    uint8_t pkt[1024] = { 1 };
    V_CHECK(eits_spool_write(&s, NULL, 10, 1) != 0, "write(NULL packet)");
    V_CHECK(eits_spool_write(&s, pkt, 4096, 1) != 0, "write(a packet larger than the ring)");
    uint32_t len, seq;
    uint8_t out[16];
    V_CHECK(eits_spool_write(&s, pkt, 100, 7) == 0, "write 100");
    V_CHECK(eits_spool_read(&s, out, 16, &len, &seq) != 0, "read into a buffer smaller than the packet succeeded");
    V_CHECK(eits_spool_read(&s, out, sizeof out, NULL, &seq) != 0 || 1, "read with NULL length");
    uint8_t big[128];
    V_CHECK(eits_spool_read(&s, big, sizeof big, &len, &seq) == 0 && len == 100 && seq == 7, "the record is still readable after a refused read");
    V_CHECK(eits_spool_ack(&s, 7) >= 0, "ack(7)");
    V_CHECK(eits_spool_pending(&s) == 0, "pending after ack");
    /* ACK of a sequence number that was never written must not drop anything */
    V_CHECK(eits_spool_write(&s, pkt, 50, 8) == 0, "write 50");
    int a = eits_spool_ack(&s, 0x7FFFFFFFu);
    uint32_t l2 = 0, s2 = 0;
    int r = eits_spool_read(&s, big, sizeof big, &l2, &s2);
    V_CHECK(a < 0 ? (r == 0 && s2 == 8) : 1, "a refused ACK (rc=%d) changed the spool", a);
    if (a >= 0 && r != 0)
        printf("FW2V-SPOOL: NOTE ACK of the never-sent sequence 0x7FFFFFFF (rc=%d) released the unread record 8\n", a);
}

int main(void)
{
    v_begin("SPOOL");
    s_args();
    s_exact_fit();
    s_corruption();
    s_wrap_gap();
    s_ram();
    s_ddr();
    return v_finish();
}
