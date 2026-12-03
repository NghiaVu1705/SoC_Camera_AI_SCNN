/*
 * host_jobs_dump.c - dump the firmware's whole self-test job table (the inputs
 * AND the C golden results) as text on stdout, for tools/check_jobs.py.
 *
 *   JOB <idx> <name> <n_pix> <k> <relu> <skip>
 *   BIAS b0..b11 | M m0..m11 | SH s0..s11
 *   SRC <pix> <blk> v0..v15        (pix < n_pix, blk < k)
 *   WGT <blk> <pe> v0..v15         (blk < k)
 *   EXP <pix> acc0..11 rq8_0..11 scaled32_0..11 flags_a flags_b
 *   END
 */
#include <stdio.h>
#include <inttypes.h>

#include "eits_golden.h"
#include "eits_jobs.h"

int main(void)
{
    static eits_job_t job;
    static eits_result_t res;
    unsigned n = eits_jobs_count();

    printf("# EITS-JOBS 1 count=%u\n", n);
    for (unsigned idx = 0; idx < n; idx++) {
        eits_job_build(idx, &job);
        eits_golden_run(&job, &res);
        printf("JOB %u %s %u %u %u %u\n", idx, eits_job_name(idx), job.n_pix, job.k_blocks, job.relu_all, job.skip_rq);
        printf("BIAS");
        for (unsigned e = 0; e < EITS_N_PE; e++)
            printf(" %" PRId32, job.bias[e]);
        printf("\nM");
        for (unsigned e = 0; e < EITS_N_PE; e++)
            printf(" %" PRIu32, job.rq_m[e]);
        printf("\nSH");
        for (unsigned e = 0; e < EITS_N_PE; e++)
            printf(" %u", job.rq_sh[e]);
        printf("\n");
        for (unsigned p = 0; p < job.n_pix; p++)
            for (unsigned b = 0; b < job.k_blocks; b++) {
                printf("SRC %u %u", p, b);
                for (unsigned c = 0; c < EITS_VEC_LEN; c++)
                    printf(" %d", job.src[p][b][c]);
                printf("\n");
            }
        for (unsigned b = 0; b < job.k_blocks; b++)
            for (unsigned e = 0; e < EITS_N_PE; e++) {
                printf("WGT %u %u", b, e);
                for (unsigned c = 0; c < EITS_VEC_LEN; c++)
                    printf(" %d", job.wgt[b][e][c]);
                printf("\n");
            }
        for (unsigned p = 0; p < job.n_pix; p++) {
            const eits_pixel_t *q = &res.pix[p];
            printf("EXP %u", p);
            for (unsigned e = 0; e < EITS_N_PE; e++)
                printf(" %" PRId32, q->acc[e]);
            for (unsigned e = 0; e < EITS_N_PE; e++)
                printf(" %d", q->rq8[e]);
            for (unsigned e = 0; e < EITS_N_PE; e++)
                printf(" %" PRId32, q->scaled32[e]);
            printf(" %" PRIu32 " %" PRIu32 "\n", q->flags_a, q->flags_b);
        }
        printf("END\n");
    }
    return 0;
}
