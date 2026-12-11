/*
 * eits_golden.c - golden model of the engine slice, see eits_golden.h.
 * Pure C99, no libc, no hardware access. All arithmetic that could overflow is
 * done in 64 bit or on unsigned types, so there is no undefined behaviour
 * (the host tests run it under UBSan).
 */
#include "eits_golden.h"

int32_t eits_dot16(const int8_t *a, const int8_t *w)
{
    int32_t s = 0;
    for (unsigned i = 0; i < EITS_VEC_LEN; i++)
        s += (int32_t)a[i] * (int32_t)w[i];
    return s;
}

int32_t eits_acc_run(int32_t bias, unsigned k,
                     const int8_t *a, unsigned a_stride,
                     const int8_t *w, unsigned w_stride,
                     unsigned *mac_err)
{
    int32_t  acc = bias;
    unsigned err = 0u;

    for (unsigned b = 0; b < k; b++) {
        int32_t d = eits_dot16(a + (uintptr_t)b * a_stride, w + (uintptr_t)b * w_stride);
        int64_t t = (int64_t)acc + (int64_t)d;               /* 33-bit total of eits_mac_pe */
        if (t > (int64_t)INT32_MAX || t < (int64_t)INT32_MIN)
            err = 1u;                                         /* overflow, sticky */
        /* the stored accumulator wraps modulo 2^32 at every step */
        acc = (int32_t)((uint32_t)acc + (uint32_t)d);
    }
    *mac_err = err;
    return acc;
}

void eits_requant(int32_t acc, uint32_t m, unsigned sh, int relu, eits_rq_t *o)
{
    o->rq8 = 0;
    o->scaled32 = 0;
    o->rq_err = 0u;
    o->s32_err = 0u;

    if (sh > EITS_SH_MAX) {                 /* RTL: error[3] forces value 0, scaled32 0 + error */
        o->rq_err = 1u;
        o->s32_err = 1u;
        return;
    }

    /* |acc * m| <= 2^55 - 2^31: exact in int64 */
    int64_t  product = (int64_t)acc * (int64_t)m;
    int      neg = (product < 0);
    uint64_t mag = neg ? ((uint64_t)0 - (uint64_t)product) : (uint64_t)product;
    uint64_t q = mag >> sh;

    if (sh != 0u) {                         /* round half to even on the magnitude */
        uint64_t rem  = mag & ((UINT64_C(1) << sh) - 1u);
        uint64_t half = UINT64_C(1) << (sh - 1u);
        if (rem > half || (rem == half && (q & 1u) != 0u))
            q++;
    }
    int64_t r = neg ? -(int64_t)q : (int64_t)q;

    int64_t lo = relu ? 0 : -128;
    int64_t v  = (r < lo) ? lo : ((r > 127) ? 127 : r);
    o->rq8 = (int8_t)v;

    if (r >= (int64_t)INT32_MIN && r <= (int64_t)INT32_MAX)
        o->scaled32 = (int32_t)r;
    else
        o->s32_err = 1u;                    /* scaled32 stays 0 */
}

void eits_golden_run(const eits_job_t *job, eits_result_t *out)
{
    /* zero everything first (pixels >= n_pix stay 0) */
    for (unsigned p = 0; p < EITS_PIX_MAX; p++) {
        eits_pixel_t *q = &out->pix[p];
        for (unsigned i = 0; i < EITS_N_PE; i++) {
            q->acc[i] = 0;
            q->rq8[i] = 0;
            q->scaled32[i] = 0;
        }
        q->flags_a = 0u;
        q->flags_b = 0u;
        q->rsvd[0] = q->rsvd[1] = q->rsvd[2] = 0u;
    }

    for (unsigned p = 0; p < job->n_pix; p++) {
        eits_pixel_t *q = &out->pix[p];
        for (unsigned e = 0; e < EITS_N_PE; e++) {
            unsigned merr = 0u;
            q->acc[e] = eits_acc_run(job->bias[e], job->k_blocks,
                                     &job->src[p][0][0], EITS_VEC_LEN,
                                     &job->wgt[0][e][0], EITS_N_PE * EITS_VEC_LEN,
                                     &merr);
            if (merr)
                q->flags_a |= 1u << e;

            if (job->skip_rq)               /* SKIP_RQ: RQ8/SCALED32/FLAGS_B/rq_error read 0 */
                continue;

            eits_rq_t rq;
            eits_requant(q->acc[e], job->rq_m[e] & EITS_M_MASK, job->rq_sh[e] & EITS_SH_MASK,
                         job->relu_all, &rq);
            q->rq8[e] = rq.rq8;
            q->scaled32[e] = rq.scaled32;
            if (rq.rq_err)
                q->flags_a |= 1u << (16u + e);
            if (rq.s32_err)
                q->flags_b |= 1u << e;
        }
    }
}

unsigned eits_result_diff(const eits_result_t *hw, const eits_result_t *exp,
                          unsigned n_pix, eits_diff_cb cb, void *ctx)
{
    unsigned n = 0u;

#define REPORT(P, L, F, H, X)                                           \
    do {                                                                \
        n++;                                                            \
        if (cb != 0)                                                    \
            cb(ctx, (P), (L), (F), (uint32_t)(H), (uint32_t)(X));       \
    } while (0)

    for (unsigned p = 0; p < n_pix; p++) {
        const eits_pixel_t *h = &hw->pix[p];
        const eits_pixel_t *x = &exp->pix[p];

        for (unsigned i = 0; i < EITS_N_PE; i++) {
            if (h->acc[i] != x->acc[i])
                REPORT(p, i, "ACC", h->acc[i], x->acc[i]);
            if (h->rq8[i] != x->rq8[i])
                REPORT(p, i, "RQ8", (int32_t)h->rq8[i], (int32_t)x->rq8[i]);
            if (h->scaled32[i] != x->scaled32[i])
                REPORT(p, i, "SC32", h->scaled32[i], x->scaled32[i]);
            if (((h->flags_a ^ x->flags_a) >> i) & 1u)
                REPORT(p, i, "MACERR", (h->flags_a >> i) & 1u, (x->flags_a >> i) & 1u);
            if (((h->flags_a ^ x->flags_a) >> (16u + i)) & 1u)
                REPORT(p, i, "RQERR", (h->flags_a >> (16u + i)) & 1u, (x->flags_a >> (16u + i)) & 1u);
            if (((h->flags_b ^ x->flags_b) >> i) & 1u)
                REPORT(p, i, "S32ERR", (h->flags_b >> i) & 1u, (x->flags_b >> i) & 1u);
        }
        /* bits outside the defined fields must read 0 */
        if ((h->flags_a & ~EITS_FLAGS_A_MASK) != (x->flags_a & ~EITS_FLAGS_A_MASK))
            REPORT(p, EITS_LANE_NA, "FLAGA_RSVD", h->flags_a & ~EITS_FLAGS_A_MASK, x->flags_a & ~EITS_FLAGS_A_MASK);
        if ((h->flags_b & ~EITS_FLAGS_B_MASK) != (x->flags_b & ~EITS_FLAGS_B_MASK))
            REPORT(p, EITS_LANE_NA, "FLAGB_RSVD", h->flags_b & ~EITS_FLAGS_B_MASK, x->flags_b & ~EITS_FLAGS_B_MASK);
        if (h->rsvd[0] != x->rsvd[0])
            REPORT(p, EITS_LANE_NA, "RSVD_3C", h->rsvd[0], x->rsvd[0]);
        if (h->rsvd[1] != x->rsvd[1])
            REPORT(p, EITS_LANE_NA, "RSVD_78", h->rsvd[1], x->rsvd[1]);
        if (h->rsvd[2] != x->rsvd[2])
            REPORT(p, EITS_LANE_NA, "RSVD_7C", h->rsvd[2], x->rsvd[2]);
    }
#undef REPORT
    return n;
}
