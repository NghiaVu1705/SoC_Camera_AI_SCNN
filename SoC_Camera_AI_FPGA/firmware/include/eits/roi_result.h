#ifndef EITS_ROI_RESULT_H
#define EITS_ROI_RESULT_H

#include "eits/workspace.h"

/* Candidate boundary, not a neural executor, event producer or quality proof.
 * Public contract pins (leading LF, ending boundary LF for S4):
 * M1S4 d1220d645aa85cb5e9eb56c1576c20eb8049b8e2cb11586e012ac553d2613297
 * M1S5 fc7288d256cf4f064dcadbed78548b086177618f3b465a0f2df9165d4641231d
 * M1S7 a9d2ae4cd8687b5ecd4182e0413454394d53afcc8e9aa245016e4a52ccd45620
 * S5 controls acquisition, local coordinates and clock; S7 controls EDF replay.
 * No production profile/result reader/DDR integration is supplied here. */

#ifdef __cplusplus
extern "C" {
#endif

#define EITS_ROI_PROFILE_VERSION UINT32_C(1)
#define EITS_ROI_OCR_STEPS 40u
#define EITS_ROI_OCR_CLASSES 36u
#define EITS_ROI_OCR_BLANK 35u
#define EITS_ROI_ACQUIRE_LIMIT 128u
#define EITS_ROI_READ_LIMIT 128u
#define EITS_ROI_CONTEXT_CAP 2048u
#define EITS_ROI_OWN_STACK_CAP 512u
#define EITS_ROI_TEXT_RODATA_CAP 16384u
#define EITS_ROI_OCR_ALPHABET "0123456789ABCDEFGHIJKLMNOPQRSTUVXYZ"

typedef enum { EITS_ROI_HEAD_NONE = 0, EITS_ROI_HEAD_HELMET,
               EITS_ROI_HEAD_OCR } EitsRoiHead;
typedef enum { EITS_ROI_LAYOUT_NONE = 0, EITS_ROI_LOGICAL_CHW } EitsRoiLayout;
typedef enum { EITS_ROI_ENCODING_NONE = 0, EITS_ROI_SIGNED_S32 } EitsRoiEncoding;
typedef enum { EITS_ROI_BACKEND_NONE = 0, EITS_ROI_BACKEND_ENGINEER_CANDIDATE,
               EITS_ROI_BACKEND_HOST_CANDIDATE,
               EITS_ROI_BACKEND_TARGET_CANDIDATE } EitsRoiBackendKind;
typedef struct {
    EitsRoiHead head;
    EitsRoiLayout layout;
    EitsRoiEncoding encoding;
    uint16_t channels, height, width;
    int32_t zero_point;
    uint32_t unit_numerator, unit_denominator;
    /* Trusted qualification of common units across ALL classes in this head,
     * bound to the full package/profile. Never set from an untrusted packet.
     * Current uncalibrated per-channel accumulators do not satisfy this gate. */
    bool common_unit_verified;
} EitsRoiHeadDomain;
typedef struct {
    uint32_t version;
    EitsPackageIdentity package;
    uint8_t preprocessing_sha256[EITS_SHA256_BYTES];
    uint8_t profile_sha256[EITS_SHA256_BYTES];
    EitsRoiBackendKind backend_kind;
    uint8_t backend_sha256[EITS_SHA256_BYTES];
    EitsRoiHeadDomain helmet, ocr;
} EitsRoiProfile;

typedef struct {
    EitsIdentity producer;
    uint64_t lease_id;
    uint32_t generation;
    EitsRoiHead head;
    EitsRoiLayout layout;
    EitsRoiEncoding encoding;
    uint32_t byte_count, element_count;
    uint16_t channels, height, width;
} EitsRoiRawRef;

typedef enum { EITS_ROI_COORD_NONE = 0,
               EITS_ROI_LOCAL_RAW_CAMERA_CROP = 1,
               EITS_ROI_LOCAL_RECTIFIED_ROW_PLANE = 2 } EitsRoiCoordinateSpace;
typedef enum { EITS_ROI_AXIS_X = 0, EITS_ROI_AXIS_Y } EitsRoiAxis;
typedef enum { EITS_ROI_EDGE_MIN_FLOOR = 0,
               EITS_ROI_EDGE_MAX_CEIL } EitsRoiEdgeRounding;
typedef struct {
    uint32_t numerator, denominator;
    int32_t origin_q8;
} EitsRoiInverseAxis;
typedef struct {
    uint64_t frame_id, plane_id;
    uint32_t camera_epoch, job_id, crop_id;
    uint8_t transform_sha256[EITS_SHA256_BYTES];
    EitsRoiInverseAxis x, y;
    uint16_t input_width, input_height, source_width, source_height;
    uint16_t left, top, resized_width, resized_height;
    EitsRoiCoordinateSpace coordinate_space;
    uint8_t capture_index, row_index;
    /* Trusted metadata approval, not proof of actual P0/image processing.
     * Both spaces are LOCAL. Never add job.x/y, or infer inverse homography. */
    bool approved;
} EitsRoiEdgeTransform;
typedef struct {
    uint64_t vehicle_instance_id, rider_id, head_id;
} EitsRoiUnverifiedHints;
typedef struct {
    EitsSourceTime source_time;
    uint64_t eof_monotonic_us;
    EitsRoiRawRef raw;
    EitsRoiEdgeTransform transform;
    EitsRoiUnverifiedHints hints;
} EitsRoiInput;

typedef enum { EITS_ROI_IO_WAIT = 0, EITS_ROI_IO_OK,
               EITS_ROI_IO_FAULT } EitsRoiIoStatus;
typedef struct {
    EitsRoiRawRef actual;
    uint64_t release_token;
    bool acquired;
} EitsRoiAcquireReply;
typedef struct {
    EitsRoiRawRef actual;
    uint16_t logical_ordinal, word_count;
    bool producer_write_complete, immutable_cpu_visible;
    int32_t words[EITS_ROI_OCR_STEPS];
} EitsRoiReadReply;
typedef EitsRoiIoStatus (*EitsRoiAcquireFn)(void *context,
    const EitsRoiRawRef *requested, EitsRoiAcquireReply *reply);
typedef EitsRoiIoStatus (*EitsRoiReadFn)(void *context,
    const EitsRoiRawRef *requested, uint64_t release_token,
    uint16_t logical_ordinal, uint16_t word_count, EitsRoiReadReply *reply);
typedef EitsRoiIoStatus (*EitsRoiReleaseFn)(void *context,
    const EitsRoiRawRef *actual, uint64_t release_token);
typedef struct {
    EitsRoiAcquireFn acquire;
    EitsRoiReadFn read;
    EitsRoiReleaseFn release;
    void *context;
    size_t context_bytes;
} EitsRoiReader;
/* Reader is a trusted capability, never packet-deserialized. It is nonblocking
 * and may write only the designated reply. WAIT-acquire means acquired=false;
 * OK-acquire means acquired=true with the exact requested full ref. FAULT may
 * report either ownership outcome. Every acquired=true reply identifies the
 * actual one owned lease and its opaque release token, even on malformed status.
 * Release OK means this lease is completely released once; WAIT/FAULT mean it
 * remains owned. The reader proves lifetime, cache/DMA visibility, completed
 * producer writes and immutability; metadata flags alone cannot prove them. */

typedef enum {
    EITS_ROI_STATE_FRESH = 0, EITS_ROI_STATE_BOUND, EITS_ROI_STATE_IDLE,
    EITS_ROI_STATE_ACQUIRING, EITS_ROI_STATE_READING,
    EITS_ROI_STATE_READY_TO_COMMIT, EITS_ROI_STATE_TERMINAL,
    EITS_ROI_STATE_RELEASING, EITS_ROI_STATE_INITIALIZING,
    EITS_ROI_STATE_FAILED
} EitsRoiState;
typedef enum {
    EITS_ROI_DETAIL_NONE = 0, EITS_ROI_DETAIL_CONFIG_PENDING,
    EITS_ROI_DETAIL_NUMERIC_OPEN, EITS_ROI_DETAIL_SHAPE_LAYOUT,
    EITS_ROI_DETAIL_IDENTITY_GENERATION, EITS_ROI_DETAIL_READ_COUNT_ORDER,
    EITS_ROI_DETAIL_READ_ATTEMPT_LIMIT, EITS_ROI_DETAIL_ACQUIRE_LIMIT,
    EITS_ROI_DETAIL_RELEASE_PENDING, EITS_ROI_DETAIL_TIME_REVERSAL,
    EITS_ROI_DETAIL_OVERFLOW, EITS_ROI_DETAIL_INVALID_TRANSFORM,
    EITS_ROI_DETAIL_READER_STATUS, EITS_ROI_DETAIL_VISIBILITY,
    EITS_ROI_DETAIL_JOB_STATE, EITS_ROI_DETAIL_EVIDENCE,
    EITS_ROI_DETAIL_SOURCE_TIME, EITS_ROI_DETAIL_DEADLINE,
    EITS_ROI_DETAIL_ABORT_REQUEST, EITS_ROI_DETAIL_STORAGE,
    EITS_ROI_DETAIL_ALIAS
} EitsRoiDetail;
typedef enum {
    EITS_ROI_CANDIDATE_PENDING = 0, EITS_ROI_DECODED_CANDIDATE,
    EITS_ROI_UNKNOWN_CONFIG, EITS_ROI_READER_FAULT,
    EITS_ROI_TIME_FAULT, EITS_ROI_LATE, EITS_ROI_ABORTED
} EitsRoiCandidateStatus;
#define EITS_ROI_FLAG_TOP_TIE UINT32_C(0x01)
#define EITS_ROI_FLAG_ALL_READ UINT32_C(0x02)
#define EITS_ROI_FLAG_EMPTY_TEXT UINT32_C(0x04)
#define EITS_ROI_FLAG_ROW_FITS_EVENT_FIELD UINT32_C(0x08)
#define EITS_ROI_FLAG_EVENT_FIELD_OVERFLOW UINT32_C(0x10)
typedef struct {
    /* Immutable copied profile keeps full qualification/provenance hashes
     * attached to the borrowed candidate without a second profile copy. */
    EitsRoiProfile profile;
    EitsJob job;
    EitsSourceTime source_time;
    uint64_t eof_monotonic_us, begin_monotonic_us;
    uint64_t read_complete_monotonic_us, commit_monotonic_us;
    EitsRoiRawRef raw;
    EitsRoiEdgeTransform transform;
    EitsRoiUnverifiedHints hints;
    EitsRoiCandidateStatus status;
    EitsRoiDetail detail;
    uint32_t flags, minimum_raw_margin;
    EitsHelmetClass helmet_class;
    char text[EITS_ROI_OCR_STEPS + 1u];
    uint8_t text_length;
    bool candidate_only, plate_readable, plate_verified;
    bool parent_association_valid;
} EitsRoiCandidate;
typedef struct {
    EitsRoiDetail detail;
    EitsRoiState state;
    bool waiting;
} EitsRoiDisposition;

/* Caller reserves ONE actual typed object separately from the unchanged
 * EitsRuntimeWorkspace. No stack/DLM placement, char-array cast or heap.
 * Fields are module-private despite their visibility for typed reservation. */
typedef struct {
    EitsRoiCandidate candidate;
    EitsRoiRawRef actual_owned_raw;
    union { EitsRoiAcquireReply acquire; EitsRoiReadReply read; } reply;
    int32_t maximum[EITS_ROI_OCR_STEPS], runner_up[EITS_ROI_OCR_STEPS];
    uint8_t winner[EITS_ROI_OCR_STEPS];
    uint64_t tie_mask;
    EitsIdentity last_completed;
    EitsRoiReader reader;
    /* Pinned at first accepted begin, retained through ACK/epoch reset. */
    const EitsScheduler *scheduler;
    EitsEvidenceStore *evidence_store;
    uint64_t last_clock_us, release_token;
    /* job_highwater samples scheduler.last_job_id only at accepted begin;
     * it is an admission watermark, never the last decoded/served job ID. */
    uint32_t epoch, job_highwater;
    EitsRoiState state;
    uint16_t scheduler_slot, acquire_attempts, read_attempts;
    uint8_t plane;
    bool have_job_highwater, have_completed, raw_owned, evidence_owned;
} EitsRoiContext;
#if defined(__cplusplus)
static_assert(sizeof(EitsRoiContext) <= EITS_ROI_CONTEXT_CAP, "ROI context budget");
#else
_Static_assert(sizeof(EitsRoiContext) <= EITS_ROI_CONTEXT_CAP, "ROI context budget");
#endif

typedef struct {
    EitsRoiContext *context;
    size_t available_bytes;
    EitsWorkspaceStorage storage;
    EitsRoiState binding_state;
} EitsRoiHandle;
#define EITS_ROI_HANDLE_INITIALIZER {0}

size_t eits_roi_context_bytes(void);
size_t eits_roi_context_alignment(void);
size_t eits_roi_handle_bytes(void);
size_t eits_roi_handle_alignment(void);
EitsError eits_roi_bind(EitsRoiHandle *handle, EitsRoiContext *context,
    size_t available_bytes, const EitsWorkspaceStorage *storage);
EitsError eits_roi_cold_init(EitsRoiHandle *handle, const EitsRoiProfile *profile,
    const EitsRoiReader *reader, uint32_t epoch, uint64_t now_us,
    EitsRoiDisposition *out);
/* Rejected begin leaves context/leases/clock unchanged. Caller must emit the
 * corresponding explicit FAULT/UNKNOWN through its scheduler integration.
 * Accepted begin retains its own evidence lease alongside the scheduler lease.
 * Scheduler slot must remain immutable COMMITTING until the terminal decision.
 * First accepted begin pins one actual scheduler pointer/full package for an
 * initialized-once, serialized, API-only lifetime. After pin, no re-init,
 * memset/overwrite, copy/restore, slot moves, package changes or counter rewind.
 * This is a trusted integration obligation; pointer comparison cannot prove
 * that a same-pointer reset/copy did not hide history. Pending older IDs may
 * be served by EDF. Before another begin, the previously consumed slot must
 * hold the same full last_completed identity in DONE/FAULT, be ACK-cleared
 * FREE, or hold a fresh admission above the PREVIOUS admission watermark.
 * Exact last_completed identity cannot be selected again.
 * Caller pointers are valid typed CPU objects and must not alias handle,
 * reservation, reader/storage contexts, or another argument that is written.
 * Invalid/aliased writable output returns RANGE without writing that output;
 * a valid disjoint disposition receives explicit rejection detail/state. */
EitsError eits_roi_begin(EitsRoiHandle *handle, const EitsScheduler *scheduler,
    uint16_t slot, EitsEvidenceStore *evidence, const EitsRoiInput *input,
    uint64_t now_us, EitsRoiDisposition *out);
EitsError eits_roi_step(EitsRoiHandle *handle, const EitsIdentity *expected,
    uint64_t now_us, EitsRoiDisposition *out);
/* post_decode_now_us must be sampled by the trusted caller AFTER the final
 * read callback and CPU decode. Step-entry time is diagnostic only. Equality
 * with deadline is permitted; no coarse EOF+100ms deadline is added here. */
EitsError eits_roi_commit(EitsRoiHandle *handle, const EitsIdentity *expected,
    uint64_t post_decode_now_us, EitsRoiDisposition *out);
EitsError eits_roi_abort(EitsRoiHandle *handle, const EitsIdentity *expected,
    uint64_t now_us, EitsRoiDetail detail, EitsRoiDisposition *out);
/* Const borrow, repeatable in TERMINAL only; expires on completion ACK. Copy
 * an expected identity outside this reservation before passing it to an API.
 * Retain any needed evidence separately before ACK. No clock sampling here. */
EitsError eits_roi_peek_terminal(EitsRoiHandle *handle,
    const EitsIdentity *expected, const EitsRoiCandidate **candidate,
    EitsRoiDisposition *out);
EitsError eits_roi_completion_ack(EitsRoiHandle *handle,
    const EitsIdentity *expected, EitsRoiDisposition *out);
EitsError eits_roi_epoch_reset(EitsRoiHandle *handle, uint32_t new_epoch,
    uint64_t now_us, EitsRoiDisposition *out);
EitsError eits_roi_unletterbox_edge_q8(const EitsRoiEdgeTransform *transform,
    int32_t coordinate_q8, EitsRoiAxis axis, EitsRoiEdgeRounding rounding,
    int32_t *source_coordinate_q8);

#ifdef __cplusplus
}
#endif
#endif
