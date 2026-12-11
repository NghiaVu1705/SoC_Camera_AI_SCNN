/*
 * eits_engine.h - polling driver of the EITS engine slice (V0 self-test slice).
 *
 * Flow of one job (ENGINE_CSR_V0.md section 2):
 *   eits_load_job()      write BIAS / RQ_M / RQ_SH, the SRC vectors, the WEIGHT
 *                        blocks and ST_CFG (32-bit word writes only)
 *   eits_submit(id)      write JOB_SUBMIT (id != 0)
 *   eits_wait_done()     poll STATUS.DONE and the IRQ_STATUS.JOB_DONE latch with a
 *                        bounded timeout, bail out on STATUS.GUARD_FAILED
 *   eits_read_results()  read RESULT of pixels < n_pix
 *   eits_clear_irq()     write 1 to IRQ_STATUS[0] (W1C)
 * All waits are bounded by mcycle AND by an iteration cap, so a dead engine or a
 * stuck counter can never hang the firmware.
 */
#ifndef EITS_ENGINE_H
#define EITS_ENGINE_H

#include <stdint.h>
#include "eits_golden.h"
#include "eits_regs.h"

/* return codes */
#define EITS_OK              0
#define EITS_E_TIMEOUT      (-1)   /* nothing happened within the timeout */
#define EITS_E_FAULT        (-2)   /* STATUS.GUARD_FAILED (or IRQ_STATUS.FAULT) is set */
#define EITS_E_BUSY         (-3)   /* engine not idle where idle is required */
#define EITS_E_ARG          (-5)   /* job geometry out of range */
#define EITS_E_UNEXPECTED   (-6)   /* DONE where a fault was expected */

/* mcycle is 800 MHz */
#define EITS_TIMEOUT_JOB_CYCLES    (AE350_CPU_CLK_HZ / 500u)    /* 2 ms; HW times out after 4096 clk_neural */
#define EITS_TIMEOUT_SHORT_CYCLES  (AE350_CPU_CLK_HZ / 1000u)   /* 1 ms */
#define EITS_POLL_MAX_ITERS        2000000u

typedef struct {
    uint32_t status;        /* last STATUS read */
    uint32_t irq;           /* last IRQ_STATUS read */
    uint32_t polls;         /* polling rounds (one STATUS + one IRQ_STATUS read each) */
    uint32_t waited;        /* mcycle cycles spent waiting */
    uint8_t  latch;         /* IRQ_STATUS.JOB_DONE was set at the last poll */
    uint8_t  done_bit;      /* STATUS.DONE was set at the last poll */
} eits_wait_t;

/* raw ENGINE register access (offset inside the slot) */
static inline uint32_t eits_rd(uint32_t off)             { return mmio_rd32(EITS_ENGINE_BASE + off); }
static inline void     eits_wr(uint32_t off, uint32_t v) { mmio_wr32(EITS_ENGINE_BASE + off, v); }

/* ST_CFG word of a job: (n_pix-1) | (k-1)<<4 | relu<<8 | skip<<9 */
uint32_t eits_st_cfg_word(const eits_job_t *j);

/* Poll STATUS until (STATUS & mask) == value. */
int eits_wait_status(uint32_t mask, uint32_t value, uint32_t timeout_cycles);

/* CTRL = ENABLE, wait STATUS.ENABLED. IRQ_EN stays 0 (polling). */
int eits_enable(void);

/*
 * CTRL = ENABLE | SOFT_RESET, wait for the self-clearing bit, re-assert ENABLE
 * (the doc does not say whether the reset keeps it), wait for the idle state:
 * BUSY = 0, safe boundary set, GUARD_FAILED = 0. *ctrl_after (optional) receives
 * the CTRL value read right after the reset bit cleared.
 */
int eits_soft_reset(uint32_t *ctrl_after);

/* Write the job into the CSR windows and ST_CFG. */
int eits_load_job(const eits_job_t *j);

/* JOB_SUBMIT = id (id must be non-zero). */
void eits_submit(uint32_t id);

/*
 * Wait for a normal completion: the IRQ_STATUS.JOB_DONE latch (cleared by the caller
 * before the submit, so it cannot be stale) or a STATUS.DONE that is fresh. If
 * STATUS.DONE was already 1 right before the submit (a sticky bit that clears late)
 * pass ignore_done = 1 and only the latch counts. Returns EITS_E_FAULT as soon as
 * STATUS.GUARD_FAILED / IRQ_STATUS.FAULT shows up, EITS_E_TIMEOUT otherwise.
 */
int eits_wait_done(eits_wait_t *w, uint32_t timeout_cycles, int ignore_done);

/* Wait for a fault: STATUS.GUARD_FAILED or IRQ_STATUS.FAULT. Returns EITS_OK when seen,
 * EITS_E_UNEXPECTED when the JOB_DONE latch rises instead. */
int eits_wait_fault(eits_wait_t *w, uint32_t timeout_cycles);

/* Read RESULT for pixels < n_pix. */
void eits_read_results(unsigned n_pix, eits_result_t *r);

/* IRQ_STATUS is write-1-to-clear. */
void eits_clear_irq(uint32_t bits);

/* W1C, then poll until the bits really read 0 (the write may take a few bus cycles to land). */
int eits_clear_irq_wait(uint32_t bits, uint32_t timeout_cycles);

#endif /* EITS_ENGINE_H */
