/*
 * eits_jobs.h - the deterministic table of self-test jobs run by main.c.
 *
 * Every job is built from its index alone (own xorshift32 seed), so any job can
 * be regenerated in isolation on the host: tests/host_jobs_dump.c dumps the whole
 * table and tools/check_jobs.py re-computes every expected result with the
 * Python oracle and checks that the table covers the required categories.
 *
 * Coverage (see eits_jobs.c):
 *   a  K=4 N=8 random S8 data, bias in [-2^20, 2^20], M random U24, SH random 0..55
 *   b  K=1 N=1 ReLU
 *   c  K=2 N=5 SKIP_RQ (plus a SKIP_RQ job with illegal shifts)
 *   d  extremes: all weights and activations -128 with large biases, SH = 0 / 55,
 *      M = 0xFFFFFF / 0, constructed round-half ties and near-ties, S8 and S32
 *      boundaries
 *   e  S32 accumulate overflow (single block and block-sequential, both signs)
 *   f  SH > 55 on several lanes (rq_error, RQ8 = 0, SCALED32 = 0)
 */
#ifndef EITS_JOBS_H
#define EITS_JOBS_H

#include "eits_golden.h"

unsigned    eits_jobs_count(void);
const char *eits_job_name(unsigned idx);
void        eits_job_build(unsigned idx, eits_job_t *job);

#endif /* EITS_JOBS_H */
