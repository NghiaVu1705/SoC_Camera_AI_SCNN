#include "platform_hal.h"

static bool id_equal(const uint8_t *a, const uint8_t *b) {
    size_t i;
    for (i = 0; i < 32; ++i) if (a[i] != b[i]) return false;
    return true;
}
static bool id_nonzero(const uint8_t *a) {
    size_t i;
    for (i = 0; i < 32; ++i) if (a[i] != 0) return true;
    return false;
}
static void id_copy(uint8_t *a, const uint8_t *b) {
    size_t i;
    for (i = 0; i < 32; ++i) a[i] = b[i];
}
static bool buffer_valid(const EitsP1Buffer *b, size_t offset, uint32_t bytes) {
    uintptr_t address;
    if (!b->data || !b->lease_id || !bytes || offset > b->capacity ||
        (size_t)bytes > b->capacity - offset) return false;
    address = (uintptr_t)b->data;
    if (b->capacity > UINTPTR_MAX - address) return false;
    return true;
}
static bool transfer_disjoint(const EitsP1Dma *d) {
    uintptr_t src = (uintptr_t)d->source.data + d->source_offset;
    uintptr_t dst = (uintptr_t)d->destination.data + d->destination_offset;
    if (d->source.lease_id == d->destination.lease_id) return false;
    return src + d->bytes <= dst || dst + d->bytes <= src;
}
static EitsP1Error fault(EitsP1Platform *p, EitsP1Error error) {
    p->state = EITS_P1_FAULT;
    p->fault = error;
    p->published = false;
    /* Best effort mask only; failed masking never authorizes buffer reuse. */
    (void)p->hal.irq_enable(p->hal.context, false);
    return error;
}
static EitsP1Error clock_now(EitsP1Platform *p, uint64_t *now) {
    if (p->hal.clock_us(p->hal.context, now) != EITS_P1_OK) return EITS_P1_IO;
    if (*now < p->last_clock_us) return EITS_P1_RANGE;
    p->last_clock_us = *now;
    return EITS_P1_OK;
}

EitsP1Error eits_p1_init(EitsP1Platform *p, const EitsP1Hal *h,
                        const uint8_t candidate[32], uint32_t epoch) {
    uint64_t now;
    if (!p || !h || !candidate || !epoch || !id_nonzero(candidate)) return EITS_P1_INPUT;
    if (p->state != EITS_P1_COLD) return EITS_P1_STATE;
    if (!h->host_adapter) return EITS_P1_HOLD;
    if (!h->clock_us || !h->mmio_read || !h->mmio_write || !h->irq_enable ||
        !h->irq_ack || !h->cache || !h->fence || !h->dma_start || !h->dma_quiesce)
        return EITS_P1_HOLD;
    if (h->clock_us(h->context, &now) != EITS_P1_OK) return EITS_P1_IO;
    if (h->irq_enable(h->context, false) != EITS_P1_OK) return EITS_P1_IO;
    p->hal = *h;
    id_copy(p->candidate_id, candidate);
    p->epoch = epoch;
    p->last_clock_us = now;
    p->last_sequence = 0;
    p->published = false;
    p->fault = EITS_P1_OK;
    p->state = EITS_P1_READY;
    return EITS_P1_OK;
}

EitsP1Error eits_p1_read_mock_register(EitsP1Platform *p, uint32_t token, uint32_t *value) {
    if (!p || !value) return EITS_P1_INPUT;
    if (p->state != EITS_P1_READY || !p->hal.host_adapter) return EITS_P1_STATE;
    return p->hal.mmio_read(p->hal.context, token, value);
}
EitsP1Error eits_p1_write_mock_register(EitsP1Platform *p, uint32_t token, uint32_t value) {
    if (!p) return EITS_P1_INPUT;
    if (p->state != EITS_P1_READY || !p->hal.host_adapter) return EITS_P1_STATE;
    return p->hal.mmio_write(p->hal.context, token, value);
}
EitsP1Error eits_p1_submit(EitsP1Platform *p, const EitsP1Dma *d) {
    uint64_t now;
    EitsP1Error error;
    if (!p || !d) return EITS_P1_INPUT;
    if (p->state != EITS_P1_READY) return EITS_P1_STATE;
    if (d->abi_version != EITS_PHASE1_ABI_VERSION || d->epoch != p->epoch ||
        !id_equal(d->candidate_id, p->candidate_id) || !d->frame_id ||
        !d->sequence || d->sequence <= p->last_sequence) return EITS_P1_STALE;
    if (!buffer_valid(&d->source, d->source_offset, d->bytes) ||
        !buffer_valid(&d->destination, d->destination_offset, d->bytes) ||
        !transfer_disjoint(d) || !d->timeout_us) return EITS_P1_RANGE;
    error = clock_now(p, &now);
    if (error != EITS_P1_OK) return fault(p, error);
    if (d->timeout_us > UINT64_MAX - now) return EITS_P1_RANGE;
    p->active = *d;
    p->deadline_us = now + d->timeout_us;
    p->published = false;
    p->last_sequence = d->sequence;
    if (p->hal.irq_enable(p->hal.context, false) != EITS_P1_OK) return fault(p, EITS_P1_IO);
    if (p->hal.cache(p->hal.context, EITS_P1_CACHE_CLEAN,
                     d->source.data + d->source_offset, d->bytes) != EITS_P1_OK)
        return fault(p, EITS_P1_IO);
    /* Dirty destination cache lines must not later overwrite DMA results. */
    if (p->hal.cache(p->hal.context, EITS_P1_CACHE_CLEAN,
                     d->destination.data + d->destination_offset, d->bytes) != EITS_P1_OK ||
        p->hal.fence(p->hal.context) != EITS_P1_OK) return fault(p, EITS_P1_IO);
    error = clock_now(p, &now);
    if (error != EITS_P1_OK) return fault(p, error);
    if (now >= p->deadline_us) return fault(p, EITS_P1_TIMEOUT);
    p->state = EITS_P1_RUNNING;
    if (p->hal.dma_start(p->hal.context, &p->active) != EITS_P1_OK)
        return fault(p, EITS_P1_IO);
    if (p->hal.irq_enable(p->hal.context, true) != EITS_P1_OK)
        return fault(p, EITS_P1_IO);
    return EITS_P1_OK;
}
EitsP1Error eits_p1_complete(EitsP1Platform *p, const EitsP1Completion *c) {
    uint64_t now;
    EitsP1Error error;
    if (!p || !c) return EITS_P1_INPUT;
    if (p->state != EITS_P1_RUNNING) return EITS_P1_STATE;
    if (c->abi_version != EITS_PHASE1_ABI_VERSION || c->epoch != p->epoch ||
        c->sequence != p->active.sequence || c->frame_id != p->active.frame_id ||
        !id_equal(c->candidate_id, p->candidate_id)) return EITS_P1_STALE;
    error = clock_now(p, &now);
    if (error != EITS_P1_OK) return fault(p, error);
    if (now >= p->deadline_us) return fault(p, EITS_P1_TIMEOUT);
    if (c->result != EITS_P1_OK) return fault(p, EITS_P1_IO);
    if (c->transferred_bytes != p->active.bytes) return fault(p, EITS_P1_PARTIAL);
    if (p->hal.irq_enable(p->hal.context, false) != EITS_P1_OK ||
        p->hal.irq_ack(p->hal.context) != EITS_P1_OK ||
        p->hal.cache(p->hal.context, EITS_P1_CACHE_INVALIDATE,
                    p->active.destination.data + p->active.destination_offset,
                    p->active.bytes) != EITS_P1_OK ||
        p->hal.fence(p->hal.context) != EITS_P1_OK) return fault(p, EITS_P1_IO);
    error = clock_now(p, &now);
    if (error != EITS_P1_OK) return fault(p, error);
    if (now >= p->deadline_us) return fault(p, EITS_P1_TIMEOUT);
    p->published = true;
    p->state = EITS_P1_DONE;
    return EITS_P1_OK;
}
EitsP1Error eits_p1_poll_timeout(EitsP1Platform *p) {
    uint64_t now;
    EitsP1Error error;
    if (!p) return EITS_P1_INPUT;
    if (p->state != EITS_P1_RUNNING) return EITS_P1_STATE;
    error = clock_now(p, &now);
    if (error != EITS_P1_OK) return fault(p, error);
    if (now >= p->deadline_us) return fault(p, EITS_P1_TIMEOUT);
    return EITS_P1_OK;
}
EitsP1Error eits_p1_release_result(EitsP1Platform *p, uint32_t epoch, uint64_t seq, uint64_t lease) {
    EitsP1Dma empty = {0};
    if (!p) return EITS_P1_INPUT;
    if (p->state != EITS_P1_DONE || !p->published) return EITS_P1_STATE;
    if (epoch != p->epoch || seq != p->active.sequence || lease != p->active.destination.lease_id)
        return EITS_P1_STALE;
    /* Completion contract includes quiescence for this accepted transfer. */
    p->active = empty;
    p->published = false;
    p->state = EITS_P1_READY;
    return EITS_P1_OK;
}
EitsP1Error eits_p1_recover(EitsP1Platform *p) {
    EitsP1Dma empty = {0};
    if (!p) return EITS_P1_INPUT;
    if (p->state != EITS_P1_FAULT) return EITS_P1_STATE;
    if (p->epoch == UINT32_MAX) return EITS_P1_RANGE;
    if (p->hal.irq_enable(p->hal.context, false) != EITS_P1_OK ||
        p->hal.dma_quiesce(p->hal.context) != EITS_P1_OK ||
        p->hal.irq_ack(p->hal.context) != EITS_P1_OK ||
        p->hal.fence(p->hal.context) != EITS_P1_OK) return EITS_P1_IO;
    ++p->epoch;
    p->active = empty;
    p->published = false;
    p->fault = EITS_P1_OK;
    p->state = EITS_P1_READY;
    return EITS_P1_OK;
}
