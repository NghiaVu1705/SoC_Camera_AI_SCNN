/*
 * fw3_bus.h - independent host model of the AHB64 bridge and the DDR behind it (Spec D.6, ICD 'DMA, phan xu DDR va cau CPU').
 *
 * The bridge answers aligned 32-bit and 64-bit accesses only; a byte, halfword, misaligned or unmapped access is an AHB ERROR.
 * Every 32-bit access the firmware issues through the word-granular helpers of src/eits_p10_mem.h to an address below
 * 0x4000_0000 lands in bus_rd32/bus_wr32 here.  An ERROR is counted and described, a read then returns 0xDEADBEEF and a write
 * has no effect.  The fake DDR addresses are not host pointers: dereferencing one directly (a byte or halfword access the real
 * bridge would reject) crashes the test.
 *
 * Own implementation (the suite does not use tests/p10_ddr_mock.h).  Cycle bookkeeping: every accepted read adds bus_rd_cyc,
 * every write bus_wr_cyc to bus_cycles (parameters of the F6-08 model; the default values are the calibrated 18 / 10 hclk cycles).
 */
#ifndef FW3_BUS_H
#define FW3_BUS_H

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "eits_p10_mem.h"

#define BUS_MAX_WIN 16

typedef struct {
    uintptr_t base;
    size_t bytes;
    uint8_t *mem;
    const char *name;
    unsigned long rd, wr;
} BusWin;

typedef struct {
    BusWin win[BUS_MAX_WIN];
    unsigned nwin;
    unsigned long rd, wr, err;
    char first_err[200];
    uint64_t cycles;
    unsigned rd_cyc, wr_cyc;
    uintptr_t last_rd;
    /* optional observer of every accepted access: returns non-zero for a forbidden one (counted in hook_bad) */
    int (*hook)(void *ctx, uintptr_t a, int wr);
    void *hook_ctx;
    unsigned long hook_bad;
    uintptr_t first_bad;
} Bus;

#define BUS_FN static __attribute__((unused))
static Bus g_bus = { .rd_cyc = 18u, .wr_cyc = 10u };

BUS_FN BusWin *bus_find(uintptr_t a, unsigned bytes)
{
    for (unsigned i = 0; i < g_bus.nwin; i++) {
        BusWin *w = &g_bus.win[i];
        if (a >= w->base && a - w->base + bytes <= w->bytes)
            return w;
    }
    return NULL;
}

BUS_FN void bus_error(uintptr_t a, unsigned bytes, int wr, const char *why)
{
    if (g_bus.err == 0)
        snprintf(g_bus.first_err, sizeof g_bus.first_err, "%u-byte %s at 0x%08lX: %s", bytes, wr ? "write" : "read",
                 (unsigned long)a, why);
    g_bus.err++;
}

/* the rule of eits_p10_ahb64_bridge.v: 0 = accepted, -1 = ERROR */
BUS_FN int bus_access(uintptr_t a, unsigned bytes, int wr)
{
    if (bytes != 4u && bytes != 8u) {
        bus_error(a, bytes, wr, "byte/halfword access (32/64 bit only)");
        return -1;
    }
    if (a % bytes) {
        bus_error(a, bytes, wr, "misaligned");
        return -1;
    }
    if (!bus_find(a, bytes)) {
        bus_error(a, bytes, wr, "outside every mapped window");
        return -1;
    }
    return 0;
}

BUS_FN int bus_owns(void *ctx, uintptr_t a)
{
    (void)ctx;
    return a < 0x40000000u;
}

BUS_FN uint32_t bus_rd32(void *ctx, uintptr_t a)
{
    (void)ctx;
    if (bus_access(a, 4u, 0))
        return 0xDEADBEEFu;
    BusWin *w = bus_find(a, 4u);
    uint32_t v;
    if (g_bus.hook && g_bus.hook(g_bus.hook_ctx, a, 0)) {
        if (g_bus.hook_bad++ == 0)
            g_bus.first_bad = a;
    }
    memcpy(&v, w->mem + (a - w->base), 4u);
    g_bus.rd++;
    w->rd++;
    g_bus.cycles += g_bus.rd_cyc;
    g_bus.last_rd = a;
    return v;
}

BUS_FN void bus_wr32(void *ctx, uintptr_t a, uint32_t v)
{
    (void)ctx;
    if (bus_access(a, 4u, 1))
        return;
    BusWin *w = bus_find(a, 4u);
    if (g_bus.hook && g_bus.hook(g_bus.hook_ctx, a, 1)) {
        if (g_bus.hook_bad++ == 0)
            g_bus.first_bad = a;
    }
    memcpy(w->mem + (a - w->base), &v, 4u);
    g_bus.wr++;
    w->wr++;
    g_bus.cycles += g_bus.wr_cyc;
}

static const EitsP10HostBus g_bus_ops = { bus_owns, bus_rd32, bus_wr32, NULL };

BUS_FN int bus_install(void)
{
    int local = 0;
    void *heap = malloc(16);
    int ok = (uintptr_t)&local >= 0x40000000u && (uintptr_t)heap >= 0x40000000u && (uintptr_t)&g_bus >= 0x40000000u;
    free(heap);
    if (!ok)
        return -1;
    eits_p10_host_bus = &g_bus_ops;
    return 0;
}

BUS_FN uint8_t *bus_map(uintptr_t base, size_t bytes, const char *name)
{
    if (g_bus.nwin >= BUS_MAX_WIN)
        return NULL;
    BusWin *w = &g_bus.win[g_bus.nwin++];
    w->base = base;
    w->bytes = bytes;
    w->name = name;
    w->mem = (uint8_t *)calloc(1u, bytes);
    return w->mem;
}

BUS_FN void bus_unmap_all(void)
{
    for (unsigned i = 0; i < g_bus.nwin; i++)
        free(g_bus.win[i].mem);
    g_bus.nwin = 0;
}

BUS_FN void bus_clear_counters(void)
{
    g_bus.rd = g_bus.wr = g_bus.err = 0;
    g_bus.cycles = 0;
    g_bus.hook_bad = 0;
    g_bus.first_bad = 0;
    g_bus.first_err[0] = '\0';
    for (unsigned i = 0; i < g_bus.nwin; i++)
        g_bus.win[i].rd = g_bus.win[i].wr = 0;
}

/* the checker itself can fail: every non-conforming access class is rejected, conforming ones accepted;
 * returns the number of wrong verdicts */
BUS_FN unsigned bus_selftest(void)
{
    unsigned bad = 0;
    uint8_t *m = bus_map(0x0E000000u, 64u, "selftest");
    if (!m)
        return 1u;
    bus_clear_counters();
#define EXPECT(call, want) do { if ((call) != (want)) bad++; } while (0)
    EXPECT(bus_access(0x0E000000u, 4u, 0), 0);
    EXPECT(bus_access(0x0E000004u, 4u, 1), 0);
    EXPECT(bus_access(0x0E000008u, 8u, 0), 0);
    EXPECT(bus_access(0x0E000010u, 8u, 1), 0);
    if (g_bus.err)
        bad++;
    EXPECT(bus_access(0x0E000001u, 1u, 0), -1);
    EXPECT(bus_access(0x0E000001u, 1u, 1), -1);
    EXPECT(bus_access(0x0E000002u, 2u, 0), -1);
    EXPECT(bus_access(0x0E000002u, 2u, 1), -1);
    EXPECT(bus_access(0x0E000002u, 4u, 0), -1);
    EXPECT(bus_access(0x0E000004u, 8u, 1), -1);
    EXPECT(bus_access(0x0E000040u, 4u, 0), -1);
    EXPECT(bus_access(0x0F000000u, 4u, 1), -1);
    if (g_bus.err != 8u)
        bad++;
    memset(m, 0x11, 64u);
    bus_wr32(NULL, 0x0E000002u, 0xAABBCCDDu);
    if (m[0] != 0x11 || m[2] != 0x11 || m[5] != 0x11)
        bad++;
    if (bus_rd32(NULL, 0x0E000002u) != 0xDEADBEEFu)
        bad++;
    bus_wr32(NULL, 0x0E000008u, 0x04030201u);
    if (m[8] != 1 || m[11] != 4 || bus_rd32(NULL, 0x0E000008u) != 0x04030201u)
        bad++;
#undef EXPECT
    bus_unmap_all();
    bus_clear_counters();
    return bad;
}

#endif /* FW3_BUS_H */
