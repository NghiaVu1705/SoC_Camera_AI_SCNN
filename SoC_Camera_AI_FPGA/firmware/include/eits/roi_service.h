#ifndef EITS_ROI_SERVICE_H
#define EITS_ROI_SERVICE_H

#include "eits/roi_result.h"

/* Public contract pins, including each leading LF:
 * M1S9  3f743aa0ad7e50a520a19afc51429b2fa5fa6752baa8e279ac6c39933596c382
 * M1S9P ada2be36f6a2ad060546170aee8b8f6bacd41981bd1e8bc9a353c5d3a91aa932
 * M1S9Q b90cd3ff0190542fde51c359de94347f96eceb01f6141bf67ebb27e6d65980fc
 * M1S9Q2 c7b2a21d7e764b03aaa2486d0f627f0bafd34dacb4d87ae26a3e02a52ff21f24
 * M1S9Q3 74d7f19d3d96e9d2f03e67262965309192f645e2fe5cfed4f8f280448106b07e
 * M1S9Q4 a3fb7b6e0230a1dc5a22e5a86a24cd2fe21d09424dc87db309ad2ff0765e695e
 * Bounded software completion service. Hardware completion, production
 * profiles/readers, target DDR/cache/DMA and quality qualification stay OPEN.
 * Existing ROI candidate-only and S4/S5/S7 contracts remain in force. */

#ifdef __cplusplus
extern "C" {
#endif

#define EITS_ROI_SERVICE_VERSION UINT32_C(1)
#define EITS_ROI_SERVICE_CONTEXT_CAP 512u
#define EITS_ROI_SERVICE_HANDLE_CAP 128u
#define EITS_ROI_SERVICE_RECEIPT_CAP 224u

typedef enum {
    EITS_ROI_SERVICE_FRESH = 0, EITS_ROI_SERVICE_BOUND = 1,
    EITS_ROI_SERVICE_IDLE = 2, EITS_ROI_SERVICE_DECODING = 3,
    EITS_ROI_SERVICE_READY_TO_COMMIT = 4, EITS_ROI_SERVICE_NEEDS_RETIRE = 5,
    EITS_ROI_SERVICE_RESULT_AVAILABLE = 6, EITS_ROI_SERVICE_RELEASING = 7
} EitsRoiServiceState;
typedef enum {
    EITS_ROI_SERVICE_DETAIL_NONE = 0, EITS_ROI_SERVICE_DETAIL_ALIAS = 1,
    EITS_ROI_SERVICE_DETAIL_ARGUMENT = 2, EITS_ROI_SERVICE_DETAIL_STATE = 3,
    EITS_ROI_SERVICE_DETAIL_CALLER_ID = 4,
    EITS_ROI_SERVICE_DETAIL_NOT_COMMITTING = 5,
    EITS_ROI_SERVICE_DETAIL_REPLAY = 6, EITS_ROI_SERVICE_DETAIL_TIME = 7,
    EITS_ROI_SERVICE_DETAIL_STORAGE = 8, EITS_ROI_SERVICE_DETAIL_PACKAGE = 9,
    EITS_ROI_SERVICE_DETAIL_INNER = 10,
    EITS_ROI_SERVICE_DETAIL_RELEASE_PENDING = 11,
    EITS_ROI_SERVICE_DETAIL_INTEGRATION = 12
} EitsRoiServiceDetail;

#define EITS_ROI_SERVICE_JOB_PRESENT UINT32_C(0x0001)
#define EITS_ROI_SERVICE_DECODER_STARTED UINT32_C(0x0002)
#define EITS_ROI_SERVICE_DECISION_SAMPLE_VALID UINT32_C(0x0004)
#define EITS_ROI_SERVICE_SCHEDULER_RETIRED UINT32_C(0x0008)
#define EITS_ROI_SERVICE_BORROW_EXPIRED UINT32_C(0x0010)
#define EITS_ROI_SERVICE_DECODER_ACK_DONE UINT32_C(0x0020)
#define EITS_ROI_SERVICE_SCHEDULER_ACK_DONE UINT32_C(0x0040)
#define EITS_ROI_SERVICE_CANDIDATE_AVAILABLE UINT32_C(0x0080)
#define EITS_ROI_SERVICE_RECEIPT_VALID UINT32_C(0x0100)
#define EITS_ROI_SERVICE_ROI_CALLED_THIS_CALL UINT32_C(0x0200)
#define EITS_ROI_SERVICE_SCHED_CALLED_THIS_CALL UINT32_C(0x0400)
#define EITS_ROI_SERVICE_BEGIN_ENGAGED_THIS_CALL UINT32_C(0x0800)
#define EITS_ROI_SERVICE_WAITING UINT32_C(0x1000)
#define EITS_ROI_SERVICE_ACK_TOMBSTONE_RETRY UINT32_C(0x2000)

typedef struct {
    EitsRoiServiceState state;
    EitsRoiServiceDetail detail;
    /* Valid only with the corresponding CALLED_THIS_CALL flag. Without an
     * ROI call these are OK/NONE/FRESH; FRESH is an invalid observation marker,
     * not an assertion of actual ROI state. Scheduler default is OK. */
    EitsError roi_error;
    EitsRoiDetail roi_detail;
    EitsRoiState roi_state;
    EitsError scheduler_error;
    uint32_t flags;
} EitsRoiServiceDisposition;
typedef struct {
    uint32_t version;
    EitsRoiServiceState state;
    EitsError call_error;
    EitsRoiServiceDetail call_detail;
    EitsIdentity identity;
    uint64_t event_id, decision_sample_us, terminal_us;
    uint32_t crop_id;
    EitsJobKind kind;
    EitsError inner_error;
    EitsRoiDetail inner_detail;
    EitsRoiCandidateStatus decoder_status;
    EitsError retirement_error;
    EitsJobState scheduler_state;
    EitsReason scheduler_reason;
    EitsError decoder_ack_error, scheduler_ack_error;
    uint32_t flags;
    uint16_t slot;
    uint8_t capture_index, row_index;
} EitsRoiServiceReceipt;

/* Actual typed reservation, separately from the unchanged runtime/ROI
 * reservations. Every field below is module-private. No stack/DLM/heap or
 * char-array casts. record.identity.package pins the approved package in IDLE.
 * Record holds frozen job fields; live phase/flags and ROI scratch are separate. */
typedef struct {
    uint64_t last_clock_us;
    EitsRoiReader reader;
    EitsRoiDisposition inner;
    const EitsRoiCandidate *borrow;
    uint32_t epoch;
    EitsRoiServiceState state;
    uint32_t flags;
    EitsRoiServiceReceipt record;
    EitsIdentity completed;
} EitsRoiServiceContext;
typedef struct {
    EitsRoiServiceContext *context;
    size_t available_bytes;
    EitsWorkspaceStorage storage;
    EitsWorkspaceHandle *workspace_handle;
    EitsRoiHandle *roi_handle;
    /* Only FRESH/BOUND/IDLE. IDLE means cold initialization succeeded;
     * the changing phase is in the private initialized context. */
    EitsRoiServiceState binding_state;
} EitsRoiServiceHandle;
#define EITS_ROI_SERVICE_HANDLE_INITIALIZER {0}
#if defined(__cplusplus)
static_assert(sizeof(EitsRoiServiceContext) <= EITS_ROI_SERVICE_CONTEXT_CAP, "service context budget");
static_assert(sizeof(EitsRoiServiceHandle) <= EITS_ROI_SERVICE_HANDLE_CAP, "service handle budget");
static_assert(sizeof(EitsRoiServiceReceipt) <= EITS_ROI_SERVICE_RECEIPT_CAP, "service receipt budget");
#else
_Static_assert(sizeof(EitsRoiServiceContext) <= EITS_ROI_SERVICE_CONTEXT_CAP, "service context budget");
_Static_assert(sizeof(EitsRoiServiceHandle) <= EITS_ROI_SERVICE_HANDLE_CAP, "service handle budget");
_Static_assert(sizeof(EitsRoiServiceReceipt) <= EITS_ROI_SERVICE_RECEIPT_CAP, "service receipt budget");
#endif

size_t eits_roi_service_context_bytes(void);
size_t eits_roi_service_context_alignment(void);
size_t eits_roi_service_handle_bytes(void);
size_t eits_roi_service_handle_alignment(void);
size_t eits_roi_service_receipt_bytes(void);
size_t eits_roi_service_receipt_alignment(void);

/* One service-only grant contains separately typed disjoint handle/context.
 * Both exact spans are authorized context-then-handle at bind and cold init.
 * Bind needs an actual READY workspace and actual BOUND ROI from once-only
 * public initialization. Failed bind preserves the fresh initializer.
 * Thereafter the service exclusively owns serialized ROI API use. No copying,
 * reinit/rebind/restore, same-pointer history hiding or runtime subsystem reset.
 * READY/BOUND metadata are not physical memory/coherency/exclusivity proofs. */
EitsError eits_roi_service_bind(EitsRoiServiceHandle *handle,
    EitsRoiServiceContext *context, size_t available_bytes,
    const EitsWorkspaceStorage *storage,
    EitsWorkspaceHandle *workspace, EitsRoiHandle *roi);
EitsError eits_roi_service_cold_init(EitsRoiServiceHandle *handle,
    const EitsRoiProfile *profile, const EitsRoiReader *reader,
    uint32_t epoch, uint64_t now_us, EitsRoiServiceDisposition *out);
/* Full external expected identity must identify an actual selected HELMET/OCR
 * COMMITTING job. A semantic ROI rejection may return nonzero AND engage a
 * NEEDS_RETIRE failure decision: BEGIN_ENGAGED_THIS_CALL requires retirement.
 * ALIAS and STATE/JOB_STATE, STATE/STORAGE, STALE/JOB_STATE never engage.
 * EDF/global IDs and existing ROI admission/replay rules remain unchanged. */
EitsError eits_roi_service_begin(EitsRoiServiceHandle *handle,
    uint16_t slot, const EitsIdentity *external_expected,
    const EitsRoiInput *input, uint64_t now_us,
    EitsRoiServiceDisposition *out);
EitsError eits_roi_service_advance(EitsRoiServiceHandle *handle,
    const EitsIdentity *expected, uint64_t now_us,
    EitsRoiServiceDisposition *out);
/* Fresh caller sample AFTER final read callback and CPU decode. */
EitsError eits_roi_service_commit(EitsRoiServiceHandle *handle,
    const EitsIdentity *expected, uint64_t post_decode_now_us,
    EitsRoiServiceDisposition *out);
EitsError eits_roi_service_abort(EitsRoiServiceHandle *handle,
    const EitsIdentity *expected, uint64_t now_us, EitsRoiDetail detail,
    EitsRoiServiceDisposition *out);
/* Separate fresh nondecreasing terminal sample. DEADLINE means the scheduler
 * already retired to FAULT/TIMEOUT; it is recorded once and never retried. */
EitsError eits_roi_service_retire(EitsRoiServiceHandle *handle,
    const EitsIdentity *expected, uint64_t fresh_terminal_now_us,
    EitsRoiServiceDisposition *out);
/* Both outputs must be external/disjoint before ANY rejection write. Receipt
 * decision/outcome fields are frozen, unlike per-call disposition fields.
 * Candidate is a const borrow, no copy; it expires on first valid ACK attempt
 * including WAIT/failure. Retain required evidence separately before ACK.
 * No clock sample or predicate/event/association promotion occurs here. */
EitsError eits_roi_service_peek(EitsRoiServiceHandle *handle,
    const EitsIdentity *expected, EitsRoiServiceReceipt *receipt,
    const EitsRoiCandidate **candidate);
/* Each unfinished stage once per call, scheduler then ROI, independently.
 * Successful scheduler ACK may permit slot reuse while ROI is quarantined;
 * retries never touch that replacement. Exact completed full identity is an
 * idempotent ACK tombstone across later jobs/epochs without delegated calls. */
EitsError eits_roi_service_completion_ack(EitsRoiServiceHandle *handle,
    const EitsIdentity *expected, EitsRoiServiceDisposition *out);
EitsError eits_roi_service_epoch_reset(EitsRoiServiceHandle *handle,
    uint32_t new_epoch, uint64_t now_us, EitsRoiServiceDisposition *out);

#ifdef __cplusplus
}
#endif
#endif
