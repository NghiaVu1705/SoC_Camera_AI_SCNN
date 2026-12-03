#include "eits/roi_result.h"
#include <limits.h>

typedef struct { uintptr_t begin, end; } RoiSpan;

static void clear_bytes(void *object, size_t bytes) {
    uint8_t *p = (uint8_t *)object;
    size_t i;
    for (i = 0u; i < bytes; ++i) p[i] = 0u;
}
static bool hash_present(const uint8_t *hash) {
    size_t i;
    for (i = 0u; i < EITS_SHA256_BYTES; ++i)
        if (hash[i] != 0u) return true;
    return false;
}
static bool package_valid(const EitsPackageIdentity *p) {
    return p->candidate_id != 0u && hash_present(p->graph_sha256) &&
        hash_present(p->numeric_sha256) && hash_present(p->config_sha256);
}
static bool address_span(uintptr_t address, size_t bytes, RoiSpan *span) {
    if (!address || !bytes ||
#if SIZE_MAX > UINTPTR_MAX
        bytes > UINTPTR_MAX ||
#endif
        address > UINTPTR_MAX - (uintptr_t)bytes) return false;
    span->begin = address; span->end = address + (uintptr_t)bytes;
    return true;
}
static bool object_span(const void *object, size_t bytes, size_t alignment,
                        RoiSpan *span) {
    uintptr_t address = (uintptr_t)object;
    return alignment != 0u && address % alignment == 0u &&
        address_span(address, bytes, span);
}
static bool overlap(RoiSpan a, RoiSpan b) {
    return a.begin < b.end && b.begin < a.end;
}
static bool contains(RoiSpan outer, RoiSpan inner) {
    return outer.begin <= inner.begin && inner.end <= outer.end;
}
static bool handle_spans(EitsRoiHandle *h, RoiSpan *handle, RoiSpan *reserved) {
    if (!object_span(h, sizeof(*h), _Alignof(EitsRoiHandle), handle)) return false;
    return h->context != NULL && h->available_bytes >= sizeof(*h->context) &&
        h->available_bytes <= EITS_ROI_CONTEXT_CAP &&
        object_span(h->context, h->available_bytes, _Alignof(EitsRoiContext), reserved) &&
        !overlap(*handle, *reserved);
}
static bool external_object(EitsRoiHandle *h, const void *object, size_t bytes,
                            size_t alignment, RoiSpan *span) {
    RoiSpan handle, reserved, callback;
    if (!handle_spans(h, &handle, &reserved) ||
        !object_span(object, bytes, alignment, span) ||
        overlap(*span, handle) || overlap(*span, reserved)) return false;
    if (h->storage.context != NULL &&
        (!object_span(h->storage.context, h->storage.context_bytes, 1u, &callback) ||
         overlap(*span, callback))) return false;
    if (h->binding_state == EITS_ROI_STATE_IDLE && h->context->reader.context != NULL &&
        (!object_span(h->context->reader.context, h->context->reader.context_bytes,
                      1u, &callback) || overlap(*span, callback))) return false;
    return true;
}
static EitsError storage_preflight(const EitsWorkspaceStorage *s,
                                   RoiSpan reserved, RoiSpan handle,
                                   uint32_t *required) {
    RoiSpan region, callback;
    const uint32_t common = EITS_WORKSPACE_CPU_READ_WRITE |
        EITS_WORKSPACE_INITIALIZED | EITS_WORKSPACE_RESERVED | EITS_WORKSPACE_EXCLUSIVE;
    const uint32_t all = common | EITS_WORKSPACE_LINKER_APPROVED |
        EITS_WORKSPACE_BOOT_APPROVED;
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
    if ((s->properties & ~all) != 0u ||
        (s->properties & *required) != *required ||
        !s->reservation_id || !s->authorize) return EITS_ERR_STATE;
    if (!address_span(s->region_address, s->region_bytes, &region) ||
        !contains(region, reserved)) return EITS_ERR_RANGE;
    if (s->context == NULL) {
        if (s->context_bytes != 0u) return EITS_ERR_RANGE;
    } else if (!object_span(s->context, s->context_bytes, 1u, &callback) ||
               overlap(callback, reserved) || overlap(callback, handle)) return EITS_ERR_RANGE;
    return EITS_OK;
}
static EitsError authorize(EitsRoiHandle *h, RoiSpan reserved, uint32_t required) {
    return h->storage.authorize(h->storage.context, h->storage.kind, reserved.begin,
        (size_t)(reserved.end - reserved.begin), h->storage.reservation_id,
        required) == EITS_OK ? EITS_OK : EITS_ERR_STATE;
}
static EitsError disposition(EitsRoiDisposition *out, EitsError error,
                             EitsRoiDetail detail, EitsRoiState state, bool waiting) {
    out->detail = detail; out->state = state; out->waiting = waiting;
    return error;
}
/* Pointer preflight must not publish even an error disposition. A different
 * invalid argument cannot authorize overwriting any prospective input/context
 * interval, and peek has two writable outputs to protect independently. */
static bool output_disjoint(RoiSpan output, const void *object, size_t bytes) {
    RoiSpan prospective;
    uintptr_t address = (uintptr_t)object;
    if (object == NULL) return true;
    if (bytes == 0u) return address < output.begin || address >= output.end;
    return address_span(address, bytes, &prospective) && !overlap(output, prospective);
}
static bool output_preflight(EitsRoiHandle *h, EitsRoiDisposition *out,
                              RoiSpan *output) {
    RoiSpan handle, reserved, active;
    if (!handle_spans(h, &handle, &reserved) ||
        !external_object(h, out, sizeof(*out), _Alignof(EitsRoiDisposition), output))
        return false;
    /* The scheduler pin survives IDLE/ACK/epoch reset. Protect that whole
     * object even on clone-begin/wrong-state error paths, before any write.
     * Evidence protection retains its existing active-job lifetime. */
    if (h->binding_state == EITS_ROI_STATE_IDLE) {
        if ((h->context->scheduler != NULL || h->context->state != EITS_ROI_STATE_IDLE) &&
            (!object_span(h->context->scheduler, sizeof(EitsScheduler),
                          _Alignof(EitsScheduler), &active) || overlap(*output, active)))
            return false;
        if (h->context->state != EITS_ROI_STATE_IDLE &&
            (!object_span(h->context->evidence_store, sizeof(EitsEvidenceStore),
                          _Alignof(EitsEvidenceStore), &active) || overlap(*output, active)))
            return false;
    }
    return true;
}
static EitsError access(EitsRoiHandle *h, EitsRoiDisposition *out) {
    RoiSpan output;
    if (!output_preflight(h, out, &output)) return EITS_ERR_RANGE;
    if (h->binding_state != EITS_ROI_STATE_IDLE)
        return disposition(out, EITS_ERR_STATE, EITS_ROI_DETAIL_STORAGE,
                            h->binding_state, false);
    return EITS_OK;
}
static EitsError terminal(EitsRoiContext *c, EitsRoiCandidateStatus status,
                          EitsError error, EitsRoiDetail detail,
                          EitsRoiDisposition *out) {
    c->candidate.status = status; c->candidate.detail = detail;
    c->state = EITS_ROI_STATE_TERMINAL;
    return disposition(out, error, detail, c->state, false);
}
static bool domain_shape(const EitsRoiHeadDomain *d, EitsRoiHead head) {
    return d->head == head && d->layout == EITS_ROI_LOGICAL_CHW &&
        d->encoding == EITS_ROI_SIGNED_S32 && d->zero_point == 0 &&
        d->height == 1u &&
        d->channels == (head == EITS_ROI_HEAD_HELMET ? 3u : EITS_ROI_OCR_CLASSES) &&
        d->width == (head == EITS_ROI_HEAD_HELMET ? 1u : EITS_ROI_OCR_STEPS);
}
static bool raw_shape(const EitsRoiRawRef *r, EitsRoiHead head) {
    uint32_t elements = head == EITS_ROI_HEAD_HELMET ? 3u : 1440u;
    return r->lease_id != 0u && r->generation != 0u && r->head == head &&
        r->layout == EITS_ROI_LOGICAL_CHW && r->encoding == EITS_ROI_SIGNED_S32 &&
        r->channels == (head == EITS_ROI_HEAD_HELMET ? 3u : EITS_ROI_OCR_CLASSES) &&
        r->height == 1u && r->width == (head == EITS_ROI_HEAD_HELMET ? 1u : EITS_ROI_OCR_STEPS) &&
        r->element_count == elements && r->byte_count == elements * 4u;
}
static bool raw_equal(const EitsRoiRawRef *a, const EitsRoiRawRef *b) {
    return eits_identity_equal(&a->producer, &b->producer) &&
        a->lease_id == b->lease_id && a->generation == b->generation &&
        a->head == b->head && a->layout == b->layout && a->encoding == b->encoding &&
        a->byte_count == b->byte_count && a->element_count == b->element_count &&
        a->channels == b->channels && a->height == b->height && a->width == b->width;
}
static bool job_equal(const EitsJob *a, const EitsJob *b) {
    return eits_identity_equal(&a->identity, &b->identity) &&
        a->event_id == b->event_id && a->admitted_us == b->admitted_us &&
        a->deadline_us == b->deadline_us && a->terminal_us == b->terminal_us &&
        a->kind == b->kind && a->state == b->state && a->reason == b->reason &&
        a->evidence.slot == b->evidence.slot && a->evidence.generation == b->evidence.generation &&
        a->crop_id == b->crop_id && a->x == b->x && a->y == b->y &&
        a->width == b->width && a->height == b->height &&
        a->capture_index == b->capture_index && a->row_index == b->row_index;
}
/* One retained slot, not a scan/history table. Under the pinned initialized-
 * once API-only scheduler lifetime, retirement prevents resurrection while
 * allowing EDF to serve an older, still-pending admitted job next. */
static bool previous_job_retired(const EitsRoiContext *c,
                                  const EitsScheduler *scheduler) {
    const EitsJob *previous;
    if (!c->have_completed) return true;
    if (c->scheduler_slot >= EITS_MAX_JOBS) return false;
    previous = &scheduler->jobs[c->scheduler_slot];
    if (previous->state == EITS_JOB_FREE) return true;
    if (eits_identity_equal(&previous->identity, &c->last_completed))
        return previous->state == EITS_JOB_DONE || previous->state == EITS_JOB_FAULT;
    return (unsigned)previous->state >= (unsigned)EITS_JOB_LEASED &&
        (unsigned)previous->state <= (unsigned)EITS_JOB_FAULT &&
        (unsigned)previous->kind <= (unsigned)EITS_JOB_OCR &&
        eits_package_equal(&previous->identity.package, &c->candidate.profile.package) &&
        previous->identity.job_id != 0u && previous->identity.job_id > c->job_highwater &&
        previous->identity.job_id <= scheduler->last_job_id;
}
static bool add_i64(int64_t a, int64_t b, int64_t *out) {
    if ((b > 0 && a > INT64_MAX - b) || (b < 0 && a < INT64_MIN - b)) return false;
    *out = a + b; return true;
}
static bool affine_value(const EitsRoiInverseAxis *a, int64_t delta,
                          EitsRoiEdgeRounding rounding, int64_t *out) {
    int64_t product, quotient, remainder;
    if (!a->numerator || !a->denominator ||
        delta > INT64_MAX / (int64_t)a->numerator ||
        delta < INT64_MIN / (int64_t)a->numerator) return false;
    product = delta * (int64_t)a->numerator;
    quotient = product / (int64_t)a->denominator;
    remainder = product % (int64_t)a->denominator;
    if (rounding == EITS_ROI_EDGE_MIN_FLOOR && remainder < 0) --quotient;
    if (rounding == EITS_ROI_EDGE_MAX_CEIL && remainder > 0) ++quotient;
    return add_i64((int64_t)a->origin_q8, quotient, out);
}
static bool transform_valid(const EitsRoiEdgeTransform *t) {
    int64_t edge;
    uint64_t right = (uint64_t)t->left + t->resized_width;
    uint64_t bottom = (uint64_t)t->top + t->resized_height;
    if (!t->approved || !hash_present(t->transform_sha256) ||
        (t->coordinate_space != EITS_ROI_LOCAL_RAW_CAMERA_CROP &&
         t->coordinate_space != EITS_ROI_LOCAL_RECTIFIED_ROW_PLANE) ||
        !t->input_width || !t->input_height || !t->source_width || !t->source_height ||
        t->input_width > EITS_MAX_IMAGE_PIXELS || t->input_height > EITS_MAX_IMAGE_PIXELS ||
        t->source_width > EITS_MAX_IMAGE_PIXELS || t->source_height > EITS_MAX_IMAGE_PIXELS ||
        !t->resized_width || !t->resized_height ||
        right > t->input_width || bottom > t->input_height) return false;
    if (!affine_value(&t->x, 0, EITS_ROI_EDGE_MIN_FLOOR, &edge) || edge < 0 ||
        edge > (int64_t)t->source_width * 256 ||
        !affine_value(&t->x, (int64_t)t->resized_width * 256,
                      EITS_ROI_EDGE_MAX_CEIL, &edge) || edge < 0 ||
        edge > (int64_t)t->source_width * 256) return false;
    if (!affine_value(&t->y, 0, EITS_ROI_EDGE_MIN_FLOOR, &edge) || edge < 0 ||
        edge > (int64_t)t->source_height * 256 ||
        !affine_value(&t->y, (int64_t)t->resized_height * 256,
                      EITS_ROI_EDGE_MAX_CEIL, &edge) || edge < 0 ||
        edge > (int64_t)t->source_height * 256) return false;
    return true;
}

size_t eits_roi_context_bytes(void) { return sizeof(EitsRoiContext); }
size_t eits_roi_context_alignment(void) { return _Alignof(EitsRoiContext); }
size_t eits_roi_handle_bytes(void) { return sizeof(EitsRoiHandle); }
size_t eits_roi_handle_alignment(void) { return _Alignof(EitsRoiHandle); }

EitsError eits_roi_bind(EitsRoiHandle *h, EitsRoiContext *c,
    size_t available_bytes, const EitsWorkspaceStorage *storage) {
    RoiSpan handle, reserved, metadata;
    uint32_t required = 0u;
    EitsError error;
    if (!object_span(h, sizeof(*h), _Alignof(EitsRoiHandle), &handle) ||
        !object_span(c, available_bytes, _Alignof(EitsRoiContext), &reserved) ||
        !object_span(storage, sizeof(*storage), _Alignof(EitsWorkspaceStorage), &metadata))
        return EITS_ERR_RANGE;
    if (available_bytes < sizeof(*c) || available_bytes > EITS_ROI_CONTEXT_CAP)
        return EITS_ERR_CAPACITY;
    if (overlap(handle, reserved) || overlap(metadata, reserved) || overlap(handle, metadata))
        return EITS_ERR_RANGE;
    if (h->binding_state != EITS_ROI_STATE_FRESH || h->context != NULL ||
        h->available_bytes != 0u) return EITS_ERR_STATE;
    error = storage_preflight(storage, reserved, handle, &required);
    if (error != EITS_OK) return error;
    /* Use the external descriptor without writing the fresh handle first. */
    error = storage->authorize(storage->context, storage->kind, reserved.begin,
        (size_t)(reserved.end - reserved.begin), storage->reservation_id, required);
    if (error != EITS_OK) return EITS_ERR_STATE;
    h->context = c; h->available_bytes = available_bytes; h->storage = *storage;
    h->binding_state = EITS_ROI_STATE_BOUND;
    return EITS_OK;
}

EitsError eits_roi_cold_init(EitsRoiHandle *h, const EitsRoiProfile *profile,
    const EitsRoiReader *reader, uint32_t epoch, uint64_t now, EitsRoiDisposition *out) {
    RoiSpan handle, reserved, p, r, output, callback;
    uint32_t required = 0u;
    EitsError error;
    bool profile_valid, reader_valid, reader_readable, callback_valid = true;
    if (!handle_spans(h, &handle, &reserved) ||
        !output_preflight(h, out, &output) ||
        !output_disjoint(output, profile, sizeof(*profile)) ||
        !output_disjoint(output, reader, sizeof(*reader)))
        return EITS_ERR_RANGE;
    /* Evaluate independently: a NULL/invalid reader cannot hide profile/out
     * alias, and invalid profile configuration cannot hide backend/out alias.
     * Inspect backend metadata only after reader's typed interval is valid. */
    profile_valid = external_object(h, profile, sizeof(*profile), _Alignof(EitsRoiProfile), &p);
    reader_readable = object_span(reader, sizeof(*reader), _Alignof(EitsRoiReader), &r);
    reader_valid = external_object(h, reader, sizeof(*reader), _Alignof(EitsRoiReader), &r);
    /* A readable typed reader inside the reservation is still rejected, but
     * its prospective backend cannot be overwritten by that rejection. */
    if (reader_readable && reader->context != NULL) {
        if (!output_disjoint(output, reader->context, reader->context_bytes)) return EITS_ERR_RANGE;
        callback_valid = external_object(h, reader->context, reader->context_bytes, 1u, &callback);
    }
    if (h->binding_state != EITS_ROI_STATE_BOUND)
        return disposition(out, EITS_ERR_STATE, EITS_ROI_DETAIL_STORAGE, h->binding_state, false);
    if (!profile_valid || !reader_valid)
        return disposition(out, EITS_ERR_RANGE, EITS_ROI_DETAIL_ALIAS, h->binding_state, false);
    if (overlap(p, r))
        return disposition(out, EITS_ERR_RANGE, EITS_ROI_DETAIL_ALIAS, h->binding_state, false);
    if (profile->version != EITS_ROI_PROFILE_VERSION || !package_valid(&profile->package) ||
        !hash_present(profile->preprocessing_sha256) || !hash_present(profile->profile_sha256) ||
        !hash_present(profile->backend_sha256) ||
        profile->backend_kind < EITS_ROI_BACKEND_ENGINEER_CANDIDATE ||
        profile->backend_kind > EITS_ROI_BACKEND_TARGET_CANDIDATE)
        return disposition(out, EITS_ERR_CONFIG, EITS_ROI_DETAIL_CONFIG_PENDING, h->binding_state, false);
    if (!domain_shape(&profile->helmet, EITS_ROI_HEAD_HELMET) ||
        !domain_shape(&profile->ocr, EITS_ROI_HEAD_OCR))
        return disposition(out, EITS_ERR_CONFIG, EITS_ROI_DETAIL_SHAPE_LAYOUT, h->binding_state, false);
    if (!reader->acquire || !reader->read || !reader->release ||
        (reader->context == NULL && reader->context_bytes != 0u))
        return disposition(out, EITS_ERR_CONFIG, EITS_ROI_DETAIL_CONFIG_PENDING, h->binding_state, false);
    if (reader->context != NULL) {
        if (!callback_valid)
            return disposition(out, EITS_ERR_RANGE, EITS_ROI_DETAIL_ALIAS, h->binding_state, false);
        if (overlap(callback, p) || overlap(callback, r))
            return disposition(out, EITS_ERR_RANGE, EITS_ROI_DETAIL_ALIAS, h->binding_state, false);
    }
    error = storage_preflight(&h->storage, reserved, handle, &required);
    if (error == EITS_OK) error = authorize(h, reserved, required);
    if (error != EITS_OK)
        return disposition(out, error, EITS_ROI_DETAIL_STORAGE, h->binding_state, false);
    h->binding_state = EITS_ROI_STATE_INITIALIZING;
    clear_bytes(h->context, sizeof(*h->context));
    h->context->candidate.profile = *profile; h->context->reader = *reader;
    h->context->epoch = epoch; h->context->last_clock_us = now;
    h->context->state = EITS_ROI_STATE_IDLE;
    h->binding_state = EITS_ROI_STATE_IDLE;
    return disposition(out, EITS_OK, EITS_ROI_DETAIL_NONE, EITS_ROI_STATE_IDLE, false);
}

EitsError eits_roi_begin(EitsRoiHandle *h, const EitsScheduler *scheduler,
    uint16_t slot, EitsEvidenceStore *evidence, const EitsRoiInput *input,
    uint64_t now, EitsRoiDisposition *out) {
    RoiSpan s, e, in, output;
    EitsEvidenceRef ref;
    const EitsJob *job;
    const EitsRoiHeadDomain *domain;
    EitsRoiContext *c;
    EitsRoiHead head;
    EitsError error;
    if (!output_preflight(h, out, &output) ||
        !output_disjoint(output, scheduler, sizeof(*scheduler)) ||
        !output_disjoint(output, evidence, sizeof(*evidence)) ||
        !output_disjoint(output, input, sizeof(*input))) return EITS_ERR_RANGE;
    error = access(h, out);
    if (error != EITS_OK) return error;
    c = h->context;
    if (c->state != EITS_ROI_STATE_IDLE || c->raw_owned || c->evidence_owned)
        return disposition(out, EITS_ERR_STATE, EITS_ROI_DETAIL_JOB_STATE, c->state, false);
    if (!external_object(h, scheduler, sizeof(*scheduler), _Alignof(EitsScheduler), &s) ||
        !external_object(h, evidence, sizeof(*evidence), _Alignof(EitsEvidenceStore), &e) ||
        !external_object(h, input, sizeof(*input), _Alignof(EitsRoiInput), &in) ||
        !external_object(h, out, sizeof(*out), _Alignof(EitsRoiDisposition), &output))
        return disposition(out, EITS_ERR_RANGE, EITS_ROI_DETAIL_ALIAS, c->state, false);
    if (overlap(s, output) || overlap(e, output) || overlap(in, output)) return EITS_ERR_RANGE;
    if (overlap(s, e) || overlap(s, in) || overlap(e, in))
        return disposition(out, EITS_ERR_RANGE, EITS_ROI_DETAIL_ALIAS, c->state, false);
    if (slot >= EITS_MAX_JOBS)
        return disposition(out, EITS_ERR_RANGE, EITS_ROI_DETAIL_JOB_STATE, c->state, false);
    job = &scheduler->jobs[slot];
    if (job->state != EITS_JOB_COMMITTING ||
        (job->kind != EITS_JOB_HELMET && job->kind != EITS_JOB_OCR) ||
        job->reason != EITS_REASON_NONE || job->terminal_us != 0u)
        return disposition(out, EITS_ERR_STATE, EITS_ROI_DETAIL_JOB_STATE, c->state, false);
    if (!package_valid(&job->identity.package) || !job->identity.job_id ||
        !scheduler->package_bound || !scheduler->have_job_id ||
        !scheduler->last_job_id || (c->scheduler != NULL && scheduler != c->scheduler) ||
        !eits_package_equal(&scheduler->package, &c->candidate.profile.package) ||
        !eits_package_equal(&job->identity.package, &c->candidate.profile.package) ||
        job->identity.camera_epoch != c->epoch || job->identity.job_id > scheduler->last_job_id ||
        (c->have_job_highwater && scheduler->last_job_id < c->job_highwater) ||
        (c->have_completed && eits_identity_equal(&job->identity, &c->last_completed)) ||
        !eits_identity_equal(&input->raw.producer, &job->identity))
        return disposition(out, EITS_ERR_IDENTITY, EITS_ROI_DETAIL_IDENTITY_GENERATION, c->state, false);
    if (!previous_job_retired(c, scheduler))
        return disposition(out, EITS_ERR_STALE, EITS_ROI_DETAIL_JOB_STATE, c->state, false);
    if (!job->width || !job->height ||
        job->width > EITS_MAX_IMAGE_PIXELS || job->height > EITS_MAX_IMAGE_PIXELS ||
        job->capture_index >= EITS_MAX_CAPTURES || job->row_index > 1u ||
        (job->kind == EITS_JOB_OCR && !job->event_id) ||
        job->deadline_us < job->admitted_us)
        return disposition(out, EITS_ERR_RANGE, EITS_ROI_DETAIL_JOB_STATE, c->state, false);
    head = job->kind == EITS_JOB_HELMET ? EITS_ROI_HEAD_HELMET : EITS_ROI_HEAD_OCR;
    domain = head == EITS_ROI_HEAD_HELMET ? &c->candidate.profile.helmet : &c->candidate.profile.ocr;
    if (!domain_shape(domain, head) || !raw_shape(&input->raw, head))
        return disposition(out, EITS_ERR_CONFIG, EITS_ROI_DETAIL_SHAPE_LAYOUT, c->state, false);
    if (!domain->common_unit_verified || !domain->unit_numerator || !domain->unit_denominator)
        return disposition(out, EITS_ERR_CONFIG, EITS_ROI_DETAIL_NUMERIC_OPEN, c->state, false);
    /* Source-time conversion/provenance belongs to the existing trusted
     * observation boundary. Preserve it; never substitute decode wall time. */
    if (!input->source_time.valid || !input->source_time.timebase_num ||
        !input->source_time.timebase_den ||
        (unsigned)input->source_time.provenance > (unsigned)EITS_TIME_CAMERA_OBSERVATION)
        return disposition(out, EITS_ERR_TIME, EITS_ROI_DETAIL_SOURCE_TIME, c->state, false);
    if (now < c->last_clock_us || now < job->admitted_us || now < input->eof_monotonic_us)
        return disposition(out, EITS_ERR_TIME, EITS_ROI_DETAIL_TIME_REVERSAL, c->state, false);
    if (now > job->deadline_us)
        return disposition(out, EITS_ERR_DEADLINE, EITS_ROI_DETAIL_DEADLINE, c->state, false);
    if (!transform_valid(&input->transform) ||
        input->transform.camera_epoch != job->identity.camera_epoch ||
        input->transform.frame_id != job->identity.frame_id ||
        input->transform.job_id != job->identity.job_id || input->transform.crop_id != job->crop_id ||
        input->transform.capture_index != job->capture_index ||
        input->transform.row_index != job->row_index ||
        (input->transform.coordinate_space == EITS_ROI_LOCAL_RAW_CAMERA_CROP &&
         (input->transform.source_width != job->width || input->transform.source_height != job->height)))
        return disposition(out, EITS_ERR_CONFIG, EITS_ROI_DETAIL_INVALID_TRANSFORM, c->state, false);
    error = eits_evidence_get(evidence, job->evidence, &ref);
    if (error != EITS_OK)
        return disposition(out, error, EITS_ROI_DETAIL_EVIDENCE, c->state, false);
    if (!job->evidence.generation || !evidence->slots[job->evidence.slot].leases ||
        ref.camera_epoch != job->identity.camera_epoch || ref.frame_id != job->identity.frame_id ||
        !ref.buffer_id || !ref.region_id || !ref.width || !ref.height ||
        ref.width > EITS_MAX_IMAGE_PIXELS || ref.height > EITS_MAX_IMAGE_PIXELS ||
        !ref.length_bytes || !hash_present(ref.content_sha256) ||
        (ref.offset_bytes & 15u) != 0u || ref.offset_bytes > UINT64_MAX - ref.length_bytes ||
        ref.offset_bytes + ref.length_bytes > ref.region_bytes ||
        (uint64_t)job->x + job->width > ref.width || (uint64_t)job->y + job->height > ref.height)
        return disposition(out, EITS_ERR_RANGE, EITS_ROI_DETAIL_EVIDENCE, c->state, false);
    /* Last potentially rejecting operation; no context mutation on preflight
     * rejection. This retain is distinct from scheduler/event ownership. */
    error = eits_evidence_retain(evidence, job->evidence);
    if (error != EITS_OK)
        return disposition(out, error, EITS_ROI_DETAIL_EVIDENCE, c->state, false);
    /* Keep the immutable profile/provenance attached to every candidate. */
    clear_bytes((uint8_t *)&c->candidate + offsetof(EitsRoiCandidate, job),
                sizeof(c->candidate) - offsetof(EitsRoiCandidate, job));
    c->candidate.job = *job; c->candidate.source_time = input->source_time;
    c->candidate.eof_monotonic_us = input->eof_monotonic_us;
    c->candidate.begin_monotonic_us = now; c->candidate.raw = input->raw;
    c->candidate.transform = input->transform; c->candidate.hints = input->hints;
    c->candidate.status = EITS_ROI_CANDIDATE_PENDING;
    c->candidate.helmet_class = EITS_HELMET_UNVERIFIABLE;
    c->candidate.candidate_only = true;
    c->scheduler = scheduler; c->scheduler_slot = slot; c->evidence_store = evidence;
    c->evidence_owned = true; c->raw_owned = false;
    c->acquire_attempts = 0u; c->read_attempts = 0u; c->plane = 0u; c->tie_mask = 0u;
    /* Admission sample remains fixed through decode/ACK: a replacement can
     * be admitted after terminal decision but before decoder completion ACK. */
    c->job_highwater = scheduler->last_job_id; c->have_job_highwater = true;
    c->last_clock_us = now; c->state = EITS_ROI_STATE_ACQUIRING;
    return disposition(out, EITS_OK, EITS_ROI_DETAIL_NONE, c->state, false);
}

static EitsError expected_argument(EitsRoiHandle *h, const EitsIdentity *expected,
                                   EitsRoiDisposition *out) {
    RoiSpan id, output;
    EitsError error;
    if (!output_preflight(h, out, &output) ||
        !output_disjoint(output, expected, sizeof(*expected))) return EITS_ERR_RANGE;
    error = access(h, out);
    if (error != EITS_OK) return error;
    if (!external_object(h, expected, sizeof(*expected), _Alignof(EitsIdentity), &id) ||
        !external_object(h, out, sizeof(*out), _Alignof(EitsRoiDisposition), &output))
        return disposition(out, EITS_ERR_RANGE, EITS_ROI_DETAIL_ALIAS, h->context->state, false);
    if (overlap(id, output)) return EITS_ERR_RANGE;
    return EITS_OK;
}
static EitsError active_identity(EitsRoiContext *c, const EitsIdentity *expected,
                                 EitsRoiDisposition *out) {
    if (!eits_identity_equal(expected, &c->candidate.job.identity))
        return disposition(out, EITS_ERR_IDENTITY, EITS_ROI_DETAIL_IDENTITY_GENERATION, c->state, false);
    return EITS_OK;
}
static EitsError active_metadata(EitsRoiHandle *h, EitsRoiDisposition *out) {
    RoiSpan scheduler, evidence;
    EitsRoiContext *c = h->context;
    const EitsEvidenceSlot *entry;
    if (!external_object(h, c->scheduler, sizeof(*c->scheduler), _Alignof(EitsScheduler), &scheduler) ||
        !external_object(h, c->evidence_store, sizeof(*c->evidence_store),
                         _Alignof(EitsEvidenceStore), &evidence) || overlap(scheduler, evidence) ||
        c->scheduler_slot >= EITS_MAX_JOBS ||
        !job_equal(&c->scheduler->jobs[c->scheduler_slot], &c->candidate.job) ||
        !c->scheduler->package_bound ||
        !eits_package_equal(&c->scheduler->package, &c->candidate.profile.package))
        return terminal(c, EITS_ROI_READER_FAULT, EITS_ERR_IDENTITY,
                        EITS_ROI_DETAIL_IDENTITY_GENERATION, out);
    if (c->candidate.job.evidence.slot >= EITS_MAX_EVIDENCE)
        return terminal(c, EITS_ROI_READER_FAULT, EITS_ERR_STALE, EITS_ROI_DETAIL_EVIDENCE, out);
    entry = &c->evidence_store->slots[c->candidate.job.evidence.slot];
    if (!c->evidence_owned || !entry->used || !entry->leases ||
        entry->generation != c->candidate.job.evidence.generation ||
        entry->ref.camera_epoch != c->candidate.job.identity.camera_epoch ||
        entry->ref.frame_id != c->candidate.job.identity.frame_id ||
        (uint64_t)c->candidate.job.x + c->candidate.job.width > entry->ref.width ||
        (uint64_t)c->candidate.job.y + c->candidate.job.height > entry->ref.height)
        return terminal(c, EITS_ROI_READER_FAULT, EITS_ERR_STALE, EITS_ROI_DETAIL_EVIDENCE, out);
    return EITS_OK;
}
static EitsError accept_clock(EitsRoiContext *c, uint64_t now, EitsRoiDisposition *out) {
    if (now < c->last_clock_us || now < c->candidate.job.admitted_us ||
        now < c->candidate.eof_monotonic_us)
        return terminal(c, EITS_ROI_TIME_FAULT, EITS_ERR_TIME, EITS_ROI_DETAIL_TIME_REVERSAL, out);
    c->last_clock_us = now;
    return EITS_OK;
}
static void rank_ocr_plane(EitsRoiContext *c) {
    unsigned t;
    for (t = 0u; t < EITS_ROI_OCR_STEPS; ++t) {
        int32_t value = c->reply.read.words[t];
        uint64_t bit = UINT64_C(1) << t;
        if (c->plane == 0u) {
            c->maximum[t] = value; c->runner_up[t] = INT32_MIN; c->winner[t] = 0u;
        } else if (value > c->maximum[t]) {
            c->runner_up[t] = c->maximum[t]; c->maximum[t] = value;
            c->winner[t] = c->plane; c->tie_mask &= ~bit;
        } else if (value == c->maximum[t]) {
            c->runner_up[t] = value; c->tie_mask |= bit;
        } else if (value > c->runner_up[t]) c->runner_up[t] = value;
    }
}
static bool decode_ocr(EitsRoiContext *c) {
    static const char alphabet[] = EITS_ROI_OCR_ALPHABET;
    unsigned t;
    uint8_t previous = EITS_ROI_OCR_BLANK;
    c->candidate.minimum_raw_margin = UINT32_MAX;
    for (t = 0u; t < EITS_ROI_OCR_STEPS; ++t) {
        int64_t margin = (int64_t)c->maximum[t] - (int64_t)c->runner_up[t];
        uint8_t symbol = c->winner[t];
        if (margin < 0 || margin > UINT32_MAX || symbol >= EITS_ROI_OCR_CLASSES) return false;
        if ((uint32_t)margin < c->candidate.minimum_raw_margin)
            c->candidate.minimum_raw_margin = (uint32_t)margin;
        if (symbol != EITS_ROI_OCR_BLANK && symbol != previous) {
            if (c->candidate.text_length >= EITS_ROI_OCR_STEPS) return false;
            c->candidate.text[c->candidate.text_length++] = alphabet[symbol];
        }
        previous = symbol; /* Blank updates previous too: A, blank, A => AA. */
    }
    c->candidate.text[c->candidate.text_length] = '\0';
    if (c->tie_mask != 0u) c->candidate.flags |= EITS_ROI_FLAG_TOP_TIE;
    if (c->candidate.text_length == 0u) c->candidate.flags |= EITS_ROI_FLAG_EMPTY_TEXT;
    c->candidate.flags |= c->candidate.text_length <= 23u ?
        EITS_ROI_FLAG_ROW_FITS_EVENT_FIELD : EITS_ROI_FLAG_EVENT_FIELD_OVERFLOW;
    return true;
}
static bool decode_helmet(EitsRoiContext *c) {
    int32_t maximum = c->reply.read.words[0], runner_up = INT32_MIN;
    uint8_t winner = 0u;
    bool tie = false;
    unsigned i;
    int64_t margin;
    for (i = 1u; i < 3u; ++i) {
        int32_t value = c->reply.read.words[i];
        if (value > maximum) {
            runner_up = maximum; maximum = value; winner = (uint8_t)i; tie = false;
        } else if (value == maximum) { runner_up = value; tie = true; }
        else if (value > runner_up) runner_up = value;
    }
    margin = (int64_t)maximum - (int64_t)runner_up;
    if (margin < 0 || margin > UINT32_MAX) return false;
    c->candidate.minimum_raw_margin = (uint32_t)margin;
    c->candidate.helmet_class = (EitsHelmetClass)winner;
    if (tie) c->candidate.flags |= EITS_ROI_FLAG_TOP_TIE;
    return true;
}

EitsError eits_roi_step(EitsRoiHandle *h, const EitsIdentity *expected,
    uint64_t now, EitsRoiDisposition *out) {
    EitsRoiContext *c;
    EitsRoiIoStatus status;
    uint16_t ordinal, count;
    EitsError error = expected_argument(h, expected, out);
    if (error != EITS_OK) return error;
    c = h->context;
    error = active_identity(c, expected, out);
    if (error != EITS_OK) return error;
    if (c->state != EITS_ROI_STATE_ACQUIRING && c->state != EITS_ROI_STATE_READING)
        return disposition(out, EITS_ERR_STATE, EITS_ROI_DETAIL_JOB_STATE, c->state, false);
    error = active_metadata(h, out);
    if (error == EITS_OK) error = accept_clock(c, now, out);
    if (error != EITS_OK) return error;
    if (c->state == EITS_ROI_STATE_ACQUIRING) {
        if (c->raw_owned || c->acquire_attempts >= EITS_ROI_ACQUIRE_LIMIT)
            return terminal(c, EITS_ROI_READER_FAULT, EITS_ERR_STATE, EITS_ROI_DETAIL_ACQUIRE_LIMIT, out);
        ++c->acquire_attempts;
        clear_bytes(&c->reply.acquire, sizeof(c->reply.acquire));
        status = c->reader.acquire(c->reader.context, &c->candidate.raw, &c->reply.acquire);
        /* Record ACTUAL ownership before examining even an invalid status/ref.
         * There is no retry acquire after any acquired=true outcome. */
        if (c->reply.acquire.acquired) {
            c->actual_owned_raw = c->reply.acquire.actual;
            c->release_token = c->reply.acquire.release_token; c->raw_owned = true;
        }
        if (status == EITS_ROI_IO_WAIT && !c->raw_owned) {
            if (c->acquire_attempts == EITS_ROI_ACQUIRE_LIMIT)
                return terminal(c, EITS_ROI_READER_FAULT, EITS_ERR_STATE, EITS_ROI_DETAIL_ACQUIRE_LIMIT, out);
            return disposition(out, EITS_OK, EITS_ROI_DETAIL_NONE, c->state, true);
        }
        if (status != EITS_ROI_IO_OK || !c->raw_owned)
            return terminal(c, EITS_ROI_READER_FAULT, EITS_ERR_STATE, EITS_ROI_DETAIL_READER_STATUS, out);
        if (!raw_equal(&c->actual_owned_raw, &c->candidate.raw))
            return terminal(c, EITS_ROI_READER_FAULT, EITS_ERR_IDENTITY,
                            EITS_ROI_DETAIL_IDENTITY_GENERATION, out);
        c->state = EITS_ROI_STATE_READING;
        return disposition(out, EITS_OK, EITS_ROI_DETAIL_NONE, c->state, false);
    }
    if (!c->raw_owned || c->read_attempts >= EITS_ROI_READ_LIMIT)
        return terminal(c, EITS_ROI_READER_FAULT, EITS_ERR_STATE, EITS_ROI_DETAIL_READ_ATTEMPT_LIMIT, out);
    ordinal = c->candidate.raw.head == EITS_ROI_HEAD_HELMET ? 0u :
        (uint16_t)((uint16_t)c->plane * EITS_ROI_OCR_STEPS);
    count = c->candidate.raw.head == EITS_ROI_HEAD_HELMET ? 3u : EITS_ROI_OCR_STEPS;
    ++c->read_attempts;
    clear_bytes(&c->reply.read, sizeof(c->reply.read));
    status = c->reader.read(c->reader.context, &c->candidate.raw, c->release_token,
                           ordinal, count, &c->reply.read);
    if (status == EITS_ROI_IO_WAIT) {
        if (c->read_attempts == EITS_ROI_READ_LIMIT)
            return terminal(c, EITS_ROI_READER_FAULT, EITS_ERR_STATE, EITS_ROI_DETAIL_READ_ATTEMPT_LIMIT, out);
        return disposition(out, EITS_OK, EITS_ROI_DETAIL_NONE, c->state, true);
    }
    if (status != EITS_ROI_IO_OK)
        return terminal(c, EITS_ROI_READER_FAULT, EITS_ERR_STATE, EITS_ROI_DETAIL_READER_STATUS, out);
    if (!raw_equal(&c->reply.read.actual, &c->candidate.raw))
        return terminal(c, EITS_ROI_READER_FAULT, EITS_ERR_IDENTITY,
                        EITS_ROI_DETAIL_IDENTITY_GENERATION, out);
    if (c->reply.read.logical_ordinal != ordinal || c->reply.read.word_count != count)
        return terminal(c, EITS_ROI_READER_FAULT, EITS_ERR_RANGE,
                        EITS_ROI_DETAIL_READ_COUNT_ORDER, out);
    if (!c->reply.read.producer_write_complete || !c->reply.read.immutable_cpu_visible)
        return terminal(c, EITS_ROI_READER_FAULT, EITS_ERR_STATE, EITS_ROI_DETAIL_VISIBILITY, out);
    if (c->candidate.raw.head == EITS_ROI_HEAD_HELMET) {
        if (!decode_helmet(c))
            return terminal(c, EITS_ROI_READER_FAULT, EITS_ERR_RANGE, EITS_ROI_DETAIL_OVERFLOW, out);
    } else {
        rank_ocr_plane(c); ++c->plane;
        if (c->plane < EITS_ROI_OCR_CLASSES)
            return disposition(out, EITS_OK, EITS_ROI_DETAIL_NONE, c->state, false);
        if (!decode_ocr(c))
            return terminal(c, EITS_ROI_READER_FAULT, EITS_ERR_RANGE, EITS_ROI_DETAIL_OVERFLOW, out);
    }
    c->candidate.flags |= EITS_ROI_FLAG_ALL_READ;
    c->candidate.read_complete_monotonic_us = now; /* Diagnostic entry time. */
    c->state = EITS_ROI_STATE_READY_TO_COMMIT;
    return disposition(out, EITS_OK, EITS_ROI_DETAIL_NONE, c->state, false);
}

EitsError eits_roi_commit(EitsRoiHandle *h, const EitsIdentity *expected,
    uint64_t now, EitsRoiDisposition *out) {
    EitsRoiContext *c;
    EitsError error = expected_argument(h, expected, out);
    if (error != EITS_OK) return error;
    c = h->context;
    error = active_identity(c, expected, out);
    if (error != EITS_OK) return error;
    if (c->state != EITS_ROI_STATE_READY_TO_COMMIT)
        return disposition(out, EITS_ERR_STATE, EITS_ROI_DETAIL_JOB_STATE, c->state, false);
    error = active_metadata(h, out);
    if (error == EITS_OK) error = accept_clock(c, now, out);
    if (error != EITS_OK) return error;
    c->candidate.commit_monotonic_us = now;
    if (now > c->candidate.job.deadline_us)
        return terminal(c, EITS_ROI_LATE, EITS_ERR_DEADLINE, EITS_ROI_DETAIL_DEADLINE, out);
    return terminal(c, EITS_ROI_DECODED_CANDIDATE, EITS_OK, EITS_ROI_DETAIL_NONE, out);
}

EitsError eits_roi_abort(EitsRoiHandle *h, const EitsIdentity *expected,
    uint64_t now, EitsRoiDetail detail, EitsRoiDisposition *out) {
    EitsRoiContext *c;
    EitsError error = expected_argument(h, expected, out);
    if (error != EITS_OK) return error;
    c = h->context;
    error = active_identity(c, expected, out);
    if (error != EITS_OK) return error;
    if (c->state != EITS_ROI_STATE_ACQUIRING && c->state != EITS_ROI_STATE_READING &&
        c->state != EITS_ROI_STATE_READY_TO_COMMIT)
        return disposition(out, EITS_ERR_STATE, EITS_ROI_DETAIL_JOB_STATE, c->state, false);
    if ((unsigned)detail > (unsigned)EITS_ROI_DETAIL_ALIAS)
        return disposition(out, EITS_ERR_RANGE, EITS_ROI_DETAIL_ABORT_REQUEST, c->state, false);
    error = active_metadata(h, out);
    if (error == EITS_OK) error = accept_clock(c, now, out);
    if (error != EITS_OK) return error;
    return terminal(c, EITS_ROI_ABORTED, EITS_OK,
                    detail == EITS_ROI_DETAIL_NONE ? EITS_ROI_DETAIL_ABORT_REQUEST : detail, out);
}

EitsError eits_roi_peek_terminal(EitsRoiHandle *h, const EitsIdentity *expected,
    const EitsRoiCandidate **candidate, EitsRoiDisposition *out) {
    RoiSpan borrow, id, output, active;
    EitsRoiContext *c;
    EitsError error;
    /* Both writable intervals and their prospective input aliases precede
     * expected_argument, which may publish an invalid-identity disposition. */
    if (!output_preflight(h, out, &output) ||
        !external_object(h, candidate, sizeof(*candidate), _Alignof(const EitsRoiCandidate *), &borrow) ||
        !output_disjoint(output, candidate, sizeof(*candidate)) ||
        !output_disjoint(output, expected, sizeof(*expected)) ||
        !output_disjoint(borrow, expected, sizeof(*expected))) return EITS_ERR_RANGE;
    c = h->context;
    if (h->binding_state == EITS_ROI_STATE_IDLE) {
        if ((c->scheduler != NULL || c->state != EITS_ROI_STATE_IDLE) &&
            (!object_span(c->scheduler, sizeof(EitsScheduler), _Alignof(EitsScheduler), &active) ||
             overlap(borrow, active))) return EITS_ERR_RANGE;
        if (c->state != EITS_ROI_STATE_IDLE &&
            (!object_span(c->evidence_store, sizeof(EitsEvidenceStore),
                          _Alignof(EitsEvidenceStore), &active) || overlap(borrow, active)))
            return EITS_ERR_RANGE;
    }
    error = expected_argument(h, expected, out);
    if (error != EITS_OK) return error;
    if (!external_object(h, expected, sizeof(*expected), _Alignof(EitsIdentity), &id))
        return disposition(out, EITS_ERR_RANGE, EITS_ROI_DETAIL_ALIAS, c->state, false);
    error = active_identity(c, expected, out);
    if (error != EITS_OK) return error;
    if (c->state != EITS_ROI_STATE_TERMINAL)
        return disposition(out, EITS_ERR_STATE, EITS_ROI_DETAIL_JOB_STATE, c->state, false);
    *candidate = &c->candidate;
    return disposition(out, EITS_OK, c->candidate.detail, c->state, false);
}

EitsError eits_roi_completion_ack(EitsRoiHandle *h, const EitsIdentity *expected,
    EitsRoiDisposition *out) {
    RoiSpan evidence, output, id;
    EitsRoiContext *c;
    EitsRoiIoStatus status;
    EitsError error = expected_argument(h, expected, out);
    if (error != EITS_OK) return error;
    c = h->context;
    /* ACK tombstone remains available while a later job is active and through
     * epoch reset. No callback or clock operation for this exact retry. */
    if (c->have_completed && eits_identity_equal(expected, &c->last_completed))
        return disposition(out, EITS_OK, EITS_ROI_DETAIL_NONE, c->state, false);
    if (!eits_identity_equal(expected, &c->candidate.job.identity))
        return disposition(out, EITS_ERR_STALE, EITS_ROI_DETAIL_IDENTITY_GENERATION, c->state, false);
    if (c->state != EITS_ROI_STATE_TERMINAL && c->state != EITS_ROI_STATE_RELEASING)
        return disposition(out, EITS_ERR_STATE, EITS_ROI_DETAIL_JOB_STATE, c->state, false);
    if (!external_object(h, c->evidence_store, sizeof(*c->evidence_store),
                         _Alignof(EitsEvidenceStore), &evidence) ||
        !external_object(h, out, sizeof(*out), _Alignof(EitsRoiDisposition), &output) ||
        !external_object(h, expected, sizeof(*expected), _Alignof(EitsIdentity), &id) ||
        overlap(evidence, output) || overlap(evidence, id))
        return disposition(out, EITS_ERR_RANGE, EITS_ROI_DETAIL_ALIAS, c->state, false);
    c->state = EITS_ROI_STATE_RELEASING;
    if (c->raw_owned) {
        status = c->reader.release(c->reader.context, &c->actual_owned_raw, c->release_token);
        if (status != EITS_ROI_IO_OK)
            return disposition(out, status == EITS_ROI_IO_WAIT ? EITS_OK : EITS_ERR_STATE,
                EITS_ROI_DETAIL_RELEASE_PENDING, c->state, status == EITS_ROI_IO_WAIT);
        c->raw_owned = false;
    }
    if (c->evidence_owned) {
        error = eits_evidence_release(c->evidence_store, c->candidate.job.evidence);
        if (error != EITS_OK)
            return disposition(out, error, EITS_ROI_DETAIL_RELEASE_PENDING, c->state, false);
        c->evidence_owned = false;
    }
    c->last_completed = c->candidate.job.identity; c->have_completed = true;
    c->state = EITS_ROI_STATE_IDLE;
    return disposition(out, EITS_OK, EITS_ROI_DETAIL_NONE, c->state, false);
}

EitsError eits_roi_epoch_reset(EitsRoiHandle *h, uint32_t epoch,
    uint64_t now, EitsRoiDisposition *out) {
    EitsRoiContext *c;
    EitsError error = access(h, out);
    if (error != EITS_OK) return error;
    c = h->context;
    if (c->state != EITS_ROI_STATE_IDLE || c->raw_owned || c->evidence_owned)
        return disposition(out, EITS_ERR_STATE, EITS_ROI_DETAIL_JOB_STATE, c->state, false);
    if (epoch <= c->epoch)
        return disposition(out, EITS_ERR_IDENTITY, EITS_ROI_DETAIL_IDENTITY_GENERATION, c->state, false);
    if (now < c->last_clock_us)
        return disposition(out, EITS_ERR_TIME, EITS_ROI_DETAIL_TIME_REVERSAL, c->state, false);
    /* Package/profile, global job highwater and exact ACK tombstone persist.
     * This changes no scheduler, event, frame, tracker or raw producer state. */
    c->epoch = epoch; c->last_clock_us = now;
    return disposition(out, EITS_OK, EITS_ROI_DETAIL_NONE, c->state, false);
}

EitsError eits_roi_unletterbox_edge_q8(const EitsRoiEdgeTransform *t,
    int32_t coordinate, EitsRoiAxis axis, EitsRoiEdgeRounding rounding, int32_t *source) {
    RoiSpan transform, output;
    const EitsRoiInverseAxis *inverse;
    int64_t minimum, maximum, mapped;
    uint16_t extent;
    if (!object_span(t, sizeof(*t), _Alignof(EitsRoiEdgeTransform), &transform) ||
        !object_span(source, sizeof(*source), _Alignof(int32_t), &output) || overlap(transform, output))
        return EITS_ERR_RANGE;
    if ((axis != EITS_ROI_AXIS_X && axis != EITS_ROI_AXIS_Y) ||
        (rounding != EITS_ROI_EDGE_MIN_FLOOR && rounding != EITS_ROI_EDGE_MAX_CEIL) ||
        !transform_valid(t)) return EITS_ERR_CONFIG;
    inverse = axis == EITS_ROI_AXIS_X ? &t->x : &t->y;
    minimum = (int64_t)(axis == EITS_ROI_AXIS_X ? t->left : t->top) * 256;
    maximum = minimum + (int64_t)(axis == EITS_ROI_AXIS_X ? t->resized_width : t->resized_height) * 256;
    extent = axis == EITS_ROI_AXIS_X ? t->source_width : t->source_height;
    if ((int64_t)coordinate < minimum || (int64_t)coordinate > maximum) return EITS_ERR_RANGE;
    if (!affine_value(inverse, (int64_t)coordinate - minimum, rounding, &mapped) ||
        mapped < 0 || mapped > (int64_t)extent * 256 || mapped > INT32_MAX) return EITS_ERR_RANGE;
    *source = (int32_t)mapped;
    return EITS_OK;
}
