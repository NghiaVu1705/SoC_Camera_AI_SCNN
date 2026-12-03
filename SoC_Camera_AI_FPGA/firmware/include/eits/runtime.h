#ifndef EITS_RUNTIME_H
#define EITS_RUNTIME_H

/* C2 prototype. User approved the demo green/clearance/fairness durations;
 * implementation and qualification gates remain OPEN. Other parameters retain
 * their explicit engineering-proposal status.
 * No dynamic allocation, floating point, register access or neural inference.
 * Source observation time and board monotonic time are different domains. */
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define EITS_MAX_LINES 8u
#define EITS_MAX_LANE_STATES 256u
#define EITS_MAX_EVIDENCE 64u
#define EITS_MAX_JOBS 512u
#define EITS_MAX_ACTIVE_ARRIVALS 64u
#define EITS_PERCEPTION_RESERVED_JOBS 4u
#define EITS_MAX_EVENTS 64u
#define EITS_MAX_PENDING_FRAMES 8u
#define EITS_MAX_CAPTURES 3u
#define EITS_SHA256_BYTES 32u
#define EITS_MAX_IMAGE_PIXELS 8192u

typedef enum {
    EITS_OK = 0, EITS_ERR_CONFIG, EITS_ERR_RANGE, EITS_ERR_TIME,
    EITS_ERR_IDENTITY, EITS_ERR_CAPACITY, EITS_ERR_STALE,
    EITS_ERR_STATE, EITS_ERR_DEADLINE, EITS_ERR_BURST
} EitsError;

typedef enum {
    EITS_REASON_NONE = 0, EITS_REASON_CONFIG_PENDING, EITS_REASON_BAD_INPUT,
    EITS_REASON_TIME_INVALID, EITS_REASON_TIME_BACKWARDS,
    EITS_REASON_SOURCE_GAP, EITS_REASON_EPOCH_RESET,
    EITS_REASON_ASSOCIATION_UNKNOWN, EITS_REASON_LANE_UNKNOWN,
    EITS_REASON_SIGNAL_MISSING, EITS_REASON_SIGNAL_UNCERTAIN,
    EITS_REASON_SIGNAL_CONFLICT, EITS_REASON_CALIBRATION_MISSING,
    EITS_REASON_SPEED_UNCERTAIN, EITS_REASON_UNREADABLE,
    EITS_REASON_QUEUE_FULL, EITS_REASON_TIMEOUT, EITS_REASON_INFERENCE_FAULT,
    EITS_REASON_ACK_MISMATCH, EITS_REASON_ACK_TIMEOUT,
    EITS_REASON_PERCEPTION_STALE, EITS_REASON_TICK_GAP,
    EITS_REASON_FAIRNESS, EITS_REASON_MANUAL_STOP
} EitsReason;

typedef enum {
    EITS_PREDICATE_CLEAR = 0, EITS_PREDICATE_ASSERTED,
    EITS_PREDICATE_UNKNOWN, EITS_PREDICATE_INVALID
} EitsPredicateState;
typedef struct { EitsPredicateState state; EitsReason reason; } EitsPredicate;

typedef struct {
    uint64_t candidate_id;
    uint8_t graph_sha256[EITS_SHA256_BYTES];
    uint8_t numeric_sha256[EITS_SHA256_BYTES];
    uint8_t config_sha256[EITS_SHA256_BYTES];
} EitsPackageIdentity;
typedef struct {
    EitsPackageIdentity package;
    uint32_t camera_epoch;
    uint64_t frame_id;
    uint32_t job_id;
} EitsIdentity;

typedef enum {
    EITS_TIME_ORIGINAL_PTS = 0, EITS_TIME_BEST_EFFORT,
    EITS_TIME_CAMERA_OBSERVATION
} EitsTimeProvenance;
typedef struct {
    int64_t pts;
    uint32_t timebase_num, timebase_den;
    int64_t observation_us;
    uint32_t uncertainty_us;
    EitsTimeProvenance provenance;
    bool valid;
} EitsSourceTime;
typedef struct { int64_t first_us, last_us; uint32_t uncertainty_us; } EitsTimeWindow;

EitsError eits_source_time_from_pts(int64_t pts, uint32_t num, uint32_t den,
                                   uint32_t uncertainty_us,
                                   EitsTimeProvenance provenance,
                                   EitsSourceTime *out);
bool eits_package_equal(const EitsPackageIdentity *a, const EitsPackageIdentity *b);
bool eits_identity_equal(const EitsIdentity *a, const EitsIdentity *b);
EitsError eits_next_epoch(uint32_t current, uint32_t *next);

typedef enum {
    EITS_FRAME_PENDING = 0, EITS_FRAME_MEASURED, EITS_FRAME_LATE,
    EITS_FRAME_FAULT
} EitsFrameStatus;
typedef struct {
    EitsIdentity identity;
    EitsSourceTime source_time;
    uint64_t eof_monotonic_us, commit_monotonic_us;
    EitsFrameStatus status;
    EitsReason reason;
    bool cold_temporal_state;
} EitsFrameRecord;
typedef struct { EitsFrameRecord record; bool used; } EitsPendingFrame;
typedef struct {
    EitsPackageIdentity package;
    uint32_t epoch;
    uint64_t last_frame_id, last_eof_us, admitted, measured, late, fault, missing;
    int64_t last_observation_us;
    bool have_previous, temporal_state_valid;
    EitsPendingFrame pending[EITS_MAX_PENDING_FRAMES];
} EitsFrameLedger;
void eits_frame_ledger_init(EitsFrameLedger *ledger, const EitsPackageIdentity *package,
                            uint32_t epoch);
EitsError eits_frame_admit(EitsFrameLedger *ledger, const EitsIdentity *identity,
                           const EitsSourceTime *source, uint64_t eof_us,
                           EitsFrameRecord *record, bool *state_invalidated);
EitsError eits_frame_finish(EitsFrameLedger *ledger, EitsFrameRecord *record,
                            uint64_t commit_us, bool measured, EitsReason fault_reason);
EitsError eits_frame_epoch_reset(EitsFrameLedger *ledger, uint32_t new_epoch);

/* Image coordinates Q8 pixels; bounded to 8192 pixels. Hysteresis uses the
 * conservative L1-normalized line distance |cross|/(|dx|+|dy|), not Euclidean. */
typedef struct {
    uint16_t line_id, lane_id, width, height;
    int32_t ax_q8, ay_q8, bx_q8, by_q8;
    uint32_t hysteresis_q8, max_source_gap_us;
    uint16_t stable_samples;
    bool forward_negative_to_positive;
} EitsLineConfig;
typedef struct {
    uint32_t epoch;
    uint16_t line_id;
    uint64_t vehicle_instance_id, traversal_id;
    int32_t x_q8, y_q8;
    EitsSourceTime source_time;
    bool association_valid, lane_valid, source_continuous;
} EitsLaneObservation;
typedef struct {
    bool used, armed, have_previous, candidate_crossing;
    uint16_t line_id, stable_count;
    int8_t arm_side, candidate_side;
    uint64_t vehicle_instance_id, traversal_id, counted_traversal_id, last_seen_traversal_id;
    bool have_counted;
    int32_t before_x_q8, before_y_q8, after_x_q8, after_y_q8;
    int64_t before_us, after_us, last_us;
    uint32_t crossing_uncertainty_us;
} EitsLaneState;
typedef struct {
    uint64_t forward_epoch, reverse_epoch, forward_lifetime, reverse_lifetime;
    uint64_t unknown, duplicate;
} EitsLaneTotals;
typedef struct {
    uint32_t epoch;
    size_t line_count;
    EitsLineConfig lines[EITS_MAX_LINES];
    EitsLaneTotals totals[EITS_MAX_LINES];
    EitsLaneState states[EITS_MAX_LANE_STATES];
} EitsLaneCounter;
typedef struct {
    EitsPredicate predicate;
    bool counted, forward;
    uint16_t lane_id, line_id;
    uint64_t vehicle_instance_id, traversal_id;
    EitsTimeWindow crossing;
} EitsLaneResult;
EitsError eits_lane_init(EitsLaneCounter *counter, uint32_t epoch,
                         const EitsLineConfig *lines, size_t line_count);
EitsError eits_lane_observe(EitsLaneCounter *counter, const EitsLaneObservation *observation,
                            EitsLaneResult *result);
EitsError eits_lane_epoch_reset(EitsLaneCounter *counter, uint32_t new_epoch);
/* Caller must prove an instance has left the counting ROI and cannot reappear
 * with the same traversal token before retiring it. Track-ID changes alone do
 * not authorize retirement. Traversal IDs must remain stable across aliases
 * and increase monotonically per vehicle instance. */
EitsError eits_lane_retire(EitsLaneCounter *counter, uint64_t vehicle_instance_id);

typedef enum { EITS_SIGNAL_RED = 0, EITS_SIGNAL_YELLOW, EITS_SIGNAL_GREEN,
               EITS_SIGNAL_UNKNOWN } EitsSignalState;
typedef enum { EITS_SIGNAL_REQUESTED = 0, EITS_SIGNAL_ISSUED,
               EITS_SIGNAL_ACKNOWLEDGED, EITS_SIGNAL_OBSERVED } EitsSignalStage;
typedef struct {
    uint64_t source_id, sequence;
    uint32_t clock_id;
    uint16_t movement_id;
    EitsSignalState state;
    EitsSignalStage stage;
    EitsTimeWindow valid_window;
    bool road_authoritative, clock_valid, conflict;
} EitsSignalRecord;
EitsPredicate eits_red_light_predicate(const EitsTimeWindow *crossing, uint16_t movement_id,
                                      bool association_valid,
                                      const EitsSignalRecord *signal);
typedef struct {
    uint64_t calibration_id, reference_id;
    uint32_t camera_epoch;
    bool metric_valid, source_time_valid, association_valid;
    /* Fixed-point milli-km/h supplied by the calibrated estimator, never pixels/frame. */
    uint32_t lower_milli_kmh, upper_milli_kmh, limit_milli_kmh;
    EitsTimeWindow measurement_window;
} EitsSpeedMeasurement;
EitsPredicate eits_speed_predicate(const EitsSpeedMeasurement *speed, uint32_t epoch,
                                  bool limit_approved);
typedef struct {
    int64_t signed_progress_q8;
    uint32_t position_uncertainty_q8, minimum_duration_us;
    EitsTimeWindow window;
    bool lane_direction_valid, association_valid, source_continuous, parameters_approved;
    bool exempt_maneuver;
} EitsWrongWayMeasurement;
EitsPredicate eits_wrong_way_predicate(const EitsWrongWayMeasurement *measurement);
typedef enum { EITS_HELMET_PRESENT = 0, EITS_HELMET_ABSENT, EITS_HELMET_UNVERIFIABLE } EitsHelmetClass;
typedef struct {
    uint64_t vehicle_instance_id, rider_id;
    EitsHelmetClass classification;
    bool head_localized, readable, parent_association_valid, motorcycle_parent;
} EitsHelmetMeasurement;
EitsPredicate eits_helmet_predicate(const EitsHelmetMeasurement *measurement);

typedef enum { EITS_LAMP_ALL_RED = 0, EITS_LAMP_GREEN_0, EITS_LAMP_YELLOW_0,
               EITS_LAMP_GREEN_1, EITS_LAMP_YELLOW_1 } EitsLampMode;
typedef enum { EITS_OVERRIDE_NONE = 0, EITS_OVERRIDE_PHASE_0,
               EITS_OVERRIDE_PHASE_1, EITS_OVERRIDE_ALL_RED } EitsOverride;
typedef struct {
    uint64_t min_green_us, max_green_us, fixed_green_us;
    uint64_t yellow_us, all_red_us, ack_timeout_us, stale_us;
    uint64_t max_tick_us, fairness_us;
    uint32_t config_epoch;
    bool parameters_approved; /* Approved demo durations only, never qualification/PASS. */
} EitsControllerConfig;
typedef struct { bool valid; uint32_t epoch; uint32_t waiting[2]; uint64_t measured_us; } EitsDemand;
typedef struct { uint64_t sequence, issued_us; uint32_t config_epoch; EitsLampMode mode; } EitsLampCommand;
typedef struct {
    uint64_t sequence, received_us;
    uint32_t config_epoch;
    EitsLampMode mode;
    bool applied; /* Applied-output acknowledgement, not merely request receipt. */
} EitsLampAck;
typedef struct {
    EitsControllerConfig config;
    EitsLampCommand command;
    uint64_t next_sequence, last_call_us, last_step_us, applied_since_us, applied_command_issued_us, waiting_since_us[2];
    EitsLampMode applied_mode;
    EitsReason fault_reason;
    EitsOverride override_mode;
    uint8_t next_phase;
    bool initialized, applied_known, pending_ack, fault_latched;
    bool pending_demand[2], adaptive;
    uint64_t stale_ticks, fault_count;
} EitsController;
typedef struct {
    bool command_issued, pending_ack, applied_known, fault_latched, adaptive;
    EitsLampCommand command;
    EitsLampMode applied_mode;
    EitsReason reason;
} EitsControllerOutput;
void eits_controller_candidate_config(EitsControllerConfig *config);
EitsError eits_controller_config_validate(const EitsControllerConfig *config);
EitsError eits_controller_init(EitsController *controller, const EitsControllerConfig *config,
                               uint64_t now_us, EitsControllerOutput *out);
EitsError eits_controller_reset(EitsController *controller, uint64_t now_us,
                                EitsControllerOutput *out);
EitsError eits_controller_ack(EitsController *controller, const EitsLampAck *ack,
                              uint64_t now_us, EitsControllerOutput *out);
EitsError eits_controller_step(EitsController *controller, uint64_t now_us,
                               const EitsDemand *demand, EitsControllerOutput *out);
EitsError eits_controller_override(EitsController *controller, EitsOverride override_mode);
/* ALL_RED is a safe-stop request through normal clearance, not a waiver of
 * fairness. Continued known waiting demand eventually produces a fairness
 * fault; reset is the explicit emergency all-red recovery protocol. */

typedef struct { uint16_t slot; uint32_t generation; } EitsEvidenceHandle;
typedef struct {
    uint32_t camera_epoch, buffer_id, region_id;
    uint64_t frame_id, region_bytes, offset_bytes, length_bytes;
    uint16_t width, height;
    uint8_t content_sha256[EITS_SHA256_BYTES];
} EitsEvidenceRef;
typedef struct {
    EitsEvidenceRef ref;
    uint32_t generation;
    uint16_t leases;
    bool used;
} EitsEvidenceSlot;
typedef struct { EitsEvidenceSlot slots[EITS_MAX_EVIDENCE]; } EitsEvidenceStore;
void eits_evidence_init(EitsEvidenceStore *store);
EitsError eits_evidence_register(EitsEvidenceStore *store, const EitsEvidenceRef *ref,
                                EitsEvidenceHandle *handle);
EitsError eits_evidence_get(const EitsEvidenceStore *store, EitsEvidenceHandle handle,
                           EitsEvidenceRef *out);
EitsError eits_evidence_retain(EitsEvidenceStore *store, EitsEvidenceHandle handle);
EitsError eits_evidence_release(EitsEvidenceStore *store, EitsEvidenceHandle handle);

typedef enum { EITS_JOB_PERCEPTION = 0, EITS_JOB_HELMET, EITS_JOB_PLATE, EITS_JOB_OCR } EitsJobKind;
typedef enum { EITS_JOB_FREE = 0, EITS_JOB_LEASED, EITS_JOB_LOADING,
               EITS_JOB_RUNNING, EITS_JOB_COMMITTING, EITS_JOB_DONE,
               EITS_JOB_FAULT } EitsJobState;
typedef struct {
    EitsIdentity identity;
    uint64_t event_id, admitted_us, deadline_us, terminal_us;
    EitsJobKind kind;
    EitsJobState state;
    EitsReason reason;
    EitsEvidenceHandle evidence;
    uint32_t crop_id;
    uint16_t x, y, width, height;
    uint8_t capture_index, row_index;
} EitsJob;
typedef struct {
    uint64_t event_id;
    uint8_t plate_capture_mask, ocr_row_mask;
    bool used;
} EitsEventAdmission;
typedef struct {
    EitsJob jobs[EITS_MAX_JOBS];
    EitsEventAdmission arrivals[EITS_MAX_ACTIVE_ARRIVALS];
    uint32_t event_rate_per_second, event_burst;
    uint64_t event_credit_micro, refill_us, last_event_id;
    uint64_t full_faults, deadline_faults, burst_faults;
    EitsPackageIdentity package;
    uint32_t last_job_id;
    bool have_event_id, package_bound, have_job_id;
} EitsScheduler;
EitsError eits_scheduler_init(EitsScheduler *scheduler, uint32_t rate_per_second,
                              uint32_t burst, uint64_t now_us);
/* One token per event, not per capture/row. Three captures and two rows remain
 * explicit jobs, not free work. A rejected job/frame requires a terminal output. */
EitsError eits_scheduler_admit_event(EitsScheduler *scheduler, uint64_t event_id, uint64_t now_us);
EitsError eits_scheduler_close_event(EitsScheduler *scheduler, uint64_t event_id);
EitsError eits_scheduler_enqueue(EitsScheduler *scheduler, EitsEvidenceStore *store,
                                 const EitsJob *job, uint64_t now_us, uint16_t *slot);
/* EDF within class; perception always first. Dispatch only when hardware is at
 * an acknowledged safe boundary. This API does not preempt partial LIF state. */
EitsError eits_scheduler_dispatch(EitsScheduler *scheduler, uint64_t now_us,
                                  bool safe_boundary, uint16_t *slot);
EitsError eits_scheduler_transition(EitsScheduler *scheduler, uint16_t slot,
                                    const EitsIdentity *expected_identity,
                                    EitsJobState next, uint64_t now_us, EitsReason reason);
EitsError eits_scheduler_completion_ack(EitsScheduler *scheduler, EitsEvidenceStore *store,
                                       uint16_t slot, const EitsIdentity *expected_identity);

typedef enum { EITS_EVENT_RED_LIGHT = 0, EITS_EVENT_WRONG_WAY,
               EITS_EVENT_SPEED, EITS_EVENT_NO_HELMET } EitsEventType;
typedef struct {
    EitsIdentity identity;
    uint64_t event_id, vehicle_instance_id, rider_id;
    uint32_t revision;
    uint16_t lane_id, movement_id;
    EitsEventType type;
    EitsTimeWindow window;
    EitsPredicate predicate;
    uint64_t emitted_monotonic_us, signal_source_id, calibration_id;
    EitsEvidenceHandle evidence[EITS_MAX_CAPTURES];
    uint8_t evidence_count;
    char plate_raw[24], plate_normalized[24];
    bool plate_readable, association_valid, terminal;
} EitsEvent;
typedef struct { EitsEvent event; uint64_t order; bool used, queued, delivery_pending; } EitsEventSlot;
typedef struct {
    EitsEventSlot slots[EITS_MAX_EVENTS];
    uint64_t last_new_event_id, next_order, overflow_count;
    bool have_event_id;
} EitsEventQueue;
void eits_event_queue_init(EitsEventQueue *queue);
EitsError eits_event_enqueue(EitsEventQueue *queue, EitsEvidenceStore *store,
                            const EitsEvent *event);
EitsError eits_event_take(EitsEventQueue *queue, EitsEvent *out);
/* Consumer acknowledges every published revision before replacement. Terminal
 * acknowledgement closes and releases evidence; nonterminal acknowledgement
 * leaves the immutable key/leases available for a later revision. Old closed
 * IDs cannot reopen. */
EitsError eits_event_completion_ack(EitsEventQueue *queue, EitsEvidenceStore *store,
                                   uint64_t event_id, uint32_t revision);

#ifdef __cplusplus
}
#endif
#endif
