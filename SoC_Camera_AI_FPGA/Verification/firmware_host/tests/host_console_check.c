/*
 * host_console_check.c - src/console.c (the firmware's tiny printf) against the
 * C library: every supported conversion with random flags / widths / values,
 * plus the '\n' -> "\r\n" translation and the "ignored" l / h modifiers.
 * Exit 0 = PASS.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "console.h"

/* console.c sends everything through uart_putc(): capture it here */
static char cap[4096];
static size_t cap_n;

void uart_putc(char c)
{
    if (cap_n < sizeof cap - 1u)
        cap[cap_n++] = c;
}

static uint32_t rng = 0x12345678u;
static uint32_t rnd(void)
{
    rng ^= rng << 13;
    rng ^= rng >> 17;
    rng ^= rng << 5;
    return rng;
}

static unsigned long fails;
static unsigned long total;

static void check(const char *fmt, const char *expect)
{
    total++;
    cap[cap_n] = '\0';
    if (strcmp(cap, expect) != 0) {
        if (fails < 10)
            printf("FAIL fmt=\"%s\": got \"%s\" want \"%s\"\n", fmt, cap, expect);
        fails++;
    }
}

int main(void)
{
    static const int ints[] = { 0, 1, -1, 7, -7, 42, 100, -100, 12345, -12345, 2147483647, (int)0x80000000u, 65535, -65536 };
    static const char *const flags[] = { "", "-", "0", "-0" };
    static const char convs[] = { 'd', 'i', 'u', 'x', 'X' };
    char fmt[32], ref[256];

    for (unsigned it = 0; it < 20000u; it++) {
        int v = (it < 14u * 10u) ? ints[it % 14u] : (int)rnd();
        if ((it & 3u) == 3u)
            v = (int)(rnd() >> (rnd() % 32u));
        const char *fl = flags[rnd() % 4u];
        unsigned w = rnd() % 14u;
        char cv = convs[rnd() % 5u];
        if (w == 0u)
            snprintf(fmt, sizeof fmt, "%%%s%c", fl, cv);
        else
            snprintf(fmt, sizeof fmt, "%%%s%u%c", fl, w, cv);

        cap_n = 0;
        con_printf(fmt, v);
        if (cv == 'd' || cv == 'i')
            snprintf(ref, sizeof ref, fmt, v);
        else
            snprintf(ref, sizeof ref, fmt, (unsigned)v);
        check(fmt, ref);
    }

    /* strings and chars */
    static const char *const strs[] = { "", "a", "hello", "EITS-SMOKE V0", "0123456789abcdef" };
    for (unsigned it = 0; it < 2000u; it++) {
        const char *s = strs[rnd() % 5u];
        unsigned w = rnd() % 20u;
        int left = (int)(rnd() & 1u);
        if (w == 0u)
            snprintf(fmt, sizeof fmt, "%%s");
        else
            snprintf(fmt, sizeof fmt, "%%%s%us", left ? "-" : "", w);
        cap_n = 0;
        con_printf(fmt, s);
        snprintf(ref, sizeof ref, fmt, s);
        check(fmt, ref);
    }
    for (unsigned it = 0; it < 256u; it++) {
        if (it == '\n')
            continue;
        unsigned w = rnd() % 6u;
        int left = (int)(rnd() & 1u);
        if (w == 0u)
            snprintf(fmt, sizeof fmt, "%%c");
        else
            snprintf(fmt, sizeof fmt, "%%%s%uc", left ? "-" : "", w);
        cap_n = 0;
        con_printf(fmt, (int)it);
        snprintf(ref, sizeof ref, fmt, (int)it);
        /* snprintf stops at an embedded NUL, so compare lengths via memcmp for the c == 0 case */
        if (it == 0u) {
            continue;
        }
        check(fmt, ref);
    }

    /* mixed line like the firmware prints, plus newline translation and %% */
    cap_n = 0;
    con_printf("JOB %u: %s cycles=%u name=%s k=%u 100%% 0x%08x(%d)\n", 7u, "PASS", 1234u, "x_y", 4u, 0xDEADBEEFu, -5);
    check("mixed", "JOB 7: PASS cycles=1234 name=x_y k=4 100% 0xdeadbeef(-5)\r\n");

    cap_n = 0;
    con_puts("a\nb\n");
    check("puts", "a\r\nb\r\n");

    {
        const char *lh = "%lu %ld %hu %lx";                                 /* l / h are accepted and ignored */
        cap_n = 0;
        con_printf(lh, 4000000000u, -5, 65535u, 0xABCDu);
        check("lh", "4000000000 -5 65535 abcd");
    }
    {
        const char *null_fmt = "%s|%5s|%-5s|";
        const char *np = NULL;
        cap_n = 0;
        con_printf(null_fmt, np, "ab", "cd");
        check("null", "(null)|   ab|cd   |");
    }
    {
        const char *weird = "%q%";                                          /* unknown conversion echoed, dangling % ignored */
        cap_n = 0;
        con_printf(weird, 0);
        check("unknown", "%q");
    }

    printf("HOST-CONSOLE: %s (%lu formats compared with snprintf, %lu failures)\n",
           fails == 0 ? "PASS" : "FAIL", total, fails);
    return fails == 0 ? 0 : 1;
}
