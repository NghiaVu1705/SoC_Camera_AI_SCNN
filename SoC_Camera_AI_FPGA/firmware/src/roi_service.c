#include "eits/roi_service.h"

typedef struct { uintptr_t begin, end; } ServiceSpan;
enum {
    HAVE_CURRENT = 0x01, HAVE_COMPLETED = 0x02, DECODER_STARTED = 0x04,
    DECISION_VALID = 0x08, RETIRED = 0x10, BORROW_EXPIRED = 0x20,
    DECODER_ACK_DONE = 0x40, SCHEDULER_ACK_DONE = 0x80
};

static void clear_bytes(void *object, size_t bytes) {
    uint8_t *p = (uint8_t *)object;
    size_t i;
    for (i = 0u; i < bytes; ++i) p[i] = 0u;
}
static bool address_span(uintptr_t address, size_t bytes, ServiceSpan *s) {
    if (!address || !bytes ||
#if SIZE_MAX > UINTPTR_MAX
        bytes > UINTPTR_MAX ||
#endif
        address > UINTPTR_MAX - (uintptr_t)bytes) return false;
    s->begin = address; s->end = address + (uintptr_t)bytes;
    return true;
}
static bool object_span(const void *p, size_t bytes, size_t alignment, ServiceSpan *s) {
    return alignment != 0u && (uintptr_t)p % alignment == 0u &&
        address_span((uintptr_t)p, bytes, s);
}
static bool overlap(ServiceSpan a, ServiceSpan b) {
    return a.begin < b.end && b.begin < a.end;
}
static bool contains(ServiceSpan a, ServiceSpan b) {
    return a.begin <= b.begin && b.end <= a.end;
}
/* A prospective invalid argument cannot hide an output alias. Even a
 * nonnull zero-byte backend protects its address before semantic rejection. */
static bool apart(ServiceSpan s, const void *p, size_t bytes) {
    uintptr_t address = (uintptr_t)p;
    if (p == NULL) return true;
    if (!bytes) return (uintptr_t)(address - s.begin) >=
        (uintptr_t)(s.end - s.begin);
    if (!address ||
#if SIZE_MAX > UINTPTR_MAX
        bytes > UINTPTR_MAX ||
#endif
        address > UINTPTR_MAX - (uintptr_t)bytes) return false;
    return address >= s.end || address + (uintptr_t)bytes <= s.begin;
}
static bool workspace_layout(const EitsWorkspaceHandle *h) {
    ServiceSpan handle, reserved, region;
    return object_span(h, sizeof(*h), _Alignof(EitsWorkspaceHandle), &handle) &&
        h->available_bytes >= sizeof(EitsRuntimeWorkspace) &&
        object_span(h->workspace, h->available_bytes, _Alignof(EitsRuntimeWorkspace), &reserved) &&
        !overlap(handle, reserved) &&
        address_span(h->storage.region_address, h->storage.region_bytes, &region) &&
        contains(region, reserved);
}
static bool roi_layout(const EitsRoiHandle *h) {
    ServiceSpan handle, reserved, region;
    /* Public reservation metadata only: never dereference h->context. */
    return object_span(h, sizeof(*h), _Alignof(EitsRoiHandle), &handle) &&
        h->available_bytes >= sizeof(EitsRoiContext) &&
        h->available_bytes <= EITS_ROI_CONTEXT_CAP &&
        object_span(h->context, h->available_bytes, _Alignof(EitsRoiContext), &reserved) &&
        !overlap(handle, reserved) &&
        address_span(h->storage.region_address, h->storage.region_bytes, &region) &&
        contains(region, reserved);
}
static bool away_from_links(ServiceSpan s, const EitsWorkspaceHandle *w,
                            const EitsRoiHandle *r) {
    return workspace_layout(w) && roi_layout(r) &&
        apart(s, w, sizeof(*w)) && apart(s, w->workspace, w->available_bytes) &&
        apart(s, w->storage.context, w->storage.context_bytes) &&
        apart(s, r, sizeof(*r)) && apart(s, r->context, r->available_bytes) &&
        apart(s, r->storage.context, r->storage.context_bytes);
}
static bool fresh_handle(const EitsRoiServiceHandle *h) {
    return h->binding_state == EITS_ROI_SERVICE_FRESH && h->context == NULL &&
        h->available_bytes == 0u && h->workspace_handle == NULL && h->roi_handle == NULL &&
        h->storage.kind == EITS_WORKSPACE_STORAGE_NONE && h->storage.region_address == 0u &&
        h->storage.region_bytes == 0u && h->storage.reservation_id == 0u &&
        h->storage.properties == 0u && h->storage.authorize == NULL &&
        h->storage.context == NULL && h->storage.context_bytes == 0u;
}
static bool service_layout(const EitsRoiServiceHandle *h) {
    ServiceSpan handle, reserved, region;
    if (!object_span(h, sizeof(*h), _Alignof(EitsRoiServiceHandle), &handle)) return false;
    if (h->binding_state == EITS_ROI_SERVICE_FRESH) return fresh_handle(h);
    return (h->binding_state == EITS_ROI_SERVICE_BOUND ||
            h->binding_state == EITS_ROI_SERVICE_IDLE) &&
        h->available_bytes >= sizeof(*h->context) &&
        h->available_bytes <= EITS_ROI_SERVICE_CONTEXT_CAP &&
        object_span(h->context, h->available_bytes, _Alignof(EitsRoiServiceContext), &reserved) &&
        !overlap(handle, reserved) &&
        address_span(h->storage.region_address, h->storage.region_bytes, &region) &&
        contains(region, handle) && contains(region, reserved);
}
static bool outside_protected(EitsRoiServiceHandle *h, ServiceSpan s) {
    ServiceSpan grant;
    if (!service_layout(h) || !apart(s, h, sizeof(*h))) return false;
    if (h->binding_state == EITS_ROI_SERVICE_FRESH) return true;
    if (!address_span(h->storage.region_address, h->storage.region_bytes, &grant) ||
        overlap(s, grant) || !apart(s, h->storage.context, h->storage.context_bytes) ||
        !away_from_links(s, h->workspace_handle, h->roi_handle)) return false;
    /* Only successful service cold initialization makes reader metadata live.
     * This backend protection persists through IDLE, ACK and epoch reset. */
    return h->binding_state != EITS_ROI_SERVICE_IDLE ||
        apart(s, h->context->reader.context, h->context->reader.context_bytes);
}
static bool external_object(EitsRoiServiceHandle *h, const void *p,
                            size_t bytes, size_t alignment) {
    ServiceSpan s;
    return object_span(p, bytes, alignment, &s) && outside_protected(h, s);
}
static bool output_arguments(EitsRoiServiceHandle *h, EitsRoiServiceDisposition *out,
    const void *p, size_t pbytes, const void *q, size_t qbytes) {
    ServiceSpan s;
    return object_span(out, sizeof(*out), _Alignof(EitsRoiServiceDisposition), &s) &&
        outside_protected(h, s) && apart(s, p, pbytes) && apart(s, q, qbytes);
}
static bool cold_output(EitsRoiServiceHandle *h, const EitsRoiProfile *p,
                         const EitsRoiReader *r, EitsRoiServiceDisposition *out) {
    ServiceSpan output, reader;
    if (!output_arguments(h, out, p, sizeof(*p), r, sizeof(*r))) return false;
    /* Readable descriptor inside ANY reservation is still rejected later.
     * Its backend must be protected before that rejection, even while BOUND. */
    if (object_span(r, sizeof(*r), _Alignof(EitsRoiReader), &reader)) {
        if (!object_span(out, sizeof(*out), _Alignof(EitsRoiServiceDisposition), &output) ||
            !apart(output, r->context, r->context_bytes)) return false;
    }
    return true;
}
static EitsRoiServiceState phase(const EitsRoiServiceHandle *h) {
    return h->binding_state == EITS_ROI_SERVICE_IDLE ? h->context->state : h->binding_state;
}
static uint32_t lifetime_flags(const EitsRoiServiceHandle *h) {
    const EitsRoiServiceContext *c;
    uint32_t flags = 0u;
    if (h->binding_state != EITS_ROI_SERVICE_IDLE) return flags;
    c = h->context;
    if (!(c->flags & HAVE_CURRENT)) return flags;
    flags = (uint32_t)((c->flags & HAVE_CURRENT) | ((c->flags >> 1u) & 0x7eu));
    if ((c->flags & (RETIRED | DECODER_STARTED | BORROW_EXPIRED)) ==
        (RETIRED | DECODER_STARTED) && c->borrow != NULL)
        flags |= EITS_ROI_SERVICE_CANDIDATE_AVAILABLE;
    return flags;
}
static EitsError publish(EitsRoiServiceHandle *h, EitsRoiServiceDisposition *out,
    EitsError error, EitsRoiServiceDetail detail, uint32_t calls,
    EitsError roi_error, EitsError scheduler_error) {
    out->state = phase(h); out->detail = detail;
    out->roi_error = EITS_OK; out->roi_detail = EITS_ROI_DETAIL_NONE;
    out->roi_state = EITS_ROI_STATE_FRESH; out->scheduler_error = EITS_OK;
    if (calls & EITS_ROI_SERVICE_ROI_CALLED_THIS_CALL) {
        out->roi_error = roi_error; out->roi_detail = h->context->inner.detail;
        out->roi_state = h->context->inner.state;
        if (h->context->inner.waiting) calls |= EITS_ROI_SERVICE_WAITING;
    }
    if (calls & EITS_ROI_SERVICE_SCHED_CALLED_THIS_CALL)
        out->scheduler_error = scheduler_error;
    out->flags = lifetime_flags(h) | calls;
    return error;
}
static EitsError reject(EitsRoiServiceHandle *h, EitsRoiServiceDisposition *out,
                        EitsError error, EitsRoiServiceDetail detail) {
    return publish(h, out, error, detail, 0u, EITS_OK, EITS_OK);
}
static void prepare_roi(EitsRoiServiceContext *c) {
    c->inner.detail = EITS_ROI_DETAIL_NONE;
    c->inner.state = EITS_ROI_STATE_FRESH; c->inner.waiting = false;
}
static EitsError expected_arguments(EitsRoiServiceHandle *h,
    const EitsIdentity *expected, EitsRoiServiceDisposition *out) {
    if (!output_arguments(h, out, expected, sizeof(*expected), NULL, 0u)) return EITS_ERR_RANGE;
    if (h->binding_state != EITS_ROI_SERVICE_IDLE)
        return reject(h, out, EITS_ERR_STATE, EITS_ROI_SERVICE_DETAIL_STATE);
    if (!external_object(h, expected, sizeof(*expected), _Alignof(EitsIdentity)))
        return reject(h, out, EITS_ERR_RANGE, EITS_ROI_SERVICE_DETAIL_ALIAS);
    return EITS_OK;
}
static EitsError current_expected(EitsRoiServiceHandle *h,
    const EitsIdentity *expected, EitsRoiServiceDisposition *out, bool ack) {
    if (!(h->context->flags & HAVE_CURRENT))
        return reject(h, out, EITS_ERR_STALE, EITS_ROI_SERVICE_DETAIL_CALLER_ID);
    if (!eits_identity_equal(expected, &h->context->record.identity))
        return reject(h, out, ack ? EITS_ERR_STALE : EITS_ERR_IDENTITY,
                      EITS_ROI_SERVICE_DETAIL_CALLER_ID);
    return EITS_OK;
}
static EitsError storage_preflight(const EitsWorkspaceStorage *s,
    ServiceSpan context, ServiceSpan handle, uint32_t *required) {
    ServiceSpan grant, callback;
    const uint32_t common = EITS_WORKSPACE_CPU_READ_WRITE | EITS_WORKSPACE_INITIALIZED |
        EITS_WORKSPACE_RESERVED | EITS_WORKSPACE_EXCLUSIVE;
    const uint32_t all = common | EITS_WORKSPACE_LINKER_APPROVED | EITS_WORKSPACE_BOOT_APPROVED;
    if (s->kind == EITS_WORKSPACE_HOST_OWNED) {
#if defined(__riscv)
        return EITS_ERR_STATE;
#else
        *required = common;
#endif
    } else if (s->kind == EITS_WORKSPACE_TARGET_DDR) {
#if EITS_ENABLE_TARGET_DDR_WORKSPACE
        *required = all;
#else
        return EITS_ERR_STATE;
#endif
    } else return EITS_ERR_CONFIG;
    if ((s->properties & ~all) != 0u || (s->properties & *required) != *required ||
        !s->reservation_id || !s->authorize) return EITS_ERR_STATE;
    if (!address_span(s->region_address, s->region_bytes, &grant) ||
        !contains(grant, context) || !contains(grant, handle)) return EITS_ERR_RANGE;
    if (s->context == NULL) return s->context_bytes == 0u ? EITS_OK : EITS_ERR_RANGE;
    if (!object_span(s->context, s->context_bytes, 1u, &callback) || overlap(grant, callback))
        return EITS_ERR_RANGE;
    return EITS_OK;
}
static EitsError authorize_pair(const EitsWorkspaceStorage *s,
                                ServiceSpan context, ServiceSpan handle, uint32_t required) {
    if (s->authorize(s->context, s->kind, context.begin,
        (size_t)(context.end - context.begin), s->reservation_id, required) != EITS_OK)
        return EITS_ERR_STATE;
    return s->authorize(s->context, s->kind, handle.begin,
        (size_t)(handle.end - handle.begin), s->reservation_id, required) == EITS_OK ?
        EITS_OK : EITS_ERR_STATE;
}
static EitsError reauthorize(EitsRoiServiceHandle *h) {
    ServiceSpan context, handle;
    uint32_t required = 0u;
    EitsError error;
    if (!object_span(h->context, h->available_bytes, _Alignof(EitsRoiServiceContext), &context) ||
        !object_span(h, sizeof(*h), _Alignof(EitsRoiServiceHandle), &handle)) return EITS_ERR_RANGE;
    error = storage_preflight(&h->storage, context, handle, &required);
    return error == EITS_OK ? authorize_pair(&h->storage, context, handle, required) : error;
}
static bool readonly_pair(const void *p, size_t pbytes, const void *q, size_t qbytes) {
    ServiceSpan s;
    return address_span((uintptr_t)p, pbytes, &s) && apart(s, q, qbytes);
}
static bool prospective_backend(EitsRoiServiceHandle *h, const EitsRoiReader *reader,
                                const EitsRoiProfile *profile) {
    ServiceSpan s, grant;
    if (reader->context == NULL) return reader->context_bytes == 0u;
    return object_span(reader->context, reader->context_bytes, 1u, &s) &&
        address_span(h->storage.region_address, h->storage.region_bytes, &grant) &&
        !overlap(s, grant) &&
        apart(s, h->workspace_handle, sizeof(*h->workspace_handle)) &&
        apart(s, h->workspace_handle->workspace, h->workspace_handle->available_bytes) &&
        apart(s, h->roi_handle, sizeof(*h->roi_handle)) &&
        apart(s, h->roi_handle->context, h->roi_handle->available_bytes) &&
        apart(s, profile, sizeof(*profile)) && apart(s, reader, sizeof(*reader));
}

size_t eits_roi_service_context_bytes(void) { return sizeof(EitsRoiServiceContext); }
size_t eits_roi_service_context_alignment(void) { return _Alignof(EitsRoiServiceContext); }
size_t eits_roi_service_handle_bytes(void) { return sizeof(EitsRoiServiceHandle); }
size_t eits_roi_service_handle_alignment(void) { return _Alignof(EitsRoiServiceHandle); }
size_t eits_roi_service_receipt_bytes(void) { return sizeof(EitsRoiServiceReceipt); }
size_t eits_roi_service_receipt_alignment(void) { return _Alignof(EitsRoiServiceReceipt); }

EitsError eits_roi_service_bind(EitsRoiServiceHandle *h, EitsRoiServiceContext *c,
    size_t bytes, const EitsWorkspaceStorage *storage,
    EitsWorkspaceHandle *workspace, EitsRoiHandle *roi) {
    ServiceSpan handle, context, grant;
    uint32_t required = 0u;
    EitsError error;
    if (!object_span(h, sizeof(*h), _Alignof(EitsRoiServiceHandle), &handle) ||
        !object_span(c, bytes, _Alignof(EitsRoiServiceContext), &context) ||
        !object_span(storage, sizeof(*storage), _Alignof(EitsWorkspaceStorage), &grant))
        return EITS_ERR_RANGE;
    if (!fresh_handle(h)) return EITS_ERR_STATE;
    if (bytes < sizeof(*c) || bytes > EITS_ROI_SERVICE_CONTEXT_CAP) return EITS_ERR_CAPACITY;
    if (overlap(handle, context) || !apart(handle, storage, sizeof(*storage)) ||
        !apart(context, storage, sizeof(*storage)) ||
        !away_from_links(grant, workspace, roi) ||
        !apart(grant, storage->context, storage->context_bytes) ||
        !address_span(storage->region_address, storage->region_bytes, &grant) ||
        !apart(grant, storage, sizeof(*storage)) ||
        !away_from_links(grant, workspace, roi)) return EITS_ERR_RANGE;
    if (!eits_workspace_ready(workspace) || roi->binding_state != EITS_ROI_STATE_BOUND)
        return EITS_ERR_STATE;
    error = storage_preflight(storage, context, handle, &required);
    if (error == EITS_OK) error = authorize_pair(storage, context, handle, required);
    if (error != EITS_OK) return error;
    h->context = c; h->available_bytes = bytes; h->storage = *storage;
    h->workspace_handle = workspace; h->roi_handle = roi;
    h->binding_state = EITS_ROI_SERVICE_BOUND;
    return EITS_OK;
}
EitsError eits_roi_service_cold_init(EitsRoiServiceHandle *h,
    const EitsRoiProfile *profile, const EitsRoiReader *reader,
    uint32_t epoch, uint64_t now, EitsRoiServiceDisposition *out) {
    EitsRoiServiceContext *c;
    EitsError error;
    if (!cold_output(h, profile, reader, out)) return EITS_ERR_RANGE;
    if (h->binding_state != EITS_ROI_SERVICE_BOUND)
        return reject(h, out, EITS_ERR_STATE, EITS_ROI_SERVICE_DETAIL_STATE);
    if (!external_object(h, profile, sizeof(*profile), _Alignof(EitsRoiProfile)) ||
        !external_object(h, reader, sizeof(*reader), _Alignof(EitsRoiReader)) ||
        !readonly_pair(profile, sizeof(*profile), reader, sizeof(*reader)))
        return reject(h, out, EITS_ERR_RANGE, EITS_ROI_SERVICE_DETAIL_ALIAS);
    if (!prospective_backend(h, reader, profile))
        return reject(h, out, EITS_ERR_RANGE, EITS_ROI_SERVICE_DETAIL_ALIAS);
    if (!eits_workspace_ready(h->workspace_handle) ||
        h->roi_handle->binding_state != EITS_ROI_STATE_BOUND)
        return reject(h, out, EITS_ERR_STATE, EITS_ROI_SERVICE_DETAIL_INTEGRATION);
    error = reauthorize(h);
    if (error != EITS_OK) return reject(h, out, error, EITS_ROI_SERVICE_DETAIL_STORAGE);
    c = h->context; prepare_roi(c);
    error = eits_roi_cold_init(h->roi_handle, profile, reader, epoch, now, &c->inner);
    if (error != EITS_OK)
        return publish(h, out, error, EITS_ROI_SERVICE_DETAIL_INNER,
            EITS_ROI_SERVICE_ROI_CALLED_THIS_CALL, error, EITS_OK);
    {
        EitsRoiDisposition initialized = c->inner;
        clear_bytes(c, sizeof(*c));
        c->inner = initialized;
    }
    c->record.version = EITS_ROI_SERVICE_VERSION;
    c->record.identity.package = profile->package;
    c->reader = *reader; c->borrow = NULL;
    c->last_clock_us = now; c->epoch = epoch; c->state = EITS_ROI_SERVICE_IDLE;
    h->binding_state = EITS_ROI_SERVICE_IDLE;
    return publish(h, out, EITS_OK, EITS_ROI_SERVICE_DETAIL_NONE,
        EITS_ROI_SERVICE_ROI_CALLED_THIS_CALL, EITS_OK, EITS_OK);
}
static bool inner_refusal(EitsError error, EitsRoiDetail detail) {
    return error != EITS_OK && (detail == EITS_ROI_DETAIL_ALIAS ||
        (error == EITS_ERR_STATE &&
         (detail == EITS_ROI_DETAIL_JOB_STATE || detail == EITS_ROI_DETAIL_STORAGE)) ||
        (error == EITS_ERR_STALE && detail == EITS_ROI_DETAIL_JOB_STATE));
}
static void engage(EitsRoiServiceContext *c, const EitsJob *job,
                    const EitsIdentity *expected, uint64_t now, EitsError error) {
    clear_bytes(&c->record, sizeof(c->record));
    c->record.version = EITS_ROI_SERVICE_VERSION;
    c->record.identity = *expected;
    c->record.event_id = job->event_id; c->record.crop_id = job->crop_id;
    c->record.kind = job->kind;
    c->record.capture_index = job->capture_index; c->record.row_index = job->row_index;
    c->borrow = NULL; c->last_clock_us = now;
    c->flags = (uint16_t)((c->flags & HAVE_COMPLETED) | HAVE_CURRENT);
    if (error == EITS_OK) {
        c->flags |= DECODER_STARTED; c->state = EITS_ROI_SERVICE_DECODING;
    } else {
        c->flags |= DECISION_VALID | DECODER_ACK_DONE; c->state = EITS_ROI_SERVICE_NEEDS_RETIRE;
        c->record.inner_error = error; c->record.inner_detail = c->inner.detail;
        c->record.decision_sample_us = now;
    }
}

EitsError eits_roi_service_begin(EitsRoiServiceHandle *h, uint16_t slot,
    const EitsIdentity *expected, const EitsRoiInput *input, uint64_t now,
    EitsRoiServiceDisposition *out) {
    EitsRoiServiceContext *c;
    const EitsJob *job;
    EitsError error;
    if (!output_arguments(h, out, expected, sizeof(*expected), input, sizeof(*input)))
        return EITS_ERR_RANGE;
    if (h->binding_state != EITS_ROI_SERVICE_IDLE || h->context->state != EITS_ROI_SERVICE_IDLE)
        return reject(h, out, EITS_ERR_STATE, EITS_ROI_SERVICE_DETAIL_STATE);
    if (!external_object(h, expected, sizeof(*expected), _Alignof(EitsIdentity)) ||
        !external_object(h, input, sizeof(*input), _Alignof(EitsRoiInput)) ||
        !readonly_pair(expected, sizeof(*expected), input, sizeof(*input)))
        return reject(h, out, EITS_ERR_RANGE, EITS_ROI_SERVICE_DETAIL_ALIAS);
    if (slot >= EITS_MAX_JOBS)
        return reject(h, out, EITS_ERR_RANGE, EITS_ROI_SERVICE_DETAIL_ARGUMENT);
    c = h->context; job = &h->workspace_handle->workspace->scheduler.jobs[slot];
    if (job->state != EITS_JOB_COMMITTING || job->reason != EITS_REASON_NONE ||
        job->terminal_us != 0u || (job->kind != EITS_JOB_HELMET && job->kind != EITS_JOB_OCR))
        return reject(h, out, EITS_ERR_STATE, EITS_ROI_SERVICE_DETAIL_NOT_COMMITTING);
    if (!eits_identity_equal(expected, &job->identity))
        return reject(h, out, EITS_ERR_IDENTITY, EITS_ROI_SERVICE_DETAIL_CALLER_ID);
    if (!eits_package_equal(&job->identity.package, &c->record.identity.package))
        return reject(h, out, EITS_ERR_IDENTITY, EITS_ROI_SERVICE_DETAIL_PACKAGE);
    if ((c->flags & HAVE_COMPLETED) && eits_identity_equal(expected, &c->completed))
        return reject(h, out, EITS_ERR_STALE, EITS_ROI_SERVICE_DETAIL_REPLAY);
    if (now < c->last_clock_us || now < job->admitted_us)
        return reject(h, out, EITS_ERR_TIME, EITS_ROI_SERVICE_DETAIL_TIME);
    prepare_roi(c);
    error = eits_roi_begin(h->roi_handle, &h->workspace_handle->workspace->scheduler,
        slot, &h->workspace_handle->workspace->evidence, input, now, &c->inner);
    if (inner_refusal(error, c->inner.detail))
        return publish(h, out, error, EITS_ROI_SERVICE_DETAIL_INNER,
            EITS_ROI_SERVICE_ROI_CALLED_THIS_CALL, error, EITS_OK);
    engage(c, job, expected, now, error); c->record.slot = slot;
    return publish(h, out, error,
        error == EITS_OK ? EITS_ROI_SERVICE_DETAIL_NONE : EITS_ROI_SERVICE_DETAIL_INNER,
        EITS_ROI_SERVICE_ROI_CALLED_THIS_CALL | EITS_ROI_SERVICE_BEGIN_ENGAGED_THIS_CALL,
        error, EITS_OK);
}
static EitsError active_call(EitsRoiServiceHandle *h, const EitsIdentity *expected,
    uint64_t now, EitsRoiDetail detail, unsigned operation, EitsRoiServiceDisposition *out) {
    EitsRoiServiceContext *c;
    EitsError error = expected_arguments(h, expected, out);
    if (error != EITS_OK) return error;
    error = current_expected(h, expected, out, false);
    if (error != EITS_OK) return error;
    c = h->context;
    if ((operation == 0u && c->state != EITS_ROI_SERVICE_DECODING) ||
        (operation == 1u && c->state != EITS_ROI_SERVICE_READY_TO_COMMIT) ||
        (operation == 2u && c->state != EITS_ROI_SERVICE_DECODING &&
         c->state != EITS_ROI_SERVICE_READY_TO_COMMIT))
        return reject(h, out, EITS_ERR_STATE, EITS_ROI_SERVICE_DETAIL_STATE);
    if ((unsigned)detail > (unsigned)EITS_ROI_DETAIL_ALIAS)
        return reject(h, out, EITS_ERR_RANGE, EITS_ROI_SERVICE_DETAIL_ARGUMENT);
    prepare_roi(c);
    if (operation == 0u) error = eits_roi_step(h->roi_handle, &c->record.identity, now, &c->inner);
    else if (operation == 1u) error = eits_roi_commit(h->roi_handle, &c->record.identity, now, &c->inner);
    else error = eits_roi_abort(h->roi_handle, &c->record.identity, now, detail, &c->inner);
    if (!inner_refusal(error, c->inner.detail)) {
        if (c->inner.state == EITS_ROI_STATE_TERMINAL) {
            c->record.inner_error = error; c->record.inner_detail = c->inner.detail;
            c->record.decision_sample_us = 0u; c->flags &= ~(uint32_t)DECISION_VALID;
            if (now >= c->last_clock_us) {
                c->record.decision_sample_us = now; c->flags |= DECISION_VALID; c->last_clock_us = now;
            }
            c->state = EITS_ROI_SERVICE_NEEDS_RETIRE;
        } else if (error == EITS_OK) {
            if (now >= c->last_clock_us) c->last_clock_us = now;
            if (c->inner.state == EITS_ROI_STATE_READY_TO_COMMIT)
                c->state = EITS_ROI_SERVICE_READY_TO_COMMIT;
        }
    }
    return publish(h, out, error,
        error == EITS_OK ? EITS_ROI_SERVICE_DETAIL_NONE : EITS_ROI_SERVICE_DETAIL_INNER,
        EITS_ROI_SERVICE_ROI_CALLED_THIS_CALL, error, EITS_OK);
}
EitsError eits_roi_service_advance(EitsRoiServiceHandle *h, const EitsIdentity *expected,
    uint64_t now, EitsRoiServiceDisposition *out) {
    return active_call(h, expected, now, EITS_ROI_DETAIL_NONE, 0u, out);
}
EitsError eits_roi_service_commit(EitsRoiServiceHandle *h, const EitsIdentity *expected,
    uint64_t now, EitsRoiServiceDisposition *out) {
    return active_call(h, expected, now, EITS_ROI_DETAIL_NONE, 1u, out);
}
EitsError eits_roi_service_abort(EitsRoiServiceHandle *h, const EitsIdentity *expected,
    uint64_t now, EitsRoiDetail detail, EitsRoiServiceDisposition *out) {
    return active_call(h, expected, now, detail, 2u, out);
}
static bool retirement_target(const EitsRoiServiceContext *c,
                               EitsJobState *state, EitsReason *reason) {
    *state = EITS_JOB_FAULT;
    if (!(c->flags & DECODER_STARTED)) {
        switch (c->record.inner_error) {
        case EITS_ERR_CONFIG: *reason = EITS_REASON_CONFIG_PENDING; break;
        case EITS_ERR_TIME: *reason = EITS_REASON_TIME_INVALID; break;
        case EITS_ERR_DEADLINE: *reason = EITS_REASON_TIMEOUT; break;
        case EITS_ERR_CAPACITY: case EITS_ERR_BURST: *reason = EITS_REASON_QUEUE_FULL; break;
        default: *reason = EITS_REASON_BAD_INPUT; break;
        }
        return true;
    }
    switch (c->record.decoder_status) {
    case EITS_ROI_DECODED_CANDIDATE: *state = EITS_JOB_DONE; *reason = EITS_REASON_NONE; break;
    case EITS_ROI_LATE: *reason = EITS_REASON_TIMEOUT; break;
    case EITS_ROI_TIME_FAULT: *reason = EITS_REASON_TIME_BACKWARDS; break;
    case EITS_ROI_UNKNOWN_CONFIG: *reason = EITS_REASON_CONFIG_PENDING; break;
    case EITS_ROI_READER_FAULT: case EITS_ROI_ABORTED: *reason = EITS_REASON_INFERENCE_FAULT; break;
    default: return false;
    }
    return true;
}
EitsError eits_roi_service_retire(EitsRoiServiceHandle *h, const EitsIdentity *expected,
    uint64_t now, EitsRoiServiceDisposition *out) {
    EitsRoiServiceContext *c;
    EitsJob *job;
    EitsJobState next;
    EitsReason reason;
    EitsError roi_error = EITS_OK, error = expected_arguments(h, expected, out);
    uint32_t calls = 0u;
    ServiceSpan candidate;
    if (error != EITS_OK) return error;
    error = current_expected(h, expected, out, false);
    if (error != EITS_OK) return error;
    c = h->context;
    if (c->state != EITS_ROI_SERVICE_NEEDS_RETIRE)
        return reject(h, out, EITS_ERR_STATE, EITS_ROI_SERVICE_DETAIL_STATE);
    job = &h->workspace_handle->workspace->scheduler.jobs[c->record.slot];
    if (!eits_identity_equal(&job->identity, &c->record.identity) ||
        job->state != EITS_JOB_COMMITTING || job->reason != EITS_REASON_NONE || job->terminal_us != 0u)
        return reject(h, out, EITS_ERR_STATE, EITS_ROI_SERVICE_DETAIL_NOT_COMMITTING);
    if (now < c->last_clock_us || now < job->admitted_us)
        return reject(h, out, EITS_ERR_TIME, EITS_ROI_SERVICE_DETAIL_TIME);
    if (c->flags & DECODER_STARTED) {
        prepare_roi(c); calls = EITS_ROI_SERVICE_ROI_CALLED_THIS_CALL;
        roi_error = eits_roi_peek_terminal(h->roi_handle, &c->record.identity, &c->borrow, &c->inner);
        if (roi_error != EITS_OK)
            return publish(h, out, roi_error, EITS_ROI_SERVICE_DETAIL_INTEGRATION,
                calls, roi_error, EITS_OK);
        if (!object_span(c->borrow, sizeof(*c->borrow), _Alignof(EitsRoiCandidate), &candidate) ||
            !eits_identity_equal(&c->borrow->job.identity, &c->record.identity))
            return publish(h, out, EITS_ERR_IDENTITY, EITS_ROI_SERVICE_DETAIL_INTEGRATION,
                calls, roi_error, EITS_OK);
        c->record.decoder_status = c->borrow->status;
    }
    if (!retirement_target(c, &next, &reason))
        return publish(h, out, EITS_ERR_STATE, EITS_ROI_SERVICE_DETAIL_INTEGRATION,
            calls, roi_error, EITS_OK);
    calls |= EITS_ROI_SERVICE_SCHED_CALLED_THIS_CALL;
    error = eits_scheduler_transition(&h->workspace_handle->workspace->scheduler,
        c->record.slot, &c->record.identity, next, now, reason);
    if (error == EITS_OK || error == EITS_ERR_DEADLINE) {
        c->record.retirement_error = error; c->record.scheduler_state = job->state;
        c->record.scheduler_reason = job->reason; c->record.terminal_us = job->terminal_us;
        c->last_clock_us = now; c->flags |= RETIRED; c->state = EITS_ROI_SERVICE_RESULT_AVAILABLE;
    }
    return publish(h, out, error,
        error == EITS_OK ? EITS_ROI_SERVICE_DETAIL_NONE : EITS_ROI_SERVICE_DETAIL_INNER,
        calls, roi_error, error);
}
#if defined(__GNUC__) || defined(__clang__)
#define EITS_SERVICE_NOINLINE __attribute__((__noinline__))
#else
#define EITS_SERVICE_NOINLINE
#endif
static EitsError EITS_SERVICE_NOINLINE reject_receipt(EitsRoiServiceHandle *h, EitsRoiServiceReceipt *receipt,
    const EitsRoiCandidate **candidate, EitsError error, EitsRoiServiceDetail detail) {
    clear_bytes(receipt, sizeof(*receipt)); receipt->version = EITS_ROI_SERVICE_VERSION;
    receipt->state = phase(h); receipt->call_error = error; receipt->call_detail = detail;
    *candidate = NULL;
    return error;
}
#undef EITS_SERVICE_NOINLINE
EitsError eits_roi_service_peek(EitsRoiServiceHandle *h, const EitsIdentity *expected,
    EitsRoiServiceReceipt *receipt, const EitsRoiCandidate **candidate) {
    ServiceSpan output, pointer;
    const EitsRoiServiceContext *c;
    EitsError error = EITS_ERR_STATE;
    EitsRoiServiceDetail detail = EITS_ROI_SERVICE_DETAIL_STATE;
    if (!object_span(receipt, sizeof(*receipt), _Alignof(EitsRoiServiceReceipt), &output) ||
        !outside_protected(h, output) ||
        !object_span(candidate, sizeof(*candidate), _Alignof(const EitsRoiCandidate *), &pointer) ||
        !outside_protected(h, pointer) || overlap(output, pointer) ||
        !apart(output, expected, sizeof(*expected)) || !apart(pointer, expected, sizeof(*expected)))
        return EITS_ERR_RANGE;
    if (h->binding_state != EITS_ROI_SERVICE_IDLE) goto refused;
    if (!external_object(h, expected, sizeof(*expected), _Alignof(EitsIdentity))) {
        error = EITS_ERR_RANGE; detail = EITS_ROI_SERVICE_DETAIL_ALIAS; goto refused;
    }
    c = h->context;
    if (!(c->flags & HAVE_CURRENT)) {
        error = EITS_ERR_STALE; detail = EITS_ROI_SERVICE_DETAIL_CALLER_ID; goto refused;
    }
    if (!eits_identity_equal(expected, &c->record.identity)) {
        error = EITS_ERR_IDENTITY; detail = EITS_ROI_SERVICE_DETAIL_CALLER_ID; goto refused;
    }
    if (c->state != EITS_ROI_SERVICE_RESULT_AVAILABLE && c->state != EITS_ROI_SERVICE_RELEASING)
        goto refused;
    *receipt = c->record;
    receipt->state = c->state;
    receipt->flags = lifetime_flags(h) | EITS_ROI_SERVICE_RECEIPT_VALID;
    *candidate = (receipt->flags & EITS_ROI_SERVICE_CANDIDATE_AVAILABLE) ? c->borrow : NULL;
    return EITS_OK;
refused:
    return reject_receipt(h, receipt, candidate, error, detail);
}
EitsError eits_roi_service_completion_ack(EitsRoiServiceHandle *h,
    const EitsIdentity *expected, EitsRoiServiceDisposition *out) {
    EitsRoiServiceContext *c;
    EitsError roi_error = EITS_OK, scheduler_error = EITS_OK;
    EitsError error = expected_arguments(h, expected, out);
    uint32_t calls = 0u;
    if (error != EITS_OK) return error;
    c = h->context;
    if ((c->flags & HAVE_COMPLETED) && eits_identity_equal(expected, &c->completed))
        return publish(h, out, EITS_OK, EITS_ROI_SERVICE_DETAIL_NONE,
            EITS_ROI_SERVICE_ACK_TOMBSTONE_RETRY, EITS_OK, EITS_OK);
    error = current_expected(h, expected, out, true);
    if (error != EITS_OK) return error;
    if (c->state != EITS_ROI_SERVICE_RESULT_AVAILABLE && c->state != EITS_ROI_SERVICE_RELEASING)
        return reject(h, out, EITS_ERR_STATE, EITS_ROI_SERVICE_DETAIL_STATE);
    c->flags |= BORROW_EXPIRED; c->borrow = NULL; c->state = EITS_ROI_SERVICE_RELEASING;
    if (!(c->flags & SCHEDULER_ACK_DONE)) {
        calls |= EITS_ROI_SERVICE_SCHED_CALLED_THIS_CALL;
        scheduler_error = eits_scheduler_completion_ack(&h->workspace_handle->workspace->scheduler,
            &h->workspace_handle->workspace->evidence, c->record.slot, &c->record.identity);
        c->record.scheduler_ack_error = scheduler_error;
        if (scheduler_error == EITS_OK) c->flags |= SCHEDULER_ACK_DONE;
    }
    /* After scheduler success this branch is never revisited for this job.
     * A replacement slot is not read or ACKed on decoder release retries. */
    if (!(c->flags & DECODER_ACK_DONE)) {
        prepare_roi(c); calls |= EITS_ROI_SERVICE_ROI_CALLED_THIS_CALL;
        roi_error = eits_roi_completion_ack(h->roi_handle, &c->record.identity, &c->inner);
        c->record.decoder_ack_error = roi_error;
        if (roi_error == EITS_OK && !c->inner.waiting && c->inner.state == EITS_ROI_STATE_IDLE)
            c->flags |= DECODER_ACK_DONE;
    }
    if ((c->flags & (DECODER_ACK_DONE | SCHEDULER_ACK_DONE)) ==
        (DECODER_ACK_DONE | SCHEDULER_ACK_DONE)) {
        c->completed = c->record.identity; c->flags = HAVE_COMPLETED; c->state = EITS_ROI_SERVICE_IDLE;
    }
    error = scheduler_error != EITS_OK ? scheduler_error : roi_error;
    return publish(h, out, error,
        c->state == EITS_ROI_SERVICE_IDLE ? EITS_ROI_SERVICE_DETAIL_NONE :
            EITS_ROI_SERVICE_DETAIL_RELEASE_PENDING,
        calls, roi_error, scheduler_error);
}
EitsError eits_roi_service_epoch_reset(EitsRoiServiceHandle *h, uint32_t epoch,
    uint64_t now, EitsRoiServiceDisposition *out) {
    EitsRoiServiceContext *c;
    EitsError error;
    if (!output_arguments(h, out, NULL, 0u, NULL, 0u)) return EITS_ERR_RANGE;
    if (h->binding_state != EITS_ROI_SERVICE_IDLE || h->context->state != EITS_ROI_SERVICE_IDLE)
        return reject(h, out, EITS_ERR_STATE, EITS_ROI_SERVICE_DETAIL_STATE);
    c = h->context;
    if (epoch <= c->epoch)
        return reject(h, out, EITS_ERR_IDENTITY, EITS_ROI_SERVICE_DETAIL_CALLER_ID);
    if (now < c->last_clock_us)
        return reject(h, out, EITS_ERR_TIME, EITS_ROI_SERVICE_DETAIL_TIME);
    prepare_roi(c);
    error = eits_roi_epoch_reset(h->roi_handle, epoch, now, &c->inner);
    if (error == EITS_OK) { c->epoch = epoch; c->last_clock_us = now; }
    return publish(h, out, error,
        error == EITS_OK ? EITS_ROI_SERVICE_DETAIL_NONE : EITS_ROI_SERVICE_DETAIL_INNER,
        EITS_ROI_SERVICE_ROI_CALLED_THIS_CALL, error, EITS_OK);
}
