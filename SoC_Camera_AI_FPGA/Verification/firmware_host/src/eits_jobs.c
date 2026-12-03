/*
 * eits_jobs.c - deterministic self-test job table, see eits_jobs.h.
 * Pure C, no libc, no hardware access (also compiled by the host tests).
 */
#include "eits_jobs.h"

/* ------------------------------------------------------------ PRNG ---- */

static uint32_t xs32(uint32_t *s)           /* xorshift32 (13, 17, 5) */
{
    uint32_t x = *s;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    *s = x;
    return x;
}

static uint32_t job_seed(unsigned idx)
{
    uint32_t s = 0x2545F491u ^ (0x9E3779B9u * ((uint32_t)idx + 1u));
    if (s == 0u)
        s = 1u;
    for (unsigned i = 0; i < 4u; i++)       /* warm-up: decorrelate neighbouring seeds */
        (void)xs32(&s);
    return s;
}

static int8_t rnd_s8(uint32_t *s)
{
    return (int8_t)(xs32(s) >> 24);
}

/* uniform in [lo, hi] (inclusive); the span must be below 2^32 */
static int32_t rnd_range(uint32_t *s, int32_t lo, int32_t hi)
{
    uint32_t span = (uint32_t)hi - (uint32_t)lo + 1u;
    return (int32_t)((uint32_t)lo + xs32(s) % span);
}

static unsigned bitlen(uint32_t v)
{
    unsigned n = 0u;
    while (v != 0u) {
        n++;
        v >>= 1;
    }
    return n;
}

/* ----------------------------------------------------------- helpers ---- */

static void job_init(eits_job_t *j, unsigned n_pix, unsigned k, int relu, int skip)
{
    uint8_t *p = (uint8_t *)j;
    for (uintptr_t i = 0; i < sizeof *j; i++)
        p[i] = 0u;
    j->n_pix = (uint8_t)n_pix;
    j->k_blocks = (uint8_t)k;
    j->relu_all = (uint8_t)(relu != 0);
    j->skip_rq = (uint8_t)(skip != 0);
}

static void fill_src(eits_job_t *j, uint32_t *s)
{
    for (unsigned p = 0; p < j->n_pix; p++)
        for (unsigned b = 0; b < j->k_blocks; b++)
            for (unsigned c = 0; c < EITS_VEC_LEN; c++)
                j->src[p][b][c] = rnd_s8(s);
}

static void fill_wgt(eits_job_t *j, uint32_t *s)
{
    for (unsigned b = 0; b < j->k_blocks; b++)
        for (unsigned e = 0; e < EITS_N_PE; e++)
            for (unsigned c = 0; c < EITS_VEC_LEN; c++)
                j->wgt[b][e][c] = rnd_s8(s);
}

static void set_all_src(eits_job_t *j, int8_t v)
{
    for (unsigned p = 0; p < j->n_pix; p++)
        for (unsigned b = 0; b < j->k_blocks; b++)
            for (unsigned c = 0; c < EITS_VEC_LEN; c++)
                j->src[p][b][c] = v;
}

static void set_all_wgt(eits_job_t *j, int8_t v)
{
    for (unsigned b = 0; b < j->k_blocks; b++)
        for (unsigned e = 0; e < EITS_N_PE; e++)
            for (unsigned c = 0; c < EITS_VEC_LEN; c++)
                j->wgt[b][e][c] = v;
}

enum { MODE_RAND = 0, MODE_CAL = 1 };

/*
 * Per-lane bias / M / SH.
 *   MODE_RAND: bias in [-2^20, 2^20], M random U24, SH random 0..55 (spec job "a")
 *   MODE_CAL : same bias and M, SH chosen so the result lands near +-2^6..2^9,
 *              i.e. mostly inside the S8 range instead of saturating
 */
static void lane_params(eits_job_t *j, uint32_t *s, int mode)
{
    for (unsigned e = 0; e < EITS_N_PE; e++) {
        j->bias[e] = rnd_range(s, -(1 << 20), (1 << 20));
        j->rq_m[e] = xs32(s) & EITS_M_MASK;
        if (mode == MODE_RAND) {
            j->rq_sh[e] = (uint8_t)(xs32(s) % 56u);
        } else {
            unsigned target = 6u + xs32(s) % 4u;
            unsigned sh = bitlen(j->rq_m[e]) + 21u;     /* acc is about 2^21 at most */
            sh = (sh > target) ? (sh - target) : 0u;
            j->rq_sh[e] = (uint8_t)(sh > EITS_SH_MAX ? EITS_SH_MAX : sh);
        }
    }
}

typedef struct {
    int32_t  acc;
    uint32_t m;
    uint8_t  sh;
} lane_t;

/* Job with weights = 0 so ACC == bias exactly: the lane table gives (acc, M, SH). */
static void exact_job(eits_job_t *j, uint32_t *s, unsigned n_pix, int relu, const lane_t *lanes)
{
    job_init(j, n_pix, 1u, relu, 0);
    fill_src(j, s);                         /* irrelevant: weights are zero */
    for (unsigned e = 0; e < EITS_N_PE; e++) {
        j->bias[e] = lanes[e].acc;
        j->rq_m[e] = lanes[e].m;
        j->rq_sh[e] = lanes[e].sh;
    }
}

/* ----------------------------------------------------- job builders ---- */

/* arg: k | n<<4 | relu<<8 | skip<<9 | mode<<10 */
#define RND(k, n, relu, skip, mode) \
    ((unsigned)(k) | ((unsigned)(n) << 4) | ((unsigned)(relu) << 8) | \
     ((unsigned)(skip) << 9) | ((unsigned)(mode) << 10))

static void b_random(eits_job_t *j, uint32_t *s, unsigned arg)
{
    job_init(j, (arg >> 4) & 15u, arg & 7u, (int)((arg >> 8) & 1u), (int)((arg >> 9) & 1u));
    fill_src(j, s);
    fill_wgt(j, s);
    lane_params(j, s, (int)((arg >> 10) & 3u));
}

/* SKIP_RQ with illegal shifts: the doc says rq_error and all RQ fields read 0 */
static void b_skip_badshift(eits_job_t *j, uint32_t *s, unsigned arg)
{
    static const uint8_t SH[12] = {56, 63, 60, 55, 0, 57, 31, 12, 20, 58, 1, 62};
    (void)arg;
    job_init(j, 3u, 1u, 0, 1);
    fill_src(j, s);
    fill_wgt(j, s);
    lane_params(j, s, MODE_RAND);
    for (unsigned e = 0; e < EITS_N_PE; e++)
        j->rq_sh[e] = SH[e];
}

/* (d) every activation and weight = -128: dot16 = +262144 per block, 1048576 for 4 blocks */
static void b_neg128(eits_job_t *j, uint32_t *s, unsigned arg)
{
    static const int32_t BIAS[12] = {
        0, INT32_MAX - 1048576, INT32_MIN, 1, -1, 1 << 30,
        -(1 << 30), 123456789, -123456789, INT32_MAX - 1048576 - 12345, INT32_MIN + 7, 0 };
    static const uint32_t M[12] = {
        0xFFFFFF, 0xFFFFFF, 0xFFFFFF, 0xFFFFFF, 1, 0,
        0x800000, 0x7FFFFF, 0xFFFFFF, 0xFFFFFF, 3, 0xAAAAAA };
    static const uint8_t SH[12] = { 0, 55, 54, 31, 0, 5, 23, 24, 32, 40, 1, 55 };

    (void)s;
    job_init(j, 8u, 4u, (int)(arg & 1u), 0);
    set_all_src(j, -128);
    set_all_wgt(j, -128);
    for (unsigned e = 0; e < EITS_N_PE; e++) {
        j->bias[e] = BIAS[e];
        j->rq_m[e] = M[e];
        j->rq_sh[e] = SH[e];
    }
}

/* (d) activations -128, weights +127: dot16 = -260096 per block, the most negative sums */
static void b_neg_pos(eits_job_t *j, uint32_t *s, unsigned arg)
{
    static const int32_t BIAS[12] = {
        INT32_MAX, INT32_MIN + 1040384, 0, -1, 1, 1 << 30,
        -(1 << 30), 987654321, -987654321, INT32_MIN + 1040384 + 99, INT32_MAX - 5, 12345 };
    static const uint32_t M[12] = {
        0xFFFFFF, 0xFFFFFF, 0xFFFFFF, 1, 0xFFFFFF, 0x800000,
        3, 0x7FFFFF, 0xFFFFFF, 0xFFFFFF, 0, 0x555555 };
    static const uint8_t SH[12] = { 0, 55, 24, 0, 31, 23, 1, 54, 32, 40, 5, 55 };

    (void)s;
    (void)arg;
    job_init(j, 8u, 4u, 0, 0);
    set_all_src(j, -128);
    set_all_wgt(j, 127);
    for (unsigned e = 0; e < EITS_N_PE; e++) {
        j->bias[e] = BIAS[e];
        j->rq_m[e] = M[e];
        j->rq_sh[e] = SH[e];
    }
}

/* (d) exact-ACC lane tables */
static const lane_t LANES_EXTREME[12] = {
    { INT32_MAX, 0xFFFFFF, 55 },    /* ~ +1: rounds up from 0.99999 */
    { INT32_MIN, 0xFFFFFF, 55 },    /* ~ -1 */
    { INT32_MAX, 0xFFFFFF,  0 },    /* huge: RQ8 127, SCALED32 = 0 + error */
    { INT32_MIN, 0xFFFFFF,  0 },
    { INT32_MAX, 0xFFFFFF, 24 },    /* 2^31 - 129: still fits S32 */
    { INT32_MIN, 0xFFFFFF, 24 },    /* -2^31 + 128 */
    { INT32_MAX, 0xFFFFFF, 23 },    /* ~ 2^32 - 256: does not fit S32 */
    { INT32_MIN, 0x800000, 23 },    /* exactly -2^31: fits (boundary) */
    { INT32_MIN, 0x800000, 22 },    /* exactly -2^32: does not fit */
    { INT32_MAX, 0x800000, 23 },    /* exactly 2^31 - 1: fits (boundary) */
    { INT32_MAX, 0x800001, 23 },    /* 2^31 + 255: does not fit */
    { 0,         0xFFFFFF, 55 },
};

/* results exactly at, and one count around, every S8 clamp point */
static const lane_t LANES_S8EDGE[12] = {
    {  126, 1, 0 }, {  127, 1, 0 }, {  128, 1, 0 }, { -128, 1, 0 }, { -129, 1, 0 }, { 0, 1, 0 },
    {  253, 1, 1 },                 /* 126.5 -> 126 (tie, even) */
    {  255, 1, 1 },                 /* 127.5 -> 128 -> clamp 127 */
    {  257, 1, 1 },                 /* 128.5 -> 128 -> clamp 127 */
    { -255, 1, 1 },                 /* -127.5 -> -128 */
    { -257, 1, 1 },                 /* -128.5 -> -128 */
    { -259, 1, 1 },                 /* -129.5 -> -130 -> clamp -128 */
};

static const lane_t LANES_SMALL[12] = {
    {  1, 1, 1 },                   /* 0.5  -> 0 */
    {  3, 1, 1 },                   /* 1.5  -> 2 */
    { -1, 1, 1 },                   /* -0.5 -> 0 */
    { -3, 1, 1 },                   /* -1.5 -> -2 */
    {  5, 1, 1 },                   /* 2.5  -> 2 */
    { INT32_MAX, 0, 0 },            /* M = 0 */
    { INT32_MIN, 0, 55 },
    { 12345, 0, 7 },
    { -1, 1, 0 },                   /* -1: ReLU gives 0 */
    { 0, 0xFFFFFF, 0 },
    { 1, 0xFFFFFF, 24 },            /* 0.99999994 -> 1 */
    { -1, 0xFFFFFF, 24 },
};

static void b_exact(eits_job_t *j, uint32_t *s, unsigned arg)
{
    const lane_t *t = (arg >> 1) == 0u ? LANES_EXTREME : ((arg >> 1) == 1u ? LANES_S8EDGE : LANES_SMALL);
    exact_job(j, s, 1u, (int)(arg & 1u), t);
}

/*
 * Constructed round-half ties: acc * M = odd * 2^(SH-1) exactly, so
 * |acc*M| mod 2^SH == 2^(SH-1). v2(acc) = a, v2(M) = b with a + b = SH - 1;
 * acc = +-u*2^a (u odd), M = v*2^b (v odd). SH = 55 forces acc = -2^31, M = 2^23.
 */
static void make_tie(uint32_t *s, unsigned sh, int32_t *acc, uint32_t *m)
{
    unsigned t = sh - 1u;
    unsigned amin = (t > 23u) ? (t - 23u) : 0u;
    unsigned amax = (t > 31u) ? 31u : t;
    unsigned a = amin + xs32(s) % (amax - amin + 1u);
    unsigned b = t - a;

    if (a == 31u) {
        *acc = INT32_MIN;
    } else {
        uint32_t lim = (1u << (31u - a)) - 1u;                  /* largest odd magnitude */
        uint32_t u = 1u + 2u * (xs32(s) % ((lim + 1u) / 2u));
        int32_t v = (int32_t)(u << a);
        *acc = (xs32(s) & 1u) ? -v : v;
    }
    uint32_t vlim = (1u << (24u - b)) - 1u;
    uint32_t w = 1u + 2u * (xs32(s) % ((vlim + 1u) / 2u));
    *m = w << b;
}

static const uint8_t TIE_SH[12] = { 1, 2, 3, 8, 16, 24, 31, 32, 33, 48, 54, 55 };

static void b_ties(eits_job_t *j, uint32_t *s, unsigned arg)
{
    job_init(j, 1u, 1u, (int)(arg & 1u), 0);
    fill_src(j, s);                                             /* weights are zero: ACC == bias */
    for (unsigned e = 0; e < EITS_N_PE; e++) {
        unsigned sh = TIE_SH[(e + 5u * (arg >> 1)) % 12u];
        make_tie(s, sh, &j->bias[e], &j->rq_m[e]);
        j->rq_sh[e] = (uint8_t)sh;
    }
}

/* M = 1, acc = halfway point +-1: one count above / below the tie */
static void b_near_ties(eits_job_t *j, uint32_t *s, unsigned arg)
{
    job_init(j, 1u, 1u, (int)(arg & 1u), 0);
    fill_src(j, s);
    for (unsigned e = 0; e < EITS_N_PE; e++) {
        unsigned sh = 1u + (3u * e + 7u * (arg >> 1)) % 31u;    /* 1..31 */
        uint32_t maxodd = (uint32_t)(INT32_MAX - 1) >> (sh - 1u);
        uint32_t o = 1u + 2u * (xs32(s) % ((maxodd + 1u) / 2u));
        int32_t acc = (int32_t)(o << (sh - 1u)) + (((xs32(s) & 1u) != 0u) ? 1 : -1);
        j->bias[e] = ((xs32(s) & 1u) != 0u) ? -acc : acc;
        j->rq_m[e] = 1u;
        j->rq_sh[e] = (uint8_t)sh;
    }
}

/*
 * (e) S32 accumulate overflow, one block, N = 8. Lane e adds +-1 * a0 where a0 is
 * the pixel's channel-0 activation {0,1,2,63,64,100,126,127}; the bias sits 0..127
 * counts below +2^31-1 (lanes 0..5, weight +1) or above -2^31 (lanes 6..11,
 * weight -1), so the overflow flag flips at a different pixel in every lane and
 * several lanes land exactly on INT32_MAX / INT32_MIN without overflowing.
 */
static void b_ovf1(eits_job_t *j, uint32_t *s, unsigned arg)
{
    static const int8_t A0[8] = { 0, 1, 2, 63, 64, 100, 126, 127 };
    static const int32_t BIAS[12] = {
        INT32_MAX - 63, INT32_MAX, INT32_MAX - 127, INT32_MAX - 126, INT32_MAX - 2, 0,
        INT32_MIN + 63, INT32_MIN, INT32_MIN + 127, INT32_MIN + 126, INT32_MIN + 2, 0 };

    (void)arg;
    job_init(j, 8u, 1u, 0, 0);
    for (unsigned p = 0; p < 8u; p++)
        for (unsigned c = 0; c < EITS_VEC_LEN; c++)
            j->src[p][0][c] = (c == 0u) ? A0[p] : rnd_s8(s);    /* other channels: weight 0 */
    for (unsigned e = 0; e < EITS_N_PE; e++) {
        j->wgt[0][e][0] = (int8_t)((e < 6u) ? 1 : -1);
        j->bias[e] = BIAS[e];
        j->rq_m[e] = 1u + 2u * (e & 1u);                        /* 1 or 3 */
        j->rq_sh[e] = (uint8_t)(24u + (e & 1u));                /* acc / 2^24 ~ +-128: wrap vs saturate shows */
    }
}

/*
 * (e) block-sequential overflow, K = 4, N = 2. Activations +127 (pixel 0) and
 * -127 (pixel 1), weights sign * 127, so every block adds +-258064. Lanes cover:
 * overflow at the first block that is undone by the next one (flag stays set),
 * overflow only at the last block, no overflow close to the limit, and the
 * mirrored pixel 1 where every sign is inverted.
 */
static void b_ovf2(eits_job_t *j, uint32_t *s, unsigned arg)
{
    static const struct { int32_t bias; int8_t sign[4]; } L[12] = {
        { INT32_MAX - 1000,    {  1, -1,  1, -1 } },
        { INT32_MAX - 300000,  {  1, -1,  1, -1 } },
        { INT32_MIN + 1000,    {  1, -1,  1, -1 } },
        { INT32_MIN + 1000,    { -1,  1, -1,  1 } },
        { 0,                   {  1,  1,  1,  1 } },
        { INT32_MAX - 1000000, {  1,  1,  1,  1 } },
        { INT32_MAX - 1100000, {  1,  1,  1,  1 } },
        { INT32_MIN + 1000000, { -1, -1, -1, -1 } },
        { INT32_MIN + 1100000, { -1, -1, -1, -1 } },
        { INT32_MAX,           { -1,  1,  1,  1 } },
        { INT32_MAX,           { -1, -1, -1, -1 } },
        { 12345,               {  1, -1, -1,  1 } },
    };

    (void)s;
    (void)arg;
    job_init(j, 2u, 4u, 0, 0);
    set_all_src(j, 127);
    for (unsigned b = 0; b < 4u; b++)
        for (unsigned c = 0; c < EITS_VEC_LEN; c++)
            j->src[1][b][c] = -127;
    for (unsigned e = 0; e < EITS_N_PE; e++) {
        for (unsigned b = 0; b < 4u; b++)
            for (unsigned c = 0; c < EITS_VEC_LEN; c++)
                j->wgt[b][e][c] = (int8_t)(127 * L[e].sign[b]);
        j->bias[e] = L[e].bias;
        j->rq_m[e] = 0x123457u;
        j->rq_sh[e] = 45u;                                      /* result ~ acc * 2^-24.8: mid S8 range */
    }
}

/* (f) shifts above 55 on lanes 0,1,2,5,7,10 next to valid shifts (55, 0, 31, 12, 20, 1) */
static void b_shift_err(eits_job_t *j, uint32_t *s, unsigned arg)
{
    static const uint8_t SH[12] = { 56, 57, 63, 55, 0, 60, 31, 56, 12, 20, 58, 1 };

    job_init(j, 2u, 1u, (int)(arg & 1u), 0);
    fill_src(j, s);
    fill_wgt(j, s);
    lane_params(j, s, MODE_CAL);
    for (unsigned e = 0; e < EITS_N_PE; e++)
        j->rq_sh[e] = SH[e];
}

/* ---------------------------------------------------------- the table ---- */

typedef void (*job_fn)(eits_job_t *j, uint32_t *s, unsigned arg);

typedef struct {
    const char *name;
    job_fn      fn;
    unsigned    arg;
} job_spec_t;

static const job_spec_t g_jobs[] = {
    /* a: K=4 N=8 random, ReLU off */
    { "a_rand_k4n8_s0",     b_random, RND(4, 8, 0, 0, MODE_RAND) },
    { "a_rand_k4n8_s1",     b_random, RND(4, 8, 0, 0, MODE_RAND) },
    { "a_rand_k4n8_s2",     b_random, RND(4, 8, 0, 0, MODE_RAND) },
    { "a_cal_k4n8",         b_random, RND(4, 8, 0, 0, MODE_CAL) },
    { "a_cal_k4n8_relu",    b_random, RND(4, 8, 1, 0, MODE_CAL) },
    { "a_cal_k4n8_s2",      b_random, RND(4, 8, 0, 0, MODE_CAL) },
    /* b: K=1 N=1 ReLU */
    { "b_k1n1_relu",        b_random, RND(1, 1, 1, 0, MODE_RAND) },
    { "b_k1n1_relu_cal",    b_random, RND(1, 1, 1, 0, MODE_CAL) },
    /* c: K=2 N=5 SKIP_RQ */
    { "c_k2n5_skiprq",      b_random, RND(2, 5, 0, 1, MODE_RAND) },
    { "c_k2n5_skiprq_relu", b_random, RND(2, 5, 1, 1, MODE_CAL) },
    { "c_skiprq_badshift",  b_skip_badshift, 0 },
    /* geometry sweep (stale data stays in the unused vectors / blocks) */
    { "s_k1n8_cal",         b_random, RND(1, 8, 0, 0, MODE_CAL) },
    { "s_k3n7_cal",         b_random, RND(3, 7, 0, 0, MODE_CAL) },
    { "s_k4n1_cal",         b_random, RND(4, 1, 0, 0, MODE_CAL) },
    { "s_k2n3_relu_cal",    b_random, RND(2, 3, 1, 0, MODE_CAL) },
    /* d: extremes */
    { "d_neg128_relu0",     b_neg128, 0 },
    { "d_neg128_relu1",     b_neg128, 1 },
    { "d_neg128_pos127",    b_neg_pos, 0 },
    { "d_exact_extremes",   b_exact, (0u << 1) | 0u },
    { "d_exact_s8edge_r0",  b_exact, (1u << 1) | 0u },
    { "d_exact_s8edge_r1",  b_exact, (1u << 1) | 1u },
    { "d_exact_small_m0",   b_exact, (2u << 1) | 0u },
    { "d_exact_small_m0_r1", b_exact, (2u << 1) | 1u },
    /* d: constructed round-half ties and near-ties */
    { "d_tie_0",            b_ties, (0u << 1) | 0u },
    { "d_tie_1",            b_ties, (1u << 1) | 0u },
    { "d_tie_2",            b_ties, (2u << 1) | 1u },
    { "d_tie_3",            b_ties, (3u << 1) | 0u },
    { "d_tie_4",            b_ties, (4u << 1) | 0u },
    { "d_tie_5",            b_ties, (5u << 1) | 1u },
    { "d_neartie_0",        b_near_ties, (0u << 1) | 0u },
    { "d_neartie_1",        b_near_ties, (1u << 1) | 1u },
    /* e: S32 overflow */
    { "e_ovf_k1n8",         b_ovf1, 0 },
    { "e_ovf_k4n2",         b_ovf2, 0 },
    /* f: SH > 55 */
    { "f_shift_err",        b_shift_err, 0 },
    { "f_shift_err_relu",   b_shift_err, 1 },
};

#define N_JOBS ((unsigned)(sizeof g_jobs / sizeof g_jobs[0]))

unsigned eits_jobs_count(void)
{
    return N_JOBS;
}

const char *eits_job_name(unsigned idx)
{
    return (idx < N_JOBS) ? g_jobs[idx].name : "?";
}

void eits_job_build(unsigned idx, eits_job_t *job)
{
    uint32_t s = job_seed(idx);
    g_jobs[idx].fn(job, &s, g_jobs[idx].arg);
}
