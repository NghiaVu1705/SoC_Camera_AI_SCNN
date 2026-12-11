/*
 * fw2v_check.h - self-checking helpers of the independent FW2 verification suite
 * (Verification/fw_p10/fw2).  Written from Spec v2.4 Appendix D and the Firmware Plan rows
 * F6-03..F6-06 / F7-03 only; nothing here is taken from the lane's own tests.
 *
 * Every test program prints one verdict line
 *     FW2V-<NAME>: PASS checks=N errors=0     or     FW2V-<NAME>: FAIL checks=N errors=M
 * and exits non-zero on any failed check.  All randomness is a fixed-seed xorshift64*.
 */
#ifndef FW2V_CHECK_H
#define FW2V_CHECK_H

#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static unsigned long long g_v_checks;
static unsigned long long g_v_errors;
static const char *g_v_name = "FW2V";
static unsigned g_v_print_limit = 40;
/* soft mode: findings about hypothetical hardware variants (robustness probes) are printed as SOFT-FAIL and counted apart */
static int g_v_soft;
static unsigned long long g_v_soft_fails;

#define V_CHECK(cond, ...)                                                           \
    do {                                                                             \
        g_v_checks++;                                                                \
        if (!(cond)) {                                                               \
            if (g_v_soft) {                                                          \
                g_v_soft_fails++;                                                    \
                if (g_v_soft_fails <= g_v_print_limit) {                             \
                    printf("FW2V-%s: SOFT-FAIL %s:%d: ", g_v_name, __FILE__, __LINE__); \
                    printf(__VA_ARGS__);                                             \
                    printf("\n");                                                    \
                }                                                                    \
            } else {                                                                 \
                g_v_errors++;                                                        \
                if (g_v_errors <= g_v_print_limit) {                                 \
                    printf("FW2V-%s: FAIL %s:%d: ", g_v_name, __FILE__, __LINE__);   \
                    printf(__VA_ARGS__);                                             \
                    printf("\n");                                                    \
                }                                                                    \
            }                                                                        \
        }                                                                            \
    } while (0)

/* a property that holds in every circumstance (also in soft mode): counted as an error even for hypothetical hardware */
#define V_HARD(cond, ...)                                                            \
    do {                                                                             \
        int v_saved_soft = g_v_soft;                                                 \
        g_v_soft = 0;                                                                \
        V_CHECK(cond, __VA_ARGS__);                                                  \
        g_v_soft = v_saved_soft;                                                     \
    } while (0)

/* a check that must not be counted twice (setup problems of the suite itself) */
#define V_FATAL(...)                                                                 \
    do {                                                                             \
        printf("FW2V-%s: FATAL %s:%d: ", g_v_name, __FILE__, __LINE__);              \
        printf(__VA_ARGS__);                                                         \
        printf("\n");                                                                \
        exit(2);                                                                     \
    } while (0)

static inline void v_begin(const char *name)
{
    const char *e = getenv("FW2V_PRINT_LIMIT");
    g_v_name = name;
    if (e && *e)
        g_v_print_limit = (unsigned)atoi(e);
}

static inline int v_finish(void)
{
    if (g_v_errors == 0) {
        if (g_v_soft_fails)
            printf("FW2V-%s: PASS checks=%llu errors=0 soft_findings=%llu\n", g_v_name, g_v_checks, g_v_soft_fails);
        else
            printf("FW2V-%s: PASS checks=%llu errors=0\n", g_v_name, g_v_checks);
        return 0;
    }
    printf("FW2V-%s: FAIL checks=%llu errors=%llu soft_findings=%llu\n", g_v_name, g_v_checks, g_v_errors, g_v_soft_fails);
    return 1;
}

/* ---- deterministic RNG -------------------------------------------------------------------------- */
static uint64_t g_v_rng = 0x9E3779B97F4A7C15ull;
static inline void v_seed(uint64_t s) { g_v_rng = s ? s : 0x9E3779B97F4A7C15ull; }
static inline uint64_t v_rand64(void)
{
    uint64_t x = g_v_rng;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    g_v_rng = x;
    return x * 0x2545F4914F6CDD1Dull;
}
static inline uint32_t v_rand32(void) { return (uint32_t)(v_rand64() >> 32); }
/* uniform in [0, n) (n > 0) */
static inline uint32_t v_below(uint32_t n) { return (uint32_t)(((v_rand64() >> 32) * (uint64_t)n) >> 32); }
/* uniform in [lo, hi] */
static inline int32_t v_range(int32_t lo, int32_t hi) { return lo + (int32_t)v_below((uint32_t)(hi - lo + 1)); }
static inline int v_chance(unsigned percent) { return v_below(100) < percent; }

/* ---- independent reference CRC-32 (IEEE 802.3, reflected) and COBS ------------------------------- */
static inline uint32_t v_crc32(const void *data, size_t n)
{
    const uint8_t *p = (const uint8_t *)data;
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = 0; i < n; i++) {
        crc ^= p[i];
        for (int b = 0; b < 8; b++)
            crc = (crc >> 1) ^ (0xEDB88320u & (uint32_t)(-(int32_t)(crc & 1u)));
    }
    return ~crc;
}

/* COBS encode: returns the encoded length, out must have n + n/254 + 2 bytes.  optimal = 1 omits the code byte that
 * the Cheshire reference code appends after a final block of exactly 254 non-zero bytes (both forms are valid COBS) */
static inline size_t v_cobs_encode2(const uint8_t *in, size_t n, uint8_t *out, int optimal)
{
    size_t code_pos = 0, o = 1, run = 1;
    int just_flushed = 0;
    out[0] = 0;
    for (size_t i = 0; i < n; i++) {
        just_flushed = 0;
        if (in[i] == 0) {
            out[code_pos] = (uint8_t)run;
            code_pos = o++;
            out[code_pos] = 0;
            run = 1;
        } else {
            out[o++] = in[i];
            run++;
            if (run == 0xFF) {
                out[code_pos] = (uint8_t)run;
                code_pos = o++;
                out[code_pos] = 0;
                run = 1;
                just_flushed = 1;
            }
        }
    }
    if (just_flushed && optimal)
        return o - 1u;
    out[code_pos] = (uint8_t)run;
    return o;
}
static inline size_t v_cobs_encode(const uint8_t *in, size_t n, uint8_t *out)
{
    return v_cobs_encode2(in, n, out, 1);
}

/* COBS decode (no delimiter in the input): returns decoded length or -1 when malformed */
static inline long v_cobs_decode(const uint8_t *in, size_t n, uint8_t *out, size_t cap)
{
    size_t i = 0, o = 0;
    while (i < n) {
        unsigned code = in[i++];
        if (code == 0)
            return -1;
        for (unsigned k = 1; k < code; k++) {
            if (i >= n)
                return -1;
            if (in[i] == 0)
                return -1;
            if (o >= cap)
                return -1;
            out[o++] = in[i++];
        }
        if (code != 0xFF && i < n) {
            if (o >= cap)
                return -1;
            out[o++] = 0;
        }
    }
    return (long)o;
}

static inline void v_wr32le(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)v;
    p[1] = (uint8_t)(v >> 8);
    p[2] = (uint8_t)(v >> 16);
    p[3] = (uint8_t)(v >> 24);
}
static inline uint32_t v_rd32le(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

/* read a whole file into malloc memory */
static inline uint8_t *v_read_file(const char *path, size_t *n_out)
{
    FILE *f = fopen(path, "rb");
    if (!f)
        V_FATAL("cannot open %s", path);
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    uint8_t *buf = (uint8_t *)malloc((size_t)n + 8u);
    if (!buf || fread(buf, 1, (size_t)n, f) != (size_t)n)
        V_FATAL("cannot read %s", path);
    fclose(f);
    if (n_out)
        *n_out = (size_t)n;
    return buf;
}

#endif /* FW2V_CHECK_H */
