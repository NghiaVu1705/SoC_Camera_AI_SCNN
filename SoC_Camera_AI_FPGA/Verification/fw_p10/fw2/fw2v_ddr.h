/*
 * fw2v_ddr.h - model of the CPU -> DDR path of the P10 image for the independent FW2 suite.
 *
 * Spec v2.4 D.6: the AHB64 bridge answers aligned 32-bit and 64-bit accesses only.  The firmware
 * under test reaches DDR (byte addresses below 0x4000_0000) through the host-bus hook of
 * eits_p10_mem.h, which hands this model ONE aligned 32-bit access at a time.  The model
 *   - keeps a sparse 1 GiB memory (4 KiB pages on demand, zero-filled),
 *   - counts every access and flags a misaligned one,
 *   - records every 32-bit word the CPU wrote (write coverage) so that a test can prove that the
 *     firmware wrote nothing outside the regions it is allowed to touch.
 * Sub-word (byte / halfword) accesses cannot reach the hook at all: a firmware that dereferences a
 * DDR address with a narrow type dies on the unmapped host address (ASAN/SIGSEGV), which a test
 * reports as a failure of the program under test.
 */
#ifndef FW2V_DDR_H
#define FW2V_DDR_H

#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint32_t base;
    uint32_t bytes;
} DdrRange;

void ddr_init(void);    /* install the bus model into eits_p10_host_bus and clear it */
void ddr_reset(void);   /* clear memory, coverage and counters (the model stays installed) */
void ddr_uninstall(void);

/* back-door access of the test bench (not a CPU access: not counted, not part of the coverage) */
void ddr_poke(uint32_t addr, const void *src, size_t n);
void ddr_peek(uint32_t addr, void *dst, size_t n);
void ddr_poke_fill(uint32_t addr, uint8_t value, size_t n);
uint32_t ddr_peek32(uint32_t addr);

extern unsigned long long ddr_n_rd32, ddr_n_wr32;
extern unsigned long long ddr_n_misaligned;   /* AHB ERROR in hardware */
extern uint32_t ddr_first_misaligned;

/* write coverage */
void ddr_cov_clear(void);
unsigned long long ddr_cov_words(void);
/* number of CPU-written words that lie outside every range of ok[0..n); *first gets the first such address */
unsigned long long ddr_cov_outside(const DdrRange *ok, unsigned n, uint32_t *first);
/* 1 when every word of [addr, addr+bytes) has been written by the CPU */
int ddr_cov_covered(uint32_t addr, uint32_t bytes);

#endif /* FW2V_DDR_H */
