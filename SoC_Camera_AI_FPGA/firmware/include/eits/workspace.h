#ifndef EITS_WORKSPACE_H
#define EITS_WORKSPACE_H

#include "eits/runtime.h"

/* C3 storage boundary only. No allocation, linker placement, guessed DDR
 * address, board access, capacity reduction or timing qualification.
 * Enabling this gate is necessary but insufficient: target binding also needs
 * a reviewed platform authorization callback and all target storage approvals. */
#ifndef EITS_ENABLE_TARGET_DDR_WORKSPACE
#define EITS_ENABLE_TARGET_DDR_WORKSPACE 0
#endif
#if EITS_ENABLE_TARGET_DDR_WORKSPACE != 0 && EITS_ENABLE_TARGET_DDR_WORKSPACE != 1
#error "EITS_ENABLE_TARGET_DDR_WORKSPACE must be 0 or 1"
#endif

#ifdef __cplusplus
extern "C" {
#endif

/* Caller owns one actual typed object for the complete lifetime of its users.
 * Do not place this object or a by-value copy on a target stack or in DLM.
 * Raw char-array casts are not a substitute for a valid typed C object. */
typedef struct {
    EitsController controller;
    EitsFrameLedger frames;
    EitsEvidenceStore evidence;
    EitsEventQueue events;
    EitsLaneCounter lanes;
    EitsScheduler scheduler;
} EitsRuntimeWorkspace;

typedef enum {
    EITS_WORKSPACE_STORAGE_NONE = 0,
    EITS_WORKSPACE_HOST_OWNED,
    EITS_WORKSPACE_TARGET_DDR
} EitsWorkspaceStorageKind;

#define EITS_WORKSPACE_CPU_READ_WRITE UINT32_C(0x01)
#define EITS_WORKSPACE_INITIALIZED UINT32_C(0x02)
#define EITS_WORKSPACE_RESERVED UINT32_C(0x04)
#define EITS_WORKSPACE_EXCLUSIVE UINT32_C(0x08)
#define EITS_WORKSPACE_LINKER_APPROVED UINT32_C(0x10)
#define EITS_WORKSPACE_BOOT_APPROVED UINT32_C(0x20)

/* Trusted platform capability, never deserialized from a job/graph descriptor.
 * It must verify the actual reservation/lifetime, CPU-RW mapping, completed
 * storage initialization and lack of tensor/evidence-DMA/ring overlap. For DDR
 * it must additionally verify reviewed linker and boot integration. Flags are
 * assertions to check, not proof of those facts. The callback is read-only and
 * must not issue commands, access uninitialized DDR or change this handle.
 * It is called at bind and again immediately before cold initialization. */
typedef EitsError (*EitsWorkspaceAuthorizeFn)(void *context,
                                             EitsWorkspaceStorageKind kind,
                                             uintptr_t address, size_t bytes,
                                             uint64_t reservation_id,
                                             uint32_t required_properties);
typedef struct {
    EitsWorkspaceStorageKind kind;
    uintptr_t region_address;
    size_t region_bytes;
    uint64_t reservation_id;
    uint32_t properties;
    EitsWorkspaceAuthorizeFn authorize;
    void *context;
    size_t context_bytes;
} EitsWorkspaceStorage;

typedef enum {
    EITS_WORKSPACE_UNBOUND = 0,
    EITS_WORKSPACE_BOUND,
    EITS_WORKSPACE_INITIALIZING,
    EITS_WORKSPACE_READY,
    EITS_WORKSPACE_FAILED
} EitsWorkspaceLifecycle;

/* Small metadata resides outside the reserved workspace. Initialize once with
 * the initializer below in separately writable CPU memory. It has no reset or
 * unbind API: clearing/recreating it cannot authorize clearing live jobs,
 * frames, events or evidence leases. Recovery uses existing subsystem reset
 * protocols. Exclusive ownership must remain valid for all subsystem calls;
 * READY is neither a lock nor a cache-coherency or target-execution proof. */
typedef struct {
    EitsRuntimeWorkspace *workspace;
    size_t available_bytes;
    EitsWorkspaceStorage storage;
    EitsWorkspaceLifecycle lifecycle;
} EitsWorkspaceHandle;
#define EITS_WORKSPACE_HANDLE_INITIALIZER {0}

typedef struct {
    const EitsPackageIdentity *package;
    const EitsControllerConfig *controller;
    const EitsLineConfig *lines;
    size_t line_count;
    uint32_t camera_epoch;
    uint32_t event_rate_per_second, event_burst;
    uint64_t now_us;
} EitsWorkspaceInit;

/* Metadata comes from the current compiler/target, never host hardcoded sizes. */
size_t eits_workspace_bytes(void);
size_t eits_workspace_alignment(void);
size_t eits_workspace_handle_bytes(void);
size_t eits_workspace_handle_alignment(void);

/* Metadata pointers must already refer to valid typed CPU-accessible objects.
 * Address arithmetic and aliases are checked before metadata mutation or any
 * workspace dereference. Fresh failed binds preserve the zero initializer;
 * binding an already bound handle returns STATE and preserves that binding.
 * The complete available span must lie inside the approved reservation. On
 * RV32/RISC-V builds HOST_OWNED cannot bypass the target DDR gate. */
EitsError eits_workspace_bind(EitsWorkspaceHandle *handle,
                              EitsRuntimeWorkspace *workspace,
                              size_t available_bytes,
                              const EitsWorkspaceStorage *storage);

/* One cold initialization only after bind. All input/output intervals must be
 * outside the workspace and handle. Configuration/preflight rejection permits
 * retry while BOUND. Once subsystem initialization starts, any failure
 * quarantines the handle as FAILED; no command or ready pointer is published.
 * Controller initialization is last and its output is copied only on success.
 * No driver callback or physical actuation occurs here. */
EitsError eits_workspace_init(EitsWorkspaceHandle *handle,
                              const EitsWorkspaceInit *config,
                              EitsControllerOutput *controller_output);
bool eits_workspace_ready(const EitsWorkspaceHandle *handle);
EitsRuntimeWorkspace *eits_workspace_get(EitsWorkspaceHandle *handle);

#ifdef __cplusplus
}
#endif
#endif
