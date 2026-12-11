#include "eits/runtime.h"
#include <limits.h>

static void zero_bytes(void *destination, size_t count) {
    uint8_t *p = (uint8_t *)destination;
    size_t i;
    for (i = 0; i < count; ++i) p[i] = 0u;
}
static bool bytes_equal(const void *a, const void *b, size_t count) {
    const uint8_t *x = (const uint8_t *)a, *y = (const uint8_t *)b;
    size_t i;
    for (i = 0; i < count; ++i) if (x[i] != y[i]) return false;
    return true;
}
static bool hash_present(const uint8_t *hash) {
    size_t i;
    for (i = 0; i < EITS_SHA256_BYTES; ++i) if (hash[i] != 0u) return true;
    return false;
}
static bool package_valid(const EitsPackageIdentity *p) {
    return p && p->candidate_id != 0u && hash_present(p->graph_sha256) &&
           hash_present(p->numeric_sha256) && hash_present(p->config_sha256);
}
static EitsPredicate predicate(EitsPredicateState state, EitsReason reason) {
    EitsPredicate p; p.state = state; p.reason = reason; return p;
}
static bool add_u64(uint64_t a, uint64_t b, uint64_t *out) {
    if (a > UINT64_MAX - b) return false;
    *out = a + b; return true;
}
static bool window_valid(const EitsTimeWindow *w) { return w && w->first_us <= w->last_us; }
static uint64_t signed_distance(int64_t high, int64_t low) {
    return (uint64_t)high - (uint64_t)low;
}
static bool expand_window(const EitsTimeWindow *w, int64_t *low, int64_t *high) {
    int64_t u;
    if (!window_valid(w)) return false;
    u = (int64_t)w->uncertainty_us;
    if (w->first_us < INT64_MIN + u || w->last_us > INT64_MAX - u) return false;
    *low = w->first_us - u; *high = w->last_us + u; return true;
}

/* Exact floor(a*b/d), using quotient/remainder accumulation instead of __int128.
 * d is 32-bit; intermediate remainders therefore fit uint64_t on RV32. */
static bool mul_div(uint64_t a, uint64_t b, uint32_t d, uint64_t *out, bool *fraction) {
    uint64_t aq, ar, q = 0u, r = 0u;
    int bit;
    if (d == 0u) return false;
    aq = a / d; ar = a % d;
    for (bit = 63; bit >= 0; --bit) {
        uint64_t carry;
        if (q > UINT64_MAX / 2u) return false;
        q *= 2u; r *= 2u;
        carry = r / d; r %= d;
        if (!add_u64(q, carry, &q)) return false;
        if ((b >> (unsigned)bit) & 1u) {
            if (!add_u64(q, aq, &q)) return false;
            r += ar; carry = r / d; r %= d;
            if (!add_u64(q, carry, &q)) return false;
        }
    }
    *out = q; *fraction = r != 0u; return true;
}
EitsError eits_source_time_from_pts(int64_t pts, uint32_t num, uint32_t den,
                                   uint32_t uncertainty_us, EitsTimeProvenance provenance,
                                   EitsSourceTime *out) {
    uint64_t magnitude, result, scale;
    bool fraction;
    if (!out) return EITS_ERR_RANGE;
    zero_bytes(out, sizeof(*out));
    if (num == 0u || den == 0u || (unsigned)provenance > (unsigned)EITS_TIME_CAMERA_OBSERVATION) return EITS_ERR_CONFIG;
    magnitude = pts < 0 ? (uint64_t)(-(pts + 1)) + 1u : (uint64_t)pts;
    scale = (uint64_t)num * UINT64_C(1000000);
    if (!mul_div(magnitude, scale, den, &result, &fraction)) return EITS_ERR_RANGE;
    if (result > (pts < 0 ? UINT64_C(9223372036854775808) : (uint64_t)INT64_MAX)) return EITS_ERR_RANGE;
    if (fraction && uncertainty_us == UINT32_MAX) return EITS_ERR_RANGE;
    out->pts = pts; out->timebase_num = num; out->timebase_den = den;
    out->observation_us = pts < 0 ? (result == UINT64_C(9223372036854775808) ? INT64_MIN : -(int64_t)result) : (int64_t)result;
    out->uncertainty_us = uncertainty_us + (fraction ? 1u : 0u);
    out->provenance = provenance; out->valid = true; return EITS_OK;
}
bool eits_package_equal(const EitsPackageIdentity *a, const EitsPackageIdentity *b) {
    return a && b && a->candidate_id == b->candidate_id &&
           bytes_equal(a->graph_sha256, b->graph_sha256, EITS_SHA256_BYTES) &&
           bytes_equal(a->numeric_sha256, b->numeric_sha256, EITS_SHA256_BYTES) &&
           bytes_equal(a->config_sha256, b->config_sha256, EITS_SHA256_BYTES);
}
bool eits_identity_equal(const EitsIdentity *a, const EitsIdentity *b) {
    return a && b && eits_package_equal(&a->package, &b->package) &&
           a->camera_epoch == b->camera_epoch && a->frame_id == b->frame_id && a->job_id == b->job_id;
}
EitsError eits_next_epoch(uint32_t current, uint32_t *next) {
    if (!next || current == UINT32_MAX) return EITS_ERR_RANGE;
    *next = current + 1u; return EITS_OK;
}
void eits_frame_ledger_init(EitsFrameLedger *l, const EitsPackageIdentity *p, uint32_t epoch) {
    if (!l) return;
    zero_bytes(l, sizeof(*l)); if (p) l->package = *p; l->epoch = epoch;
}
EitsError eits_frame_admit(EitsFrameLedger *l, const EitsIdentity *id,
                           const EitsSourceTime *source, uint64_t eof_us,
                           EitsFrameRecord *record, bool *state_invalidated) {
    bool gap = false, valid_source, bad_eof, first;
    size_t i, free_slot = EITS_MAX_PENDING_FRAMES;
    if (!l || !id || !source || !record || !state_invalidated) return EITS_ERR_RANGE;
    if (!package_valid(&id->package) || !eits_package_equal(&id->package, &l->package) ||
        id->camera_epoch != l->epoch) return EITS_ERR_IDENTITY;
    first = !l->have_previous;
    if (l->have_previous && id->frame_id <= l->last_frame_id) return EITS_ERR_IDENTITY;
    valid_source = source->valid && source->timebase_num != 0u && source->timebase_den != 0u &&
        (unsigned)source->provenance <= (unsigned)EITS_TIME_CAMERA_OBSERVATION;
    bad_eof = l->have_previous && eof_us < l->last_eof_us;
    for (i = 0; i < EITS_MAX_PENDING_FRAMES; ++i) if (!l->pending[i].used && free_slot == EITS_MAX_PENDING_FRAMES) free_slot = i;
    if (l->have_previous) {
        uint64_t missing = id->frame_id - l->last_frame_id - 1u;
        if (!add_u64(l->missing, missing, &l->missing)) return EITS_ERR_RANGE;
        gap = missing != 0u || !valid_source || source->observation_us <= l->last_observation_us || bad_eof;
    } else gap = true;
    gap = gap || !l->temporal_state_valid;
    zero_bytes(record, sizeof(*record)); record->identity = *id; record->source_time = *source;
    record->source_time.valid = valid_source;
    record->eof_monotonic_us = eof_us; record->status = EITS_FRAME_PENDING;
    record->cold_temporal_state = gap; record->reason = !valid_source ? EITS_REASON_TIME_INVALID :
        (first ? EITS_REASON_EPOCH_RESET : (gap ? EITS_REASON_SOURCE_GAP : EITS_REASON_NONE));
    l->last_frame_id = id->frame_id; l->last_observation_us = source->observation_us;
    l->have_previous = true; ++l->admitted; *state_invalidated = gap;
    if (bad_eof) {
        record->status = EITS_FRAME_FAULT; record->reason = EITS_REASON_TIME_BACKWARDS;
        record->commit_monotonic_us = eof_us; ++l->fault; l->temporal_state_valid = false; return EITS_ERR_TIME;
    }
    l->last_eof_us = eof_us;
    if (free_slot == EITS_MAX_PENDING_FRAMES) {
        record->status = EITS_FRAME_FAULT; record->reason = EITS_REASON_QUEUE_FULL;
        record->commit_monotonic_us = eof_us; ++l->fault; l->temporal_state_valid = false; *state_invalidated = true; return EITS_ERR_CAPACITY;
    }
    l->pending[free_slot].used = true; l->pending[free_slot].record = *record;
    return EITS_OK;
}
EitsError eits_frame_finish(EitsFrameLedger *l, EitsFrameRecord *r, uint64_t now,
                            bool measured, EitsReason reason) {
    size_t i;
    if (!l || !r || r->status != EITS_FRAME_PENDING) return EITS_ERR_STATE;
    if (!eits_package_equal(&l->package, &r->identity.package)) return EITS_ERR_IDENTITY;
    for (i = 0; i < EITS_MAX_PENDING_FRAMES; ++i) if (l->pending[i].used && eits_identity_equal(&l->pending[i].record.identity, &r->identity) &&
        l->pending[i].record.eof_monotonic_us == r->eof_monotonic_us) break;
    if (i == EITS_MAX_PENDING_FRAMES) return EITS_ERR_STALE;
    if (l->pending[i].record.source_time.pts != r->source_time.pts || l->pending[i].record.source_time.observation_us != r->source_time.observation_us ||
        l->pending[i].record.source_time.timebase_num != r->source_time.timebase_num || l->pending[i].record.source_time.timebase_den != r->source_time.timebase_den ||
        l->pending[i].record.source_time.valid != r->source_time.valid || l->pending[i].record.source_time.uncertainty_us != r->source_time.uncertainty_us ||
        l->pending[i].record.source_time.provenance != r->source_time.provenance) return EITS_ERR_IDENTITY;
    l->pending[i].used = false;
    r->commit_monotonic_us = now;
    if (now < r->eof_monotonic_us) {
        r->status = EITS_FRAME_FAULT; r->reason = EITS_REASON_TIME_BACKWARDS; ++l->fault; l->temporal_state_valid = false; return EITS_ERR_TIME;
    }
    if (!measured || !r->source_time.valid || reason != EITS_REASON_NONE) {
        r->status = EITS_FRAME_FAULT; r->reason = reason != EITS_REASON_NONE ? reason :
            (!r->source_time.valid ? EITS_REASON_TIME_INVALID : EITS_REASON_INFERENCE_FAULT);
        ++l->fault; l->temporal_state_valid = false; return EITS_OK;
    }
    if (now - r->eof_monotonic_us > UINT64_C(100000)) {
        r->status = EITS_FRAME_LATE; r->reason = EITS_REASON_TIMEOUT; ++l->late; l->temporal_state_valid = false; return EITS_ERR_DEADLINE;
    }
    r->status = EITS_FRAME_MEASURED; ++l->measured; l->temporal_state_valid = true; return EITS_OK;
}
EitsError eits_frame_epoch_reset(EitsFrameLedger *l, uint32_t epoch) {
    size_t i;
    if (!l || epoch <= l->epoch) return EITS_ERR_IDENTITY;
    for (i = 0; i < EITS_MAX_PENDING_FRAMES; ++i) if (l->pending[i].used) return EITS_ERR_STATE;
    l->epoch = epoch; l->have_previous = false; l->temporal_state_valid = false; return EITS_OK;
}

static int64_t cross(int32_t ax, int32_t ay, int32_t bx, int32_t by, int32_t px, int32_t py) {
    return ((int64_t)bx - ax) * ((int64_t)py - ay) - ((int64_t)by - ay) * ((int64_t)px - ax);
}
static uint64_t abs_i64(int64_t v) { return v < 0 ? (uint64_t)(-(v + 1)) + 1u : (uint64_t)v; }
static int8_t point_side(const EitsLineConfig *l, int32_t x, int32_t y) {
    int64_t value = cross(l->ax_q8, l->ay_q8, l->bx_q8, l->by_q8, x, y);
    uint64_t norm = abs_i64((int64_t)l->bx_q8 - l->ax_q8) + abs_i64((int64_t)l->by_q8 - l->ay_q8);
    int64_t band = (int64_t)((uint64_t)l->hysteresis_q8 * norm);
    return value > band ? 1 : (value < -band ? -1 : 0);
}
static bool line_valid(const EitsLineConfig *l) {
    int32_t w, h;
    if (!l || !l->width || !l->height || l->width > EITS_MAX_IMAGE_PIXELS || l->height > EITS_MAX_IMAGE_PIXELS ||
        !l->stable_samples || !l->max_source_gap_us || l->hysteresis_q8 > EITS_MAX_IMAGE_PIXELS * 256u) return false;
    w = (int32_t)l->width * 256; h = (int32_t)l->height * 256;
    return l->ax_q8 >= 0 && l->ax_q8 <= w && l->bx_q8 >= 0 && l->bx_q8 <= w &&
           l->ay_q8 >= 0 && l->ay_q8 <= h && l->by_q8 >= 0 && l->by_q8 <= h &&
           (l->ax_q8 != l->bx_q8 || l->ay_q8 != l->by_q8);
}
EitsError eits_lane_init(EitsLaneCounter *c, uint32_t epoch, const EitsLineConfig *lines, size_t count) {
    size_t i, j;
    if (!c || !lines || !count || count > EITS_MAX_LINES) return EITS_ERR_CONFIG;
    for (i = 0; i < count; ++i) {
        if (!line_valid(&lines[i])) return EITS_ERR_CONFIG;
        for (j = 0; j < i; ++j) if (lines[i].line_id == lines[j].line_id) return EITS_ERR_CONFIG;
    }
    zero_bytes(c, sizeof(*c)); c->epoch = epoch; c->line_count = count;
    for (i = 0; i < count; ++i) c->lines[i] = lines[i];
    return EITS_OK;
}
static bool intersects_segment(const EitsLineConfig *l, const EitsLaneState *s) {
    int64_t a = cross(s->before_x_q8, s->before_y_q8, s->after_x_q8, s->after_y_q8, l->ax_q8, l->ay_q8);
    int64_t b = cross(s->before_x_q8, s->before_y_q8, s->after_x_q8, s->after_y_q8, l->bx_q8, l->by_q8);
    return a == 0 || b == 0 || (a < 0 && b > 0) || (a > 0 && b < 0);
}
static void lane_disarm(EitsLaneState *s) {
    s->armed = false; s->have_previous = false; s->candidate_crossing = false; s->stable_count = 0u;
}
EitsError eits_lane_observe(EitsLaneCounter *c, const EitsLaneObservation *o, EitsLaneResult *out) {
    size_t li, i;
    EitsLaneState *s = NULL, *free_state = NULL;
    const EitsLineConfig *line;
    int8_t side;
    if (!c || !o || !out) return EITS_ERR_RANGE;
    zero_bytes(out, sizeof(*out)); out->predicate = predicate(EITS_PREDICATE_CLEAR, EITS_REASON_NONE);
    out->line_id = o->line_id; out->vehicle_instance_id = o->vehicle_instance_id; out->traversal_id = o->traversal_id;
    if (o->epoch != c->epoch || !o->vehicle_instance_id || !o->traversal_id) return EITS_ERR_IDENTITY;
    for (li = 0; li < c->line_count; ++li) if (c->lines[li].line_id == o->line_id) break;
    if (li == c->line_count) return EITS_ERR_CONFIG;
    line = &c->lines[li]; out->lane_id = line->lane_id;
    for (i = 0; i < EITS_MAX_LANE_STATES; ++i) {
        if (c->states[i].used && c->states[i].vehicle_instance_id == o->vehicle_instance_id && c->states[i].line_id == o->line_id) s = &c->states[i];
        if (!c->states[i].used && !free_state) free_state = &c->states[i];
    }
    if (!s) {
        if (!free_state) { out->predicate = predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_QUEUE_FULL); ++c->totals[li].unknown; return EITS_ERR_CAPACITY; }
        s = free_state; zero_bytes(s, sizeof(*s)); s->used = true;
        s->vehicle_instance_id = o->vehicle_instance_id; s->line_id = o->line_id;
    }
    if (o->traversal_id < s->last_seen_traversal_id) {
        lane_disarm(s); out->predicate = predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_ASSOCIATION_UNKNOWN);
        ++c->totals[li].unknown; return EITS_ERR_STALE;
    }
    s->last_seen_traversal_id = o->traversal_id;
    if (!o->association_valid || !o->lane_valid || !o->source_time.valid || !o->source_continuous) {
        EitsReason reason = !o->association_valid ? EITS_REASON_ASSOCIATION_UNKNOWN : (!o->lane_valid ? EITS_REASON_LANE_UNKNOWN :
            (!o->source_time.valid ? EITS_REASON_TIME_INVALID : EITS_REASON_SOURCE_GAP));
        lane_disarm(s); out->predicate = predicate(EITS_PREDICATE_UNKNOWN, reason); ++c->totals[li].unknown; return EITS_OK;
    }
    if (o->x_q8 < 0 || o->y_q8 < 0 || o->x_q8 > (int32_t)line->width * 256 || o->y_q8 > (int32_t)line->height * 256) {
        lane_disarm(s); out->predicate = predicate(EITS_PREDICATE_INVALID, EITS_REASON_BAD_INPUT); return EITS_ERR_RANGE;
    }
    if (s->have_previous && (o->source_time.observation_us <= s->last_us ||
        signed_distance(o->source_time.observation_us, s->last_us) > line->max_source_gap_us)) {
        lane_disarm(s); out->predicate = predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_SOURCE_GAP);
        ++c->totals[li].unknown; s->last_us = o->source_time.observation_us; return EITS_OK;
    }
    s->have_previous = true; s->last_us = o->source_time.observation_us;
    side = point_side(line, o->x_q8, o->y_q8);
    if (side == 0) { s->stable_count = 0u; s->candidate_crossing = false; return EITS_OK; }
    if (!s->armed) {
        if (s->candidate_side != side) { s->candidate_side = side; s->stable_count = 1u; }
        else if (s->stable_count < line->stable_samples) ++s->stable_count;
        if (s->stable_count >= line->stable_samples) {
            s->armed = true; s->arm_side = side; s->stable_count = 0u;
            s->before_x_q8 = o->x_q8; s->before_y_q8 = o->y_q8; s->before_us = o->source_time.observation_us;
            s->crossing_uncertainty_us = o->source_time.uncertainty_us; s->traversal_id = o->traversal_id;
        }
        return EITS_OK;
    }
    if (side == s->arm_side) {
        s->before_x_q8 = o->x_q8; s->before_y_q8 = o->y_q8; s->before_us = o->source_time.observation_us;
        s->crossing_uncertainty_us = o->source_time.uncertainty_us;
        s->candidate_crossing = false; s->stable_count = 0u; s->traversal_id = o->traversal_id; return EITS_OK;
    }
    if (!s->candidate_crossing || s->candidate_side != side) {
        s->candidate_crossing = true; s->candidate_side = side; s->stable_count = 1u;
        s->after_x_q8 = o->x_q8; s->after_y_q8 = o->y_q8; s->after_us = o->source_time.observation_us;
        if (o->source_time.uncertainty_us > s->crossing_uncertainty_us) s->crossing_uncertainty_us = o->source_time.uncertainty_us;
    } else if (s->stable_count < line->stable_samples) ++s->stable_count;
    if (s->stable_count < line->stable_samples) return EITS_OK;
    if (s->traversal_id != o->traversal_id) {
        out->predicate = predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_ASSOCIATION_UNKNOWN); ++c->totals[li].unknown;
    } else if (intersects_segment(line, s)) {
        if (s->have_counted && s->counted_traversal_id == o->traversal_id) ++c->totals[li].duplicate;
        else {
            out->counted = true; out->forward = (s->arm_side < side) == line->forward_negative_to_positive;
            out->crossing.first_us = s->before_us; out->crossing.last_us = s->after_us;
            out->crossing.uncertainty_us = s->crossing_uncertainty_us;
            if (out->forward) { ++c->totals[li].forward_epoch; ++c->totals[li].forward_lifetime; }
            else { ++c->totals[li].reverse_epoch; ++c->totals[li].reverse_lifetime; }
            s->have_counted = true; s->counted_traversal_id = o->traversal_id;
        }
    }
    s->arm_side = side; s->before_x_q8 = o->x_q8; s->before_y_q8 = o->y_q8;
    s->before_us = o->source_time.observation_us; s->stable_count = 0u; s->candidate_crossing = false;
    s->traversal_id = o->traversal_id; return EITS_OK;
}
EitsError eits_lane_epoch_reset(EitsLaneCounter *c, uint32_t epoch) {
    size_t i;
    if (!c || epoch <= c->epoch) return EITS_ERR_IDENTITY;
    c->epoch = epoch; zero_bytes(c->states, sizeof(c->states));
    for (i = 0; i < c->line_count; ++i) { c->totals[i].forward_epoch = 0u; c->totals[i].reverse_epoch = 0u; }
    return EITS_OK;
}
EitsError eits_lane_retire(EitsLaneCounter *c, uint64_t vehicle_id) {
    size_t i; bool found = false;
    if (!c || !vehicle_id) return EITS_ERR_RANGE;
    for (i = 0; i < EITS_MAX_LANE_STATES; ++i) if (c->states[i].used && c->states[i].vehicle_instance_id == vehicle_id) {
        zero_bytes(&c->states[i], sizeof(c->states[i])); found = true;
    }
    return found ? EITS_OK : EITS_ERR_STALE;
}

EitsPredicate eits_red_light_predicate(const EitsTimeWindow *w, uint16_t movement,
                                      bool association, const EitsSignalRecord *s) {
    int64_t low, high, valid_low, valid_high, uncertainty;
    if (!association) return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_ASSOCIATION_UNKNOWN);
    if (!expand_window(w, &low, &high)) return predicate(EITS_PREDICATE_INVALID, EITS_REASON_TIME_INVALID);
    if (!s || !s->source_id || !s->sequence || !s->road_authoritative || !s->clock_valid ||
        s->movement_id != movement || s->stage < EITS_SIGNAL_ACKNOWLEDGED || s->stage > EITS_SIGNAL_OBSERVED)
        return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_SIGNAL_MISSING);
    if (s->conflict) return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_SIGNAL_CONFLICT);
    if (!window_valid(&s->valid_window) || (unsigned)s->state >= (unsigned)EITS_SIGNAL_UNKNOWN)
        return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_SIGNAL_UNCERTAIN);
    uncertainty = (int64_t)s->valid_window.uncertainty_us;
    if (s->valid_window.first_us > INT64_MAX - uncertainty || s->valid_window.last_us < INT64_MIN + uncertainty)
        return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_SIGNAL_UNCERTAIN);
    valid_low = s->valid_window.first_us + uncertainty; valid_high = s->valid_window.last_us - uncertainty;
    if (valid_low > valid_high || low < valid_low || high > valid_high)
        return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_SIGNAL_UNCERTAIN);
    return predicate(s->state == EITS_SIGNAL_RED ? EITS_PREDICATE_ASSERTED : EITS_PREDICATE_CLEAR, EITS_REASON_NONE);
}
EitsPredicate eits_speed_predicate(const EitsSpeedMeasurement *s, uint32_t epoch, bool approved) {
    if (!s || !s->metric_valid || !s->calibration_id || !s->reference_id || s->camera_epoch != epoch)
        return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_CALIBRATION_MISSING);
    if (!s->source_time_valid || !window_valid(&s->measurement_window) || s->measurement_window.first_us == s->measurement_window.last_us)
        return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_TIME_INVALID);
    if (!s->association_valid) return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_ASSOCIATION_UNKNOWN);
    if (!approved || !s->limit_milli_kmh) return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_CONFIG_PENDING);
    if (s->lower_milli_kmh > s->upper_milli_kmh) return predicate(EITS_PREDICATE_INVALID, EITS_REASON_BAD_INPUT);
    if (s->lower_milli_kmh > s->limit_milli_kmh) return predicate(EITS_PREDICATE_ASSERTED, EITS_REASON_NONE);
    if (s->upper_milli_kmh <= s->limit_milli_kmh) return predicate(EITS_PREDICATE_CLEAR, EITS_REASON_NONE);
    return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_SPEED_UNCERTAIN);
}
EitsPredicate eits_wrong_way_predicate(const EitsWrongWayMeasurement *m) {
    uint64_t duration, uncertainty;
    if (!m || !m->lane_direction_valid) return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_LANE_UNKNOWN);
    if (!m->association_valid) return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_ASSOCIATION_UNKNOWN);
    if (!m->source_continuous || !window_valid(&m->window)) return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_SOURCE_GAP);
    if (!m->minimum_duration_us || !m->parameters_approved) return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_CONFIG_PENDING);
    duration = signed_distance(m->window.last_us, m->window.first_us);
    if (duration <= 2u * (uint64_t)m->window.uncertainty_us) return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_TIME_INVALID);
    duration -= 2u * (uint64_t)m->window.uncertainty_us;
    uncertainty = (uint64_t)m->position_uncertainty_q8 * 3u;
    if (m->exempt_maneuver) return predicate(EITS_PREDICATE_CLEAR, EITS_REASON_NONE);
    if (duration < m->minimum_duration_us || abs_i64(m->signed_progress_q8) <= uncertainty)
        return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_ASSOCIATION_UNKNOWN);
    return predicate(m->signed_progress_q8 < 0 ? EITS_PREDICATE_ASSERTED : EITS_PREDICATE_CLEAR, EITS_REASON_NONE);
}
EitsPredicate eits_helmet_predicate(const EitsHelmetMeasurement *m) {
    if (!m || !m->vehicle_instance_id || !m->rider_id || !m->parent_association_valid || !m->motorcycle_parent)
        return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_ASSOCIATION_UNKNOWN);
    if (!m->head_localized || !m->readable || m->classification == EITS_HELMET_UNVERIFIABLE)
        return predicate(EITS_PREDICATE_UNKNOWN, EITS_REASON_UNREADABLE);
    if ((unsigned)m->classification > (unsigned)EITS_HELMET_UNVERIFIABLE)
        return predicate(EITS_PREDICATE_INVALID, EITS_REASON_BAD_INPUT);
    return predicate(m->classification == EITS_HELMET_ABSENT ? EITS_PREDICATE_ASSERTED : EITS_PREDICATE_CLEAR, EITS_REASON_NONE);
}

void eits_controller_candidate_config(EitsControllerConfig *c) {
    if (!c) return;
    zero_bytes(c, sizeof(*c)); c->min_green_us = UINT64_C(10000000); c->max_green_us = UINT64_C(30000000);
    c->fixed_green_us = UINT64_C(10000000); c->yellow_us = UINT64_C(3000000); c->all_red_us = UINT64_C(1000000);
    c->ack_timeout_us = UINT64_C(200000); c->stale_us = UINT64_C(300000); c->max_tick_us = UINT64_C(100000);
    c->fairness_us = UINT64_C(40000000); c->config_epoch = 1u; c->parameters_approved = true;
}
EitsError eits_controller_config_validate(const EitsControllerConfig *c) {
    uint64_t guard, minimum_bound;
    const uint64_t cap = UINT64_C(86400000000);
    if (!c || !c->config_epoch || !c->min_green_us || !c->max_green_us || !c->fixed_green_us || !c->yellow_us ||
        !c->all_red_us || !c->ack_timeout_us || !c->stale_us || !c->max_tick_us || !c->fairness_us) return EITS_ERR_CONFIG;
    if (c->min_green_us > cap || c->max_green_us > cap || c->fixed_green_us > cap || c->yellow_us > cap ||
        c->all_red_us > cap || c->ack_timeout_us > cap || c->stale_us > cap || c->max_tick_us > cap || c->fairness_us > cap)
        return EITS_ERR_CONFIG;
    guard = c->yellow_us + c->all_red_us + 3u * c->ack_timeout_us + 3u * c->max_tick_us;
    /* Demand may start during the preceding yellow/all-red, before the other
     * phase's minimum green. Cover both clearance intervals, not just one. */
    minimum_bound = c->min_green_us + 2u * guard;
    if (c->max_green_us < c->min_green_us + 2u * c->ack_timeout_us + c->max_tick_us ||
        c->fixed_green_us < c->min_green_us || c->fixed_green_us > c->max_green_us - c->ack_timeout_us - c->max_tick_us ||
        c->fairness_us < minimum_bound) return EITS_ERR_CONFIG;
    return EITS_OK;
}
static void controller_output(const EitsController *c, bool issued, EitsControllerOutput *o) {
    if (!o) return;
    zero_bytes(o, sizeof(*o)); o->command_issued = issued; o->command = c->command;
    o->pending_ack = c->pending_ack; o->applied_known = c->applied_known; o->applied_mode = c->applied_mode;
    o->fault_latched = c->fault_latched; o->adaptive = c->adaptive;
    o->reason = c->fault_latched ? c->fault_reason : (c->adaptive ? EITS_REASON_NONE : EITS_REASON_PERCEPTION_STALE);
}
static bool controller_issue(EitsController *c, EitsLampMode mode, uint64_t now) {
    if (c->next_sequence == UINT64_MAX) {
        c->fault_latched = true; c->fault_reason = EITS_REASON_BAD_INPUT; c->applied_known = false;
        return false;
    }
    c->command.sequence = ++c->next_sequence; c->command.issued_us = now;
    c->command.mode = mode; c->command.config_epoch = c->config.config_epoch; c->pending_ack = true; return true;
}
static bool controller_fault(EitsController *c, EitsReason reason, uint64_t now) {
    bool issued = false;
    if (!c->fault_latched) ++c->fault_count;
    c->fault_latched = true; c->fault_reason = reason; c->adaptive = false; c->applied_known = false;
    if (!(c->pending_ack && c->command.mode == EITS_LAMP_ALL_RED)) issued = controller_issue(c, EITS_LAMP_ALL_RED, now);
    return issued;
}
EitsError eits_controller_init(EitsController *c, const EitsControllerConfig *config,
                               uint64_t now, EitsControllerOutput *o) {
    if (!c || !o || eits_controller_config_validate(config) != EITS_OK) return EITS_ERR_CONFIG;
    zero_bytes(c, sizeof(*c)); c->config = *config; c->last_call_us = now; c->last_step_us = now; c->initialized = true;
    controller_output(c, controller_issue(c, EITS_LAMP_ALL_RED, now), o); return EITS_OK;
}
EitsError eits_controller_reset(EitsController *c, uint64_t now, EitsControllerOutput *o) {
    bool issued;
    if (!c || !c->initialized || !o) return EITS_ERR_STATE;
    if (now < c->last_call_us) {
        issued = controller_fault(c, EITS_REASON_TIME_BACKWARDS, c->last_call_us); controller_output(c, issued, o); return EITS_ERR_TIME;
    }
    c->fault_latched = false; c->fault_reason = EITS_REASON_NONE; c->applied_known = false; c->pending_ack = false;
    c->override_mode = EITS_OVERRIDE_NONE; c->last_call_us = now; c->last_step_us = now; c->next_phase = 0u; c->adaptive = false;
    c->pending_demand[0] = false; c->pending_demand[1] = false;
    issued = controller_issue(c, EITS_LAMP_ALL_RED, now); controller_output(c, issued, o);
    return issued ? EITS_OK : EITS_ERR_RANGE;
}
EitsError eits_controller_ack(EitsController *c, const EitsLampAck *ack, uint64_t now, EitsControllerOutput *o) {
    bool issued = false;
    if (!c || !ack || !o || !c->initialized) return EITS_ERR_STATE;
    if (now < c->last_call_us) {
        issued = controller_fault(c, EITS_REASON_TIME_BACKWARDS, c->last_call_us); controller_output(c, issued, o); return EITS_ERR_TIME;
    }
    /* ACK receipt is a controller clock observation, including stale/malformed
     * ACKs. Advance before any error branch can issue a command at now. This
     * also orders subsequent elapsed-time arithmetic after applied_since_us. */
    c->last_call_us = now;
    if (!c->pending_ack || ack->sequence < c->command.sequence) { controller_output(c, false, o); return EITS_ERR_STALE; }
    if (ack->sequence != c->command.sequence || ack->mode != c->command.mode || ack->config_epoch != c->config.config_epoch ||
        !ack->applied || ack->received_us < c->command.issued_us || ack->received_us > now) {
        issued = controller_fault(c, EITS_REASON_ACK_MISMATCH, now); controller_output(c, issued, o); return EITS_ERR_IDENTITY;
    }
    if (now - c->command.issued_us > c->config.ack_timeout_us && !(c->fault_latched && ack->mode == EITS_LAMP_ALL_RED)) {
        issued = controller_fault(c, EITS_REASON_ACK_TIMEOUT, now); controller_output(c, issued, o); return EITS_ERR_DEADLINE;
    }
    c->applied_mode = ack->mode; c->applied_known = true; c->pending_ack = false;
    /* Clearance starts at receipt of an applied acknowledgement: conservative
     * if delivery was delayed. No remote timestamp is trusted for shortening. */
    c->applied_since_us = now;
    c->applied_command_issued_us = c->command.issued_us;
    if (ack->mode == EITS_LAMP_GREEN_0) c->pending_demand[0] = false;
    if (ack->mode == EITS_LAMP_GREEN_1) c->pending_demand[1] = false;
    controller_output(c, false, o); return EITS_OK;
}
EitsError eits_controller_override(EitsController *c, EitsOverride mode) {
    if (!c || !c->initialized) return EITS_ERR_STATE;
    if ((unsigned)mode > (unsigned)EITS_OVERRIDE_ALL_RED) return EITS_ERR_CONFIG;
    c->override_mode = mode; return EITS_OK;
}
static uint8_t green_phase(EitsLampMode mode) { return mode == EITS_LAMP_GREEN_1 ? 1u : 0u; }
static EitsLampMode green_mode(uint8_t phase) { return phase == 0u ? EITS_LAMP_GREEN_0 : EITS_LAMP_GREEN_1; }
static EitsLampMode yellow_mode(uint8_t phase) { return phase == 0u ? EITS_LAMP_YELLOW_0 : EITS_LAMP_YELLOW_1; }
EitsError eits_controller_step(EitsController *c, uint64_t now, const EitsDemand *d, EitsControllerOutput *o) {
    bool fresh, issued = false;
    uint64_t elapsed, guard;
    size_t i;
    if (!c || !c->initialized || !o) return EITS_ERR_STATE;
    if (now < c->last_call_us) {
        issued = controller_fault(c, EITS_REASON_TIME_BACKWARDS, c->last_call_us); controller_output(c, issued, o); return EITS_ERR_TIME;
    }
    if (now - c->last_step_us > c->config.max_tick_us) {
        issued = controller_fault(c, EITS_REASON_TICK_GAP, now);
        c->last_call_us = now; c->last_step_us = now; controller_output(c, issued, o); return EITS_ERR_DEADLINE;
    }
    c->last_call_us = now; c->last_step_us = now;
    if (c->pending_ack && now - c->command.issued_us > c->config.ack_timeout_us) {
        issued = controller_fault(c, EITS_REASON_ACK_TIMEOUT, now); controller_output(c, issued, o); return EITS_ERR_DEADLINE;
    }
    fresh = d && d->valid && d->epoch == c->config.config_epoch && d->measured_us <= now && now - d->measured_us <= c->config.stale_us;
    c->adaptive = fresh;
    if (!fresh) ++c->stale_ticks;
    if (fresh) for (i = 0; i < 2u; ++i) {
        bool served = c->applied_known && c->applied_mode == green_mode((uint8_t)i);
        if (d->waiting[i] && !served) {
            if (!c->pending_demand[i]) { c->pending_demand[i] = true; c->waiting_since_us[i] = now; }
        } else c->pending_demand[i] = false;
    }
    for (i = 0; i < 2u; ++i) if (c->pending_demand[i] && now - c->waiting_since_us[i] >= c->config.fairness_us) {
        issued = controller_fault(c, EITS_REASON_FAIRNESS, now); controller_output(c, issued, o); return EITS_ERR_DEADLINE;
    }
    if (c->fault_latched || c->pending_ack || !c->applied_known) { controller_output(c, false, o); return EITS_OK; }
    elapsed = now - c->applied_since_us;
    guard = c->config.yellow_us + c->config.all_red_us + 3u * c->config.ack_timeout_us + 3u * c->config.max_tick_us;
    if (c->applied_mode == EITS_LAMP_GREEN_0 || c->applied_mode == EITS_LAMP_GREEN_1) {
        uint8_t phase = green_phase(c->applied_mode), other = (uint8_t)(1u - phase);
        bool urgent = c->pending_demand[other] && now - c->waiting_since_us[other] >= c->config.fairness_us - guard;
        bool override_change = c->override_mode == EITS_OVERRIDE_ALL_RED ||
            (c->override_mode == EITS_OVERRIDE_PHASE_0 && phase != 0u) ||
            (c->override_mode == EITS_OVERRIDE_PHASE_1 && phase != 1u);
        bool adaptive_yield = fresh && c->pending_demand[other] && d->waiting[phase] == 0u;
        bool fixed_yield = !fresh && elapsed >= c->config.fixed_green_us;
        /* Green could have applied before its ACK arrived. Bound its maximum
         * from the issued command, while bounding minimum from ACK receipt. */
        bool maximum_due = now - c->applied_command_issued_us >= c->config.max_green_us - c->config.ack_timeout_us - c->config.max_tick_us;
        if (elapsed >= c->config.min_green_us && (urgent || override_change || adaptive_yield || fixed_yield || maximum_due)) {
            c->next_phase = other; issued = controller_issue(c, yellow_mode(phase), now);
        }
    } else if (c->applied_mode == EITS_LAMP_YELLOW_0 || c->applied_mode == EITS_LAMP_YELLOW_1) {
        if (elapsed >= c->config.yellow_us) issued = controller_issue(c, EITS_LAMP_ALL_RED, now);
    } else if (c->applied_mode == EITS_LAMP_ALL_RED && elapsed >= c->config.all_red_us) {
        if (c->override_mode != EITS_OVERRIDE_ALL_RED) {
            uint8_t phase = c->next_phase;
            /* A pending demand outranks a manual phase request. Select oldest
             * demand deterministically; equal-age ties alternate. */
            if (c->pending_demand[0] && c->pending_demand[1]) {
                if (c->waiting_since_us[0] < c->waiting_since_us[1]) phase = 0u;
                if (c->waiting_since_us[1] < c->waiting_since_us[0]) phase = 1u;
            } else if (c->pending_demand[0]) phase = 0u;
            else if (c->pending_demand[1]) phase = 1u;
            else if (c->override_mode == EITS_OVERRIDE_PHASE_0) phase = 0u;
            else if (c->override_mode == EITS_OVERRIDE_PHASE_1) phase = 1u;
            issued = controller_issue(c, green_mode(phase), now);
        }
    } else if (c->applied_mode != EITS_LAMP_ALL_RED) {
        issued = controller_fault(c, EITS_REASON_BAD_INPUT, now); controller_output(c, issued, o); return EITS_ERR_STATE;
    }
    controller_output(c, issued, o);
    if (c->override_mode == EITS_OVERRIDE_ALL_RED && !c->fault_latched) o->reason = EITS_REASON_MANUAL_STOP;
    return EITS_OK;
}

void eits_evidence_init(EitsEvidenceStore *s) { if (s) zero_bytes(s, sizeof(*s)); }
static bool evidence_ref_equal(const EitsEvidenceRef *a, const EitsEvidenceRef *b) {
    return a->camera_epoch == b->camera_epoch && a->frame_id == b->frame_id && a->buffer_id == b->buffer_id && a->region_id == b->region_id &&
        a->region_bytes == b->region_bytes && a->offset_bytes == b->offset_bytes && a->length_bytes == b->length_bytes &&
        a->width == b->width && a->height == b->height && bytes_equal(a->content_sha256, b->content_sha256, EITS_SHA256_BYTES);
}
static EitsEvidenceSlot *evidence_slot(EitsEvidenceStore *s, EitsEvidenceHandle h) {
    if (!s || h.slot >= EITS_MAX_EVIDENCE || !s->slots[h.slot].used || s->slots[h.slot].generation != h.generation) return NULL;
    return &s->slots[h.slot];
}
EitsError eits_evidence_register(EitsEvidenceStore *s, const EitsEvidenceRef *r, EitsEvidenceHandle *h) {
    size_t i, free_slot = EITS_MAX_EVIDENCE;
    uint64_t end;
    if (!s || !r || !h || !r->buffer_id || !r->region_id || (r->offset_bytes & 15u) != 0u || !r->width || !r->height || r->width > EITS_MAX_IMAGE_PIXELS ||
        r->height > EITS_MAX_IMAGE_PIXELS || !r->length_bytes || !hash_present(r->content_sha256) ||
        !add_u64(r->offset_bytes, r->length_bytes, &end) || end > r->region_bytes) return EITS_ERR_RANGE;
    for (i = 0; i < EITS_MAX_EVIDENCE; ++i) {
        if (s->slots[i].used && s->slots[i].ref.buffer_id == r->buffer_id) {
            if (!evidence_ref_equal(&s->slots[i].ref, r)) return EITS_ERR_STATE;
            h->slot = (uint16_t)i; h->generation = s->slots[i].generation;
            return eits_evidence_retain(s, *h);
        }
        if (s->slots[i].used && s->slots[i].ref.region_id == r->region_id) {
            uint64_t old_end = s->slots[i].ref.offset_bytes + s->slots[i].ref.length_bytes;
            if (r->offset_bytes < old_end && s->slots[i].ref.offset_bytes < end) return EITS_ERR_STATE;
        }
        if (!s->slots[i].used && s->slots[i].generation != UINT32_MAX && free_slot == EITS_MAX_EVIDENCE) free_slot = i;
    }
    if (free_slot == EITS_MAX_EVIDENCE) return EITS_ERR_CAPACITY;
    s->slots[free_slot].ref = *r; ++s->slots[free_slot].generation;
    s->slots[free_slot].leases = 1u; s->slots[free_slot].used = true;
    h->slot = (uint16_t)free_slot; h->generation = s->slots[free_slot].generation; return EITS_OK;
}
EitsError eits_evidence_get(const EitsEvidenceStore *s, EitsEvidenceHandle h, EitsEvidenceRef *out) {
    if (!s || !out || h.slot >= EITS_MAX_EVIDENCE || !s->slots[h.slot].used || s->slots[h.slot].generation != h.generation) return EITS_ERR_STALE;
    *out = s->slots[h.slot].ref; return EITS_OK;
}
EitsError eits_evidence_retain(EitsEvidenceStore *s, EitsEvidenceHandle h) {
    EitsEvidenceSlot *slot = evidence_slot(s, h);
    if (!slot) return EITS_ERR_STALE;
    if (slot->leases == UINT16_MAX) return EITS_ERR_CAPACITY;
    ++slot->leases; return EITS_OK;
}
EitsError eits_evidence_release(EitsEvidenceStore *s, EitsEvidenceHandle h) {
    EitsEvidenceSlot *slot = evidence_slot(s, h);
    if (!slot || !slot->leases) return EITS_ERR_STALE;
    --slot->leases; if (!slot->leases) slot->used = false; return EITS_OK;
}

EitsError eits_scheduler_init(EitsScheduler *s, uint32_t rate, uint32_t burst, uint64_t now) {
    if (!s || !rate || !burst || rate > 10000u || burst > 10000u) return EITS_ERR_CONFIG;
    zero_bytes(s, sizeof(*s)); s->event_rate_per_second = rate; s->event_burst = burst;
    s->event_credit_micro = (uint64_t)burst * UINT64_C(1000000); s->refill_us = now; return EITS_OK;
}
EitsError eits_scheduler_admit_event(EitsScheduler *s, uint64_t event_id, uint64_t now) {
    uint64_t elapsed, capacity, needed;
    size_t i;
    if (!s || !s->event_rate_per_second || !event_id) return EITS_ERR_CONFIG;
    if (now < s->refill_us) return EITS_ERR_TIME;
    if (s->have_event_id && event_id <= s->last_event_id) return EITS_ERR_IDENTITY;
    s->last_event_id = event_id; s->have_event_id = true;
    for (i = 0; i < EITS_MAX_ACTIVE_ARRIVALS; ++i) if (!s->arrivals[i].used) break;
    if (i == EITS_MAX_ACTIVE_ARRIVALS) { ++s->full_faults; return EITS_ERR_CAPACITY; }
    capacity = (uint64_t)s->event_burst * UINT64_C(1000000); elapsed = now - s->refill_us;
    needed = capacity - s->event_credit_micro;
    if (elapsed >= (needed + s->event_rate_per_second - 1u) / s->event_rate_per_second) s->event_credit_micro = capacity;
    else s->event_credit_micro += elapsed * s->event_rate_per_second;
    s->refill_us = now;
    if (s->event_credit_micro < UINT64_C(1000000)) { ++s->burst_faults; return EITS_ERR_BURST; }
    s->event_credit_micro -= UINT64_C(1000000);
    s->arrivals[i].used = true; s->arrivals[i].event_id = event_id;
    s->arrivals[i].plate_capture_mask = 0u; s->arrivals[i].ocr_row_mask = 0u; return EITS_OK;
}
EitsError eits_scheduler_close_event(EitsScheduler *s, uint64_t event_id) {
    size_t i, j;
    if (!s || !event_id) return EITS_ERR_RANGE;
    for (i = 0; i < EITS_MAX_ACTIVE_ARRIVALS; ++i) if (s->arrivals[i].used && s->arrivals[i].event_id == event_id) break;
    if (i == EITS_MAX_ACTIVE_ARRIVALS) return EITS_ERR_STALE;
    for (j = 0; j < EITS_MAX_JOBS; ++j) if (s->jobs[j].state != EITS_JOB_FREE && s->jobs[j].event_id == event_id) return EITS_ERR_STATE;
    zero_bytes(&s->arrivals[i], sizeof(s->arrivals[i])); return EITS_OK;
}
EitsError eits_scheduler_enqueue(EitsScheduler *s, EitsEvidenceStore *store, const EitsJob *job,
                                 uint64_t now, uint16_t *slot) {
    size_t i, free_slot = EITS_MAX_JOBS, used = 0u, arrival_slot = EITS_MAX_ACTIVE_ARRIVALS;
    EitsEvidenceRef evidence;
    EitsError error;
    uint64_t x_end, y_end;
    uint8_t capture_bit = 0u;
    if (!s || !store || !job || !slot || !package_valid(&job->identity.package) || !job->identity.job_id ||
        (unsigned)job->kind > (unsigned)EITS_JOB_OCR || job->capture_index >= EITS_MAX_CAPTURES || job->row_index > 1u ||
        job->state != EITS_JOB_FREE || !job->width || !job->height) return EITS_ERR_RANGE;
    if (job->deadline_us <= now) { ++s->deadline_faults; return EITS_ERR_DEADLINE; }
    if ((s->package_bound && !eits_package_equal(&s->package, &job->identity.package)) ||
        (s->have_job_id && job->identity.job_id <= s->last_job_id)) return EITS_ERR_IDENTITY;
    if (job->kind == EITS_JOB_PLATE || job->kind == EITS_JOB_OCR) {
        for (i = 0; i < EITS_MAX_ACTIVE_ARRIVALS; ++i) if (s->arrivals[i].used && s->arrivals[i].event_id == job->event_id) { arrival_slot = i; break; }
        if (arrival_slot == EITS_MAX_ACTIVE_ARRIVALS) return EITS_ERR_IDENTITY;
        capture_bit = (uint8_t)(1u << (job->kind == EITS_JOB_PLATE ? job->capture_index : (job->capture_index * 2u + job->row_index)));
        if ((job->kind == EITS_JOB_PLATE ? s->arrivals[arrival_slot].plate_capture_mask : s->arrivals[arrival_slot].ocr_row_mask) & capture_bit)
            return EITS_ERR_IDENTITY;
    }
    error = eits_evidence_get(store, job->evidence, &evidence); if (error != EITS_OK) return error;
    if (evidence.camera_epoch != job->identity.camera_epoch || evidence.frame_id != job->identity.frame_id) return EITS_ERR_IDENTITY;
    x_end = (uint64_t)job->x + job->width; y_end = (uint64_t)job->y + job->height;
    if (x_end > evidence.width || y_end > evidence.height) return EITS_ERR_RANGE;
    for (i = 0; i < EITS_MAX_JOBS; ++i) {
        if (s->jobs[i].state != EITS_JOB_FREE) {
            ++used;
            if (s->jobs[i].identity.job_id == job->identity.job_id) return EITS_ERR_IDENTITY;
        } else if (free_slot == EITS_MAX_JOBS) free_slot = i;
    }
    if (free_slot == EITS_MAX_JOBS || (job->kind != EITS_JOB_PERCEPTION && used >= EITS_MAX_JOBS - EITS_PERCEPTION_RESERVED_JOBS)) {
        ++s->full_faults; return EITS_ERR_CAPACITY;
    }
    error = eits_evidence_retain(store, job->evidence); if (error != EITS_OK) return error;
    s->jobs[free_slot] = *job; s->jobs[free_slot].state = EITS_JOB_LEASED; s->jobs[free_slot].admitted_us = now;
    s->package = job->identity.package; s->package_bound = true;
    s->last_job_id = job->identity.job_id; s->have_job_id = true;
    if (arrival_slot != EITS_MAX_ACTIVE_ARRIVALS) {
        if (job->kind == EITS_JOB_PLATE) s->arrivals[arrival_slot].plate_capture_mask |= capture_bit;
        else s->arrivals[arrival_slot].ocr_row_mask |= capture_bit;
    }
    *slot = (uint16_t)free_slot; return EITS_OK;
}
EitsError eits_scheduler_dispatch(EitsScheduler *s, uint64_t now, bool safe, uint16_t *slot) {
    size_t i, best = EITS_MAX_JOBS;
    if (!s || !slot) return EITS_ERR_RANGE;
    if (!safe) return EITS_ERR_STATE;
    for (i = 0; i < EITS_MAX_JOBS; ++i) if (s->jobs[i].state == EITS_JOB_LOADING || s->jobs[i].state == EITS_JOB_RUNNING ||
        s->jobs[i].state == EITS_JOB_COMMITTING) return EITS_ERR_STATE;
    for (i = 0; i < EITS_MAX_JOBS; ++i) if (s->jobs[i].state == EITS_JOB_LEASED) {
        EitsJob *job = &s->jobs[i];
        if (now < job->admitted_us) return EITS_ERR_TIME;
        if (now > job->deadline_us) { job->state = EITS_JOB_FAULT; job->reason = EITS_REASON_TIMEOUT; job->terminal_us = now; ++s->deadline_faults; continue; }
        if (best == EITS_MAX_JOBS || (job->kind == EITS_JOB_PERCEPTION && s->jobs[best].kind != EITS_JOB_PERCEPTION) ||
            ((job->kind == EITS_JOB_PERCEPTION) == (s->jobs[best].kind == EITS_JOB_PERCEPTION) &&
             (job->deadline_us < s->jobs[best].deadline_us || (job->deadline_us == s->jobs[best].deadline_us && job->identity.job_id < s->jobs[best].identity.job_id)))) best = i;
    }
    if (best == EITS_MAX_JOBS) return EITS_ERR_STALE;
    s->jobs[best].state = EITS_JOB_LOADING; *slot = (uint16_t)best; return EITS_OK;
}
EitsError eits_scheduler_transition(EitsScheduler *s, uint16_t slot, const EitsIdentity *expected,
                                    EitsJobState next, uint64_t now, EitsReason reason) {
    EitsJob *job;
    bool legal;
    if (!s || slot >= EITS_MAX_JOBS) return EITS_ERR_RANGE;
    job = &s->jobs[slot];
    if (!eits_identity_equal(&job->identity, expected)) return EITS_ERR_IDENTITY;
    if (job->state == EITS_JOB_FREE || job->state == EITS_JOB_DONE || job->state == EITS_JOB_FAULT) return EITS_ERR_STATE;
    if (now < job->admitted_us) return EITS_ERR_TIME;
    if (now > job->deadline_us) {
        job->state = EITS_JOB_FAULT; job->reason = EITS_REASON_TIMEOUT; job->terminal_us = now; ++s->deadline_faults; return EITS_ERR_DEADLINE;
    }
    legal = (job->state == EITS_JOB_LOADING && next == EITS_JOB_RUNNING) ||
        (job->state == EITS_JOB_RUNNING && next == EITS_JOB_COMMITTING) ||
        (job->state == EITS_JOB_COMMITTING && next == EITS_JOB_DONE) || next == EITS_JOB_FAULT;
    if (!legal) return EITS_ERR_STATE;
    job->state = next; job->reason = next == EITS_JOB_FAULT ? reason : EITS_REASON_NONE;
    if (next == EITS_JOB_DONE || next == EITS_JOB_FAULT) job->terminal_us = now;
    return EITS_OK;
}
EitsError eits_scheduler_completion_ack(EitsScheduler *s, EitsEvidenceStore *store, uint16_t slot, const EitsIdentity *expected) {
    EitsError error;
    if (!s || slot >= EITS_MAX_JOBS || (s->jobs[slot].state != EITS_JOB_DONE && s->jobs[slot].state != EITS_JOB_FAULT)) return EITS_ERR_STATE;
    if (!eits_identity_equal(&s->jobs[slot].identity, expected)) return EITS_ERR_IDENTITY;
    error = eits_evidence_release(store, s->jobs[slot].evidence); if (error != EITS_OK) return error;
    zero_bytes(&s->jobs[slot], sizeof(s->jobs[slot])); return EITS_OK;
}

void eits_event_queue_init(EitsEventQueue *q) { if (q) zero_bytes(q, sizeof(*q)); }
static bool event_key_equal(const EitsEvent *a, const EitsEvent *b) {
    return a->event_id == b->event_id && a->type == b->type && a->vehicle_instance_id == b->vehicle_instance_id &&
        a->rider_id == b->rider_id && a->lane_id == b->lane_id && a->movement_id == b->movement_id &&
        a->window.first_us == b->window.first_us && a->window.last_us == b->window.last_us &&
        a->identity.camera_epoch == b->identity.camera_epoch && eits_package_equal(&a->identity.package, &b->identity.package);
}
static bool terminated_text(const char *s, size_t capacity) {
    size_t i; for (i = 0; i < capacity; ++i) if (s[i] == '\0') return true; return false;
}
EitsError eits_event_enqueue(EitsEventQueue *q, EitsEvidenceStore *store, const EitsEvent *event) {
    size_t i, slot = EITS_MAX_EVENTS, free_slot = EITS_MAX_EVENTS, retained = 0u;
    EitsEvidenceRef ref;
    EitsError error;
    bool revision = false;
    if (!q || !store || !event || !event->event_id || !event->vehicle_instance_id || !package_valid(&event->identity.package) ||
        (unsigned)event->type > (unsigned)EITS_EVENT_NO_HELMET || !window_valid(&event->window) ||
        event->evidence_count > EITS_MAX_CAPTURES || !terminated_text(event->plate_raw, sizeof(event->plate_raw)) ||
        !terminated_text(event->plate_normalized, sizeof(event->plate_normalized)) || q->next_order == UINT64_MAX) return EITS_ERR_RANGE;
    if (event->predicate.state == EITS_PREDICATE_ASSERTED && !event->association_valid) return EITS_ERR_IDENTITY;
    for (i = 0; i < EITS_MAX_EVENTS; ++i) {
        if (q->slots[i].used && q->slots[i].event.event_id == event->event_id) { slot = i; revision = true; }
        if (!q->slots[i].used && free_slot == EITS_MAX_EVENTS) free_slot = i;
    }
    if (revision) {
        if (!event_key_equal(&q->slots[slot].event, event) || event->revision <= q->slots[slot].event.revision || q->slots[slot].event.terminal)
            return EITS_ERR_IDENTITY;
        if (q->slots[slot].delivery_pending) return EITS_ERR_STATE;
    } else {
        if (q->have_event_id && event->event_id <= q->last_new_event_id) return EITS_ERR_IDENTITY;
        if (free_slot == EITS_MAX_EVENTS) { ++q->overflow_count; return EITS_ERR_CAPACITY; }
        slot = free_slot;
    }
    for (i = 0; i < event->evidence_count; ++i) {
        error = eits_evidence_get(store, event->evidence[i], &ref);
        if (error != EITS_OK || ref.camera_epoch != event->identity.camera_epoch) return EITS_ERR_IDENTITY;
    }
    for (i = 0; i < event->evidence_count; ++i) {
        error = eits_evidence_retain(store, event->evidence[i]);
        if (error != EITS_OK) {
            while (retained) { --retained; (void)eits_evidence_release(store, event->evidence[retained]); }
            return error;
        }
        ++retained;
    }
    if (revision) for (i = 0; i < q->slots[slot].event.evidence_count; ++i) (void)eits_evidence_release(store, q->slots[slot].event.evidence[i]);
    q->slots[slot].event = *event; q->slots[slot].used = true; q->slots[slot].queued = true; q->slots[slot].order = ++q->next_order;
    if (!revision) { q->last_new_event_id = event->event_id; q->have_event_id = true; }
    return EITS_OK;
}
EitsError eits_event_take(EitsEventQueue *q, EitsEvent *out) {
    size_t i, best = EITS_MAX_EVENTS;
    if (!q || !out) return EITS_ERR_RANGE;
    for (i = 0; i < EITS_MAX_EVENTS; ++i) if (q->slots[i].used && q->slots[i].queued &&
        (best == EITS_MAX_EVENTS || q->slots[i].order < q->slots[best].order)) best = i;
    if (best == EITS_MAX_EVENTS) return EITS_ERR_STALE;
    *out = q->slots[best].event; q->slots[best].queued = false; q->slots[best].delivery_pending = true; return EITS_OK;
}
EitsError eits_event_completion_ack(EitsEventQueue *q, EitsEvidenceStore *store, uint64_t event_id, uint32_t revision) {
    size_t i, j;
    if (!q || !store) return EITS_ERR_RANGE;
    for (i = 0; i < EITS_MAX_EVENTS; ++i) if (q->slots[i].used && q->slots[i].event.event_id == event_id) break;
    if (i == EITS_MAX_EVENTS || q->slots[i].event.revision != revision) return EITS_ERR_STALE;
    if (q->slots[i].queued || !q->slots[i].delivery_pending) return EITS_ERR_STATE;
    if (!q->slots[i].event.terminal) { q->slots[i].delivery_pending = false; return EITS_OK; }
    for (j = 0; j < q->slots[i].event.evidence_count; ++j) {
        EitsEvidenceRef check;
        if (eits_evidence_get(store, q->slots[i].event.evidence[j], &check) != EITS_OK) return EITS_ERR_STALE;
    }
    for (j = 0; j < q->slots[i].event.evidence_count; ++j) {
        EitsError error = eits_evidence_release(store, q->slots[i].event.evidence[j]); if (error != EITS_OK) return error;
    }
    zero_bytes(&q->slots[i], sizeof(q->slots[i])); return EITS_OK;
}
