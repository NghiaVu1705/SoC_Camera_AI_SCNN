#include "platform_mock.h"

static void record(EitsP1Mock *m, char c) {
    if (m->order_size < sizeof m->order - 1) {
        m->order[m->order_size++] = c;
        m->order[m->order_size] = '\0';
    }
}
static EitsP1Error clock_us(void *context, uint64_t *now) {
    EitsP1Mock *m = context;
    if (m->failure == EITS_P1_MOCK_FAIL_CLOCK) return EITS_P1_IO;
    *now = m->now_us;
    return EITS_P1_OK;
}
static EitsP1Error read_register(void *context, uint32_t token, uint32_t *value) {
    EitsP1Mock *m = context;
    if (token >= 4 || !value) return EITS_P1_RANGE;
    *value = m->registers[token];
    return EITS_P1_OK;
}
static EitsP1Error write_register(void *context, uint32_t token, uint32_t value) {
    EitsP1Mock *m = context;
    if (token >= 4) return EITS_P1_RANGE;
    m->registers[token] = value;
    return EITS_P1_OK;
}
static EitsP1Error irq_enable(void *context, bool enable) {
    EitsP1Mock *m = context;
    record(m, enable ? 'E' : 'M');
    if (m->failure == (enable ? EITS_P1_MOCK_FAIL_IRQ_ENABLE : EITS_P1_MOCK_FAIL_IRQ_MASK))
        return EITS_P1_IO;
    m->irq_enabled = enable;
    return EITS_P1_OK;
}
static EitsP1Error ack(void *context) {
    EitsP1Mock *m = context;
    record(m, 'A');
    if (m->failure == EITS_P1_MOCK_FAIL_ACK) return EITS_P1_IO;
    ++m->acks;
    return EITS_P1_OK;
}
static EitsP1Error cache(void *context, EitsP1CacheOp op, uint8_t *data, size_t bytes) {
    EitsP1Mock *m = context;
    if (!data || !bytes) return EITS_P1_RANGE;
    if (m->cache_cost_us > UINT64_MAX - m->now_us) return EITS_P1_RANGE;
    m->now_us += m->cache_cost_us;
    if (op == EITS_P1_CACHE_CLEAN) {
        record(m, 'C');
        if (m->failure == EITS_P1_MOCK_FAIL_CLEAN) return EITS_P1_IO;
        ++m->cleans;
    } else if (op == EITS_P1_CACHE_INVALIDATE) {
        record(m, 'I');
        if (m->failure == EITS_P1_MOCK_FAIL_INVALIDATE) return EITS_P1_IO;
        ++m->invalidates;
    } else return EITS_P1_INPUT;
    return EITS_P1_OK;
}
static EitsP1Error fence(void *context) {
    EitsP1Mock *m = context;
    record(m, 'F');
    if (m->failure == EITS_P1_MOCK_FAIL_FENCE) return EITS_P1_IO;
    ++m->fences;
    return EITS_P1_OK;
}
static EitsP1Error start(void *context, const EitsP1Dma *d) {
    EitsP1Mock *m = context;
    uint32_t i;
    record(m, 'D');
    ++m->starts;
    if (m->failure == EITS_P1_MOCK_FAIL_START) return EITS_P1_IO;
    for (i = 0; i < d->bytes; ++i)
        d->destination.data[d->destination_offset + i] = d->source.data[d->source_offset + i];
    return EITS_P1_OK;
}
static EitsP1Error quiesce(void *context) {
    EitsP1Mock *m = context;
    record(m, 'Q');
    ++m->quiesces;
    return m->failure == EITS_P1_MOCK_FAIL_QUIESCE ? EITS_P1_IO : EITS_P1_OK;
}
EitsP1Hal eits_p1_mock_hal(EitsP1Mock *m) {
    EitsP1Hal h = {0};
    h.context = m;
    h.host_adapter = true;
    h.clock_us = clock_us;
    h.mmio_read = read_register;
    h.mmio_write = write_register;
    h.irq_enable = irq_enable;
    h.irq_ack = ack;
    h.cache = cache;
    h.fence = fence;
    h.dma_start = start;
    h.dma_quiesce = quiesce;
    return h;
}
