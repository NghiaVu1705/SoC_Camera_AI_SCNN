/*
 * eits_engine.c - polling driver of the EITS engine slice, see eits_engine.h.
 * Only 32-bit aligned word accesses reach the bus (mmio_rd32/mmio_wr32).
 */
#include "eits_engine.h"

/* S8 bytes -> one little-endian word: byte b of the word = p[b] */
static uint32_t pack4(const int8_t *p)
{
    return (uint32_t)(uint8_t)p[0]
         | ((uint32_t)(uint8_t)p[1] << 8)
         | ((uint32_t)(uint8_t)p[2] << 16)
         | ((uint32_t)(uint8_t)p[3] << 24);
}

uint32_t eits_st_cfg_word(const eits_job_t *j)
{
    return (((uint32_t)j->n_pix - 1u) << EITS_ENG_ST_CFG_NPIX_M1_SHIFT)
         | (((uint32_t)j->k_blocks - 1u) << EITS_ENG_ST_CFG_KBLK_M1_SHIFT)
         | (j->relu_all ? EITS_ENG_ST_CFG_RELU_ALL : 0u)
         | (j->skip_rq  ? EITS_ENG_ST_CFG_SKIP_RQ  : 0u);
}

int eits_wait_status(uint32_t mask, uint32_t value, uint32_t timeout_cycles)
{
    uint32_t t0 = cpu_cycles();

    for (uint32_t n = 0; n < EITS_POLL_MAX_ITERS; n++) {
        if ((eits_rd(EITS_ENG_STATUS) & mask) == value)
            return EITS_OK;
        if ((uint32_t)(cpu_cycles() - t0) > timeout_cycles)
            break;
    }
    return EITS_E_TIMEOUT;
}

int eits_enable(void)
{
    eits_wr(EITS_ENG_CTRL, EITS_ENG_CTRL_ENABLE);
    return eits_wait_status(EITS_ENG_STATUS_ENABLED, EITS_ENG_STATUS_ENABLED, EITS_TIMEOUT_SHORT_CYCLES);
}

int eits_soft_reset(uint32_t *ctrl_after)
{
    uint32_t t0 = cpu_cycles();
    uint32_t c = EITS_ENG_CTRL_SOFT_RESET;

    eits_wr(EITS_ENG_CTRL, EITS_ENG_CTRL_ENABLE | EITS_ENG_CTRL_SOFT_RESET);
    for (uint32_t n = 0; n < EITS_POLL_MAX_ITERS; n++) {
        c = eits_rd(EITS_ENG_CTRL);
        if (!(c & EITS_ENG_CTRL_SOFT_RESET))
            break;
        if ((uint32_t)(cpu_cycles() - t0) > EITS_TIMEOUT_SHORT_CYCLES)
            break;
    }
    if (c & EITS_ENG_CTRL_SOFT_RESET)
        return EITS_E_TIMEOUT;                          /* the bit never self-cleared */
    if (ctrl_after != 0)
        *ctrl_after = c;

    eits_wr(EITS_ENG_CTRL, EITS_ENG_CTRL_ENABLE);       /* IRQ_EN = 0: polling */
    int rc = eits_wait_status(EITS_ENG_STATUS_ENABLED, EITS_ENG_STATUS_ENABLED, EITS_TIMEOUT_SHORT_CYCLES);
    if (rc != EITS_OK)
        return rc;
    return eits_wait_status(EITS_ENG_STATUS_BUSY | EITS_ENG_STATUS_SAFE_MASK | EITS_ENG_STATUS_GUARD_FAILED,
                            EITS_ENG_STATUS_SAFE_MASK, EITS_TIMEOUT_SHORT_CYCLES);
}

int eits_load_job(const eits_job_t *j)
{
    if (j->n_pix < 1u || j->n_pix > EITS_PIX_MAX || j->k_blocks < 1u || j->k_blocks > EITS_K_MAX)
        return EITS_E_ARG;

    for (unsigned i = 0; i < EITS_N_PE; i++) {
        eits_wr(EITS_ENG_BIAS(i),  (uint32_t)j->bias[i]);
        eits_wr(EITS_ENG_RQ_M(i),  j->rq_m[i] & EITS_M_MASK);
        eits_wr(EITS_ENG_RQ_SH(i), (uint32_t)j->rq_sh[i] & EITS_SH_MASK);
    }

    /* SRC: vector v = pix*4 + blk; word w holds channels 4w..4w+3 of the block */
    for (unsigned p = 0; p < j->n_pix; p++)
        for (unsigned b = 0; b < j->k_blocks; b++)
            for (unsigned w = 0; w < 4u; w++)
                eits_wr(EITS_ENG_SRC(EITS_ENG_SRC_VEC(p, b), w), pack4(&j->src[p][b][4u * w]));

    /* WEIGHT: [blk][lane][word] */
    for (unsigned b = 0; b < j->k_blocks; b++)
        for (unsigned e = 0; e < EITS_N_PE; e++)
            for (unsigned w = 0; w < 4u; w++)
                eits_wr(EITS_ENG_WEIGHT(b, e, w), pack4(&j->wgt[b][e][4u * w]));

    eits_wr(EITS_ENG_ST_CFG, eits_st_cfg_word(j));
    return EITS_OK;
}

void eits_submit(uint32_t id)
{
    eits_wr(EITS_ENG_JOB_SUBMIT, id);
}

int eits_wait_done(eits_wait_t *w, uint32_t timeout_cycles, int ignore_done)
{
    uint32_t t0 = cpu_cycles();
    uint32_t st = 0u, irq = 0u, n = 0u;
    int rc = EITS_E_TIMEOUT;

    for (; n < EITS_POLL_MAX_ITERS; n++) {
        st = eits_rd(EITS_ENG_STATUS);
        irq = eits_rd(EITS_ENG_IRQ_STATUS);
        if ((st & EITS_ENG_STATUS_GUARD_FAILED) || (irq & EITS_ENG_IRQ_STATUS_FAULT)) {
            rc = EITS_E_FAULT;
            break;
        }
        if ((irq & EITS_ENG_IRQ_STATUS_JOB_DONE) || (!ignore_done && (st & EITS_ENG_STATUS_DONE))) {
            rc = EITS_OK;
            break;
        }
        if ((uint32_t)(cpu_cycles() - t0) > timeout_cycles)
            break;
    }
    if (rc == EITS_OK) {
        /* STATUS and IRQ_STATUS were read one after the other: settle both for the record */
        st = eits_rd(EITS_ENG_STATUS);
        irq = eits_rd(EITS_ENG_IRQ_STATUS);
    }
    if (w != 0) {
        w->status = st;
        w->irq = irq;
        w->polls = n + 1u;
        w->waited = cpu_cycles() - t0;
        w->latch = (uint8_t)((irq & EITS_ENG_IRQ_STATUS_JOB_DONE) != 0u);
        w->done_bit = (uint8_t)((st & EITS_ENG_STATUS_DONE) != 0u);
    }
    return rc;
}

int eits_wait_fault(eits_wait_t *w, uint32_t timeout_cycles)
{
    uint32_t t0 = cpu_cycles();
    uint32_t st = 0u, irq = 0u, n = 0u;
    int rc = EITS_E_TIMEOUT;

    for (; n < EITS_POLL_MAX_ITERS; n++) {
        st = eits_rd(EITS_ENG_STATUS);
        irq = eits_rd(EITS_ENG_IRQ_STATUS);
        if ((st & EITS_ENG_STATUS_GUARD_FAILED) || (irq & EITS_ENG_IRQ_STATUS_FAULT)) {
            rc = EITS_OK;
            break;
        }
        if (irq & EITS_ENG_IRQ_STATUS_JOB_DONE) {       /* STATUS.DONE may be a leftover, the latch was cleared */
            rc = EITS_E_UNEXPECTED;
            break;
        }
        if ((uint32_t)(cpu_cycles() - t0) > timeout_cycles)
            break;
    }
    if (w != 0) {
        w->status = st;
        w->irq = irq;
        w->polls = n + 1u;
        w->waited = cpu_cycles() - t0;
        w->latch = (uint8_t)((irq & EITS_ENG_IRQ_STATUS_JOB_DONE) != 0u);
        w->done_bit = (uint8_t)((st & EITS_ENG_STATUS_DONE) != 0u);
    }
    return rc;
}

void eits_read_results(unsigned n_pix, eits_result_t *r)
{
    for (unsigned p = 0; p < n_pix; p++) {
        const uint32_t base = EITS_ENGINE_BASE + EITS_ENG_RESULT_PIX(p);
        eits_pixel_t *q = &r->pix[p];

        for (unsigned i = 0; i < EITS_N_PE; i++)
            q->acc[i] = (int32_t)mmio_rd32(base + EITS_RES_ACC(i));

        for (unsigned j = 0; j < EITS_N_PE / 4u; j++) {
            uint32_t w = mmio_rd32(base + EITS_RES_RQ8(j));
            for (unsigned b = 0; b < 4u; b++)
                q->rq8[4u * j + b] = (int8_t)(uint8_t)(w >> (8u * b));
        }

        for (unsigned i = 0; i < EITS_N_PE; i++)
            q->scaled32[i] = (int32_t)mmio_rd32(base + EITS_RES_SCALED32(i));

        q->flags_a = mmio_rd32(base + EITS_RES_FLAGS_A);
        q->flags_b = mmio_rd32(base + EITS_RES_FLAGS_B);
        q->rsvd[0] = mmio_rd32(base + EITS_RES_RSVD_3C);
        q->rsvd[1] = mmio_rd32(base + EITS_RES_RSVD_78);
        q->rsvd[2] = mmio_rd32(base + EITS_RES_RSVD_7C);
    }
}

void eits_clear_irq(uint32_t bits)
{
    eits_wr(EITS_ENG_IRQ_STATUS, bits);
}

int eits_clear_irq_wait(uint32_t bits, uint32_t timeout_cycles)
{
    uint32_t t0 = cpu_cycles();

    eits_wr(EITS_ENG_IRQ_STATUS, bits);
    for (uint32_t n = 0; n < EITS_POLL_MAX_ITERS; n++) {
        if ((eits_rd(EITS_ENG_IRQ_STATUS) & bits) == 0u)
            return EITS_OK;
        if ((uint32_t)(cpu_cycles() - t0) > timeout_cycles)
            break;
    }
    return EITS_E_TIMEOUT;
}
