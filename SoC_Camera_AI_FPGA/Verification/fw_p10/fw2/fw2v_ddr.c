/* fw2v_ddr.c - see fw2v_ddr.h */
#include "fw2v_ddr.h"

#include <stdlib.h>
#include <string.h>

#include "eits_p10_mem.h"

#define DDR_PAGE_SHIFT 12u
#define DDR_PAGE_BYTES (1u << DDR_PAGE_SHIFT)
#define DDR_PAGES      (0x40000000u >> DDR_PAGE_SHIFT)

typedef struct {
    uint8_t data[DDR_PAGE_BYTES];
    uint32_t wr[DDR_PAGE_BYTES / 4u / 32u];   /* one bit per 32-bit word written by the CPU */
} DdrPage;

static DdrPage **g_pages;

unsigned long long ddr_n_rd32, ddr_n_wr32, ddr_n_misaligned;
uint32_t ddr_first_misaligned;

static DdrPage *page_of(uint32_t addr, int create)
{
    uint32_t pi = addr >> DDR_PAGE_SHIFT;
    if (pi >= DDR_PAGES)
        return NULL;
    if (!g_pages)
        g_pages = (DdrPage **)calloc(DDR_PAGES, sizeof(DdrPage *));
    if (!g_pages[pi] && create)
        g_pages[pi] = (DdrPage *)calloc(1, sizeof(DdrPage));
    return g_pages[pi];
}

static int bus_owns(void *ctx, uintptr_t address)
{
    (void)ctx;
    return address < 0x40000000u;
}

static uint32_t bus_rd32(void *ctx, uintptr_t address)
{
    (void)ctx;
    ddr_n_rd32++;
    if (address & 3u) {
        if (!ddr_n_misaligned)
            ddr_first_misaligned = (uint32_t)address;
        ddr_n_misaligned++;
        address &= ~(uintptr_t)3u;
    }
    DdrPage *pg = page_of((uint32_t)address, 0);
    if (!pg)
        return 0;
    uint32_t v;
    memcpy(&v, &pg->data[address & (DDR_PAGE_BYTES - 1u)], 4);
    return v;
}

static void bus_wr32(void *ctx, uintptr_t address, uint32_t value)
{
    (void)ctx;
    ddr_n_wr32++;
    if (address & 3u) {
        if (!ddr_n_misaligned)
            ddr_first_misaligned = (uint32_t)address;
        ddr_n_misaligned++;
        address &= ~(uintptr_t)3u;
    }
    DdrPage *pg = page_of((uint32_t)address, 1);
    uint32_t off = (uint32_t)address & (DDR_PAGE_BYTES - 1u);
    memcpy(&pg->data[off], &value, 4);
    uint32_t w = off >> 2;
    pg->wr[w >> 5] |= 1u << (w & 31u);
}

static const EitsP10HostBus g_bus = { bus_owns, bus_rd32, bus_wr32, NULL };

void ddr_reset(void)
{
    if (g_pages) {
        for (uint32_t i = 0; i < DDR_PAGES; i++) {
            free(g_pages[i]);
            g_pages[i] = NULL;
        }
    }
    ddr_n_rd32 = ddr_n_wr32 = ddr_n_misaligned = 0;
    ddr_first_misaligned = 0;
}

void ddr_init(void)
{
    ddr_reset();
    eits_p10_host_bus = &g_bus;
}

void ddr_uninstall(void)
{
    eits_p10_host_bus = NULL;
}

void ddr_poke(uint32_t addr, const void *src, size_t n)
{
    const uint8_t *s = (const uint8_t *)src;
    while (n) {
        DdrPage *pg = page_of(addr, 1);
        uint32_t off = addr & (DDR_PAGE_BYTES - 1u);
        size_t k = DDR_PAGE_BYTES - off;
        if (k > n)
            k = n;
        memcpy(&pg->data[off], s, k);
        s += k;
        addr += (uint32_t)k;
        n -= k;
    }
}

void ddr_poke_fill(uint32_t addr, uint8_t value, size_t n)
{
    while (n) {
        DdrPage *pg = page_of(addr, 1);
        uint32_t off = addr & (DDR_PAGE_BYTES - 1u);
        size_t k = DDR_PAGE_BYTES - off;
        if (k > n)
            k = n;
        memset(&pg->data[off], value, k);
        addr += (uint32_t)k;
        n -= k;
    }
}

void ddr_peek(uint32_t addr, void *dst, size_t n)
{
    uint8_t *d = (uint8_t *)dst;
    while (n) {
        DdrPage *pg = page_of(addr, 0);
        uint32_t off = addr & (DDR_PAGE_BYTES - 1u);
        size_t k = DDR_PAGE_BYTES - off;
        if (k > n)
            k = n;
        if (pg)
            memcpy(d, &pg->data[off], k);
        else
            memset(d, 0, k);
        d += k;
        addr += (uint32_t)k;
        n -= k;
    }
}

uint32_t ddr_peek32(uint32_t addr)
{
    uint32_t v;
    ddr_peek(addr, &v, 4);
    return v;
}

void ddr_cov_clear(void)
{
    if (!g_pages)
        return;
    for (uint32_t i = 0; i < DDR_PAGES; i++)
        if (g_pages[i])
            memset(g_pages[i]->wr, 0, sizeof g_pages[i]->wr);
}

unsigned long long ddr_cov_words(void)
{
    unsigned long long n = 0;
    if (!g_pages)
        return 0;
    for (uint32_t i = 0; i < DDR_PAGES; i++) {
        if (!g_pages[i])
            continue;
        for (unsigned k = 0; k < DDR_PAGE_BYTES / 4u / 32u; k++)
            n += (unsigned long long)__builtin_popcount(g_pages[i]->wr[k]);
    }
    return n;
}

unsigned long long ddr_cov_outside(const DdrRange *ok, unsigned n, uint32_t *first)
{
    unsigned long long bad = 0;
    if (first)
        *first = 0;
    if (!g_pages)
        return 0;
    for (uint32_t i = 0; i < DDR_PAGES; i++) {
        if (!g_pages[i])
            continue;
        for (uint32_t w = 0; w < DDR_PAGE_BYTES / 4u; w++) {
            if (!(g_pages[i]->wr[w >> 5] & (1u << (w & 31u))))
                continue;
            uint32_t a = (i << DDR_PAGE_SHIFT) | (w << 2);
            int inside = 0;
            for (unsigned r = 0; r < n; r++)
                if (a >= ok[r].base && (uint64_t)a < (uint64_t)ok[r].base + ok[r].bytes) {
                    inside = 1;
                    break;
                }
            if (!inside) {
                if (!bad && first)
                    *first = a;
                bad++;
            }
        }
    }
    return bad;
}

int ddr_cov_covered(uint32_t addr, uint32_t bytes)
{
    uint32_t a = addr & ~3u;
    uint32_t end = addr + bytes;
    for (; a < end; a += 4u) {
        DdrPage *pg = page_of(a, 0);
        if (!pg)
            return 0;
        uint32_t w = (a & (DDR_PAGE_BYTES - 1u)) >> 2;
        if (!(pg->wr[w >> 5] & (1u << (w & 31u))))
            return 0;
    }
    return 1;
}
