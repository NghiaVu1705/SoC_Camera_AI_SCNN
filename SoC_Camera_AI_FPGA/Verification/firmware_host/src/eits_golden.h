/*
 * eits_golden.h - pure-C golden model of the EITS engine slice (V0 self-test
 * slice): S8 x S8 dot16 accumulate (ACC), RNE requant to S8 (RQ8) / scaled S32
 * (SCALED32), and the per-lane flags. No hardware access: the same file is
 * compiled by the firmware and by the host tests.
 *
 * Bit-exact with (and checked against, see tools/gen_vectors.py):
 *   hardware/fpga/rtl/eits_dot16.v         16 signed INT8 products, exact sum
 *   hardware/fpga/rtl/eits_mac_pe.v        block-sequential S32 accumulate:
 *        total = base + dot (33 bit), overflow = total[32] != total[31] on EVERY
 *        block step, the error flag is sticky across blocks, the stored value
 *        wraps modulo 2^32 at every step (so the final value is the modular sum)
 *   hardware/fpga/rtl/eits_requant_lane.v  product = acc * M (exact), RNE of
 *        product / 2^SH on the magnitude, sign restored, then
 *          RQ8      = clamp(r, relu ? 0 : -128, 127)
 *          SCALED32 = r if r fits S32 else 0 (+ scaled32_error)
 *          SH > 55  = RQ8 0, SCALED32 0, rq_error and scaled32_error both set
 *   scripts/requant_scalar_reference.py    requant_s8() oracle (RQ8, shift <= 55)
 * and with the register semantics of hardware/fpga/soc/ENGINE_CSR_V0.md section 2.
 */
#ifndef EITS_GOLDEN_H
#define EITS_GOLDEN_H

#include <stdint.h>

/* ---- engine slice geometry (ENGINE_CSR_V0.md: CAPS) ---- */
#define EITS_N_PE     12u     /* lanes (PEs) */
#define EITS_K_MAX    4u      /* 16-channel input blocks */
#define EITS_PIX_MAX  8u      /* pixels per job */
#define EITS_VEC_LEN  16u     /* S8 channels per block */
#define EITS_SH_MAX   55u     /* largest valid requant shift (6-bit field, >55 = error) */
#define EITS_M_MASK   0x00FFFFFFu
#define EITS_SH_MASK  0x3Fu

/* One self-test job: everything the CPU writes into the CSR windows. */
typedef struct {
    uint8_t  n_pix;                                         /* 1..EITS_PIX_MAX */
    uint8_t  k_blocks;                                      /* 1..EITS_K_MAX */
    uint8_t  relu_all;                                      /* ST_CFG.RELU_ALL */
    uint8_t  skip_rq;                                       /* ST_CFG.SKIP_RQ */
    int32_t  bias[EITS_N_PE];                               /* S32 per lane */
    uint32_t rq_m[EITS_N_PE];                               /* U24 per lane */
    uint8_t  rq_sh[EITS_N_PE];                              /* 6 bit per lane (0..63) */
    int8_t   src[EITS_PIX_MAX][EITS_K_MAX][EITS_VEC_LEN];   /* [pix][blk][ch], broadcast to all lanes */
    int8_t   wgt[EITS_K_MAX][EITS_N_PE][EITS_VEC_LEN];      /* [blk][lane][ch], shared by all pixels */
} eits_job_t;

/* Result of one pixel, in the register layout of RESULT (ENGINE_CSR_V0.md). */
typedef struct {
    int32_t  acc[EITS_N_PE];        /* +0x00..+0x2C */
    int8_t   rq8[EITS_N_PE];        /* +0x30..+0x38 (packed 4 per word on the bus) */
    int32_t  scaled32[EITS_N_PE];   /* +0x40..+0x6C */
    uint32_t flags_a;               /* +0x70: [11:0] mac_error, [27:16] rq_error */
    uint32_t flags_b;               /* +0x74: [11:0] scaled32_error */
    uint32_t rsvd[3];               /* +0x3C, +0x78, +0x7C: read 0 */
} eits_pixel_t;

typedef struct {
    eits_pixel_t pix[EITS_PIX_MAX];
} eits_result_t;

#define EITS_FLAGS_A_MASK 0x0FFF0FFFu   /* defined bits of FLAGS_A */
#define EITS_FLAGS_B_MASK 0x00000FFFu   /* defined bits of FLAGS_B */

/* requant output of one lane */
typedef struct {
    int8_t   rq8;
    int32_t  scaled32;
    uint8_t  rq_err;        /* shift > 55 */
    uint8_t  s32_err;       /* scaled32_error: shift > 55 or result outside S32 */
} eits_rq_t;

/* Sum of 16 signed INT8 products (|result| <= 262144). */
int32_t eits_dot16(const int8_t *a, const int8_t *w);

/*
 * Block-sequential accumulate exactly like eits_mac_pe: start from `bias`, add
 * dot16 of block b = (a + b*a_stride, w + b*w_stride) for b < k. Returns the
 * wrapped S32 value; *mac_err = 1 if ANY step overflowed (sticky).
 */
int32_t eits_acc_run(int32_t bias, unsigned k,
                     const int8_t *a, unsigned a_stride,
                     const int8_t *w, unsigned w_stride,
                     unsigned *mac_err);

/* RNE requant of one lane. Preconditions: m <= 0xFFFFFF; any sh 0..63. */
void eits_requant(int32_t acc, uint32_t m, unsigned sh, int relu, eits_rq_t *out);

/* Golden result of a whole job (only pixels < n_pix are filled; the rest is 0). */
void eits_golden_run(const eits_job_t *job, eits_result_t *out);

/* Report callback for eits_result_diff: lane = EITS_LANE_NA for non-lane fields. */
#define EITS_LANE_NA 0xFFu
typedef void (*eits_diff_cb)(void *ctx, unsigned pix, unsigned lane, const char *field,
                             uint32_t hw, uint32_t exp);

/*
 * Compare a hardware result with the golden result for pixels < n_pix: every
 * lane's ACC / RQ8 / SCALED32, the mac / rq / scaled32 error bits, the reserved
 * bits of FLAGS_A / FLAGS_B and the reserved words. Returns the number of
 * mismatching fields; `cb` (may be NULL) is called for each one.
 */
unsigned eits_result_diff(const eits_result_t *hw, const eits_result_t *exp,
                          unsigned n_pix, eits_diff_cb cb, void *ctx);

#endif /* EITS_GOLDEN_H */
