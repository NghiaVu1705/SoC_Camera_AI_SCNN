/*
 * fw3_check.h - minimal self-checking harness of the FW3 verification suite (independent of the author's tests).
 * CHECK() counts, prints the first failures, and the verdict line has the form
 *     <NAME>: PASS checks=N errors=0      /      <NAME>: FAIL checks=N errors=M
 */
#ifndef FW3_CHECK_H
#define FW3_CHECK_H

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static unsigned long g_checks, g_errors;
static unsigned long g_shown;
static int g_quiet;
#define FW3_MAX_SHOWN 40ul

#define CHECK(cond, ...)                                                                    \
    do {                                                                                    \
        g_checks++;                                                                         \
        if (!(cond)) {                                                                      \
            g_errors++;                                                                     \
            if (!g_quiet && g_shown < FW3_MAX_SHOWN) {                                                  \
                g_shown++;                                                                  \
                printf("  FAIL %s:%d: ", __FILE__, __LINE__);                               \
                printf(__VA_ARGS__);                                                        \
                printf("\n");                                                               \
            }                                                                               \
        }                                                                                   \
    } while (0)

/* a deviation from a statement of the author's own header/doc that the Spec does not decide: reported, not counted as an error */
static unsigned long g_obs;
#define OBSERVE(cond, ...)                                                                  \
    do {                                                                                    \
        if (!(cond)) {                                                                      \
            g_obs++;                                                                        \
            printf("OBSERVATION: ");                                                        \
            printf(__VA_ARGS__);                                                            \
            printf("\n");                                                                   \
        }                                                                                   \
    } while (0)

static int fw3_verdict(const char *name)
{
    printf("%s: %s checks=%lu errors=%lu observations=%lu\n", name, g_errors ? "FAIL" : "PASS", g_checks, g_errors, g_obs);
    fflush(stdout);
    return g_errors ? 1 : 0;
}

static inline uint32_t fw3_le32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static inline uint16_t fw3_le16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }

static __attribute__((unused)) uint8_t *fw3_slurp(const char *path, size_t *len)
{
    FILE *f = fopen(path, "rb");
    if (!f) {
        printf("FW3: cannot open %s\n", path);
        exit(3);
    }
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    uint8_t *b = (uint8_t *)malloc((size_t)n + 8u);
    if (!b || fread(b, 1, (size_t)n, f) != (size_t)n) {
        printf("FW3: cannot read %s\n", path);
        exit(3);
    }
    fclose(f);
    if (len)
        *len = (size_t)n;
    return b;
}

/* xorshift64*: fixed-seed generator of the tests */
static uint64_t g_rng = 0x9E3779B97F4A7C15ull;
static inline uint32_t rnd32(void)
{
    g_rng ^= g_rng >> 12;
    g_rng ^= g_rng << 25;
    g_rng ^= g_rng >> 27;
    return (uint32_t)((g_rng * 0x2545F4914F6CDD1Dull) >> 32);
}
static inline uint32_t rndn(uint32_t n) { return n ? rnd32() % n : 0u; }

#endif /* FW3_CHECK_H */
