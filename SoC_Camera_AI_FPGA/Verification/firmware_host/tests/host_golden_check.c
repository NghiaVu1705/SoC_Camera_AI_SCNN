/*
 * host_golden_check.c - checks src/eits_golden.c against the vector file made
 * by tools/gen_vectors.py (Python oracle + exact-rational model).
 *
 *   R lines: eits_requant()  ->  RQ8, SCALED32, rq_err, scaled32_err
 *   D lines: eits_acc_run()  ->  wrapped ACC and the sticky per-step mac_error
 *
 * Every vector is checked; the first 10 failures are printed. Exit 0 = PASS.
 * Build: cc -std=c11 -O2 -fsanitize=undefined,address -fno-sanitize-recover=undefined
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <inttypes.h>

#include "eits_golden.h"

#define LINE_MAX_LEN 16384

static int parse_ll(char **p, long long *v)
{
    char *end;
    *v = strtoll(*p, &end, 10);
    if (end == *p)
        return 0;
    *p = end;
    return 1;
}

int main(int argc, char **argv)
{
    if (argc != 2) {
        fprintf(stderr, "usage: %s vectors.txt\n", argv[0]);
        return 2;
    }
    FILE *f = fopen(argv[1], "r");
    if (!f) {
        perror(argv[1]);
        return 2;
    }

    static char line[LINE_MAX_LEN];
    unsigned long hdr_r = 0, hdr_d = 0;
    unsigned long n_r = 0, n_d = 0, bad_r = 0, bad_d = 0, malformed = 0;
    unsigned long relu_cnt = 0, tie_cnt = 0, err_cnt = 0, s32err_cnt = 0, macerr_cnt = 0;
    int have_header = 0;

    while (fgets(line, sizeof line, f)) {
        if (line[0] == '#') {
            if (sscanf(line, "# EITS-VECTORS 1 seed=%*d R=%lu D=%lu", &hdr_r, &hdr_d) == 2)
                have_header = 1;
            continue;
        }
        char *p = line + 1;
        if (line[0] == 'R') {
            long long v[8];
            int ok = 1;
            for (int i = 0; i < 8 && ok; i++)
                ok = parse_ll(&p, &v[i]);
            if (!ok) { malformed++; continue; }
            n_r++;
            eits_rq_t rq;
            eits_requant((int32_t)v[0], (uint32_t)v[1], (unsigned)v[2], (int)v[3], &rq);
            int good = (rq.rq8 == (int8_t)v[4]) && ((long long)rq.scaled32 == v[5]) &&
                       (rq.rq_err == v[6]) && (rq.s32_err == v[7]);
            relu_cnt += (v[3] != 0);
            err_cnt += (v[6] != 0);
            s32err_cnt += (v[7] != 0);
            if (v[2] >= 1 && v[2] <= 55) {
                uint64_t mag = (uint64_t)(v[0] < 0 ? -v[0] : v[0]) * (uint64_t)v[1];
                tie_cnt += ((mag & ((UINT64_C(1) << v[2]) - 1)) == (UINT64_C(1) << (v[2] - 1)));
            }
            if (!good) {
                if (bad_r < 10)
                    printf("FAIL R acc=%" PRId64 " m=%" PRId64 " sh=%" PRId64 " relu=%" PRId64
                           ": got rq8=%d sc32=%" PRId32 " rqe=%d s32e=%d, want %" PRId64 " %" PRId64
                           " %" PRId64 " %" PRId64 "\n",
                           (int64_t)v[0], (int64_t)v[1], (int64_t)v[2], (int64_t)v[3],
                           rq.rq8, rq.scaled32, rq.rq_err, rq.s32_err,
                           (int64_t)v[4], (int64_t)v[5], (int64_t)v[6], (int64_t)v[7]);
                bad_r++;
            }
        } else if (line[0] == 'D') {
            long long bias, k, acc_exp, err_exp, t;
            int8_t a[64], w[64];
            int ok = parse_ll(&p, &bias) && parse_ll(&p, &k) && k >= 1 && k <= 4;
            for (int i = 0; ok && i < 16 * k; i++) {
                ok = parse_ll(&p, &t);
                a[i] = (int8_t)t;
            }
            for (int i = 0; ok && i < 16 * k; i++) {
                ok = parse_ll(&p, &t);
                w[i] = (int8_t)t;
            }
            ok = ok && parse_ll(&p, &acc_exp) && parse_ll(&p, &err_exp);
            if (!ok) { malformed++; continue; }
            n_d++;
            unsigned merr = 0;
            int32_t acc = eits_acc_run((int32_t)bias, (unsigned)k, a, EITS_VEC_LEN, w, EITS_VEC_LEN, &merr);
            macerr_cnt += (err_exp != 0);
            if ((long long)acc != acc_exp || (long long)merr != err_exp) {
                if (bad_d < 10)
                    printf("FAIL D bias=%" PRId64 " k=%" PRId64 ": got acc=%" PRId32 " err=%u, want %" PRId64
                           " %" PRId64 "\n", (int64_t)bias, (int64_t)k, acc, merr,
                           (int64_t)acc_exp, (int64_t)err_exp);
                bad_d++;
            }
        } else if (line[0] != '\n') {
            malformed++;
        }
    }
    fclose(f);

    int count_ok = have_header && n_r == hdr_r && n_d == hdr_d;
    int pass = (bad_r == 0 && bad_d == 0 && malformed == 0 && count_ok && n_r >= 200000);
    printf("HOST-GOLDEN: %s (R=%lu bad=%lu, D=%lu bad=%lu, malformed=%lu, header_counts=%s)\n",
           pass ? "PASS" : "FAIL", n_r, bad_r, n_d, bad_d, malformed, count_ok ? "match" : "MISMATCH");
    printf("HOST-GOLDEN: coverage relu1=%lu exact_ties=%lu rq_err=%lu s32_err=%lu mac_err=%lu\n",
           relu_cnt, tie_cnt, err_cnt, s32err_cnt, macerr_cnt);
    return pass ? 0 : 1;
}
