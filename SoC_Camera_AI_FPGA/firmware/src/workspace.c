#include "eits/workspace.h"

typedef struct { uintptr_t begin, end; } EitsWorkspaceSpan;

static bool span_from_address(uintptr_t address, size_t bytes,
                              EitsWorkspaceSpan *span) {
    if (!address || !bytes ||
#if SIZE_MAX > UINTPTR_MAX
        bytes > UINTPTR_MAX ||
#endif
        address > UINTPTR_MAX - (uintptr_t)bytes) return false;
    span->begin = address; span->end = address + (uintptr_t)bytes;
    return true;
}

static bool object_span(const void *object, size_t bytes, size_t alignment,
                         EitsWorkspaceSpan *span) {
    uintptr_t address = (uintptr_t)object;
    return alignment != 0u && address % alignment == 0u &&
           span_from_address(address, bytes, span);
}

static bool spans_overlap(EitsWorkspaceSpan a, EitsWorkspaceSpan b) {
    return a.begin < b.end && b.begin < a.end;
}

static bool span_contains(EitsWorkspaceSpan outer, EitsWorkspaceSpan inner) {
    return outer.begin <= inner.begin && inner.end <= outer.end;
}

static EitsError storage_preflight(const EitsWorkspaceStorage *storage,
                                   EitsWorkspaceSpan workspace,
                                   EitsWorkspaceSpan handle,
                                   uint32_t *required) {
    EitsWorkspaceSpan region, context;
    const uint32_t common = EITS_WORKSPACE_CPU_READ_WRITE |
        EITS_WORKSPACE_INITIALIZED | EITS_WORKSPACE_RESERVED |
        EITS_WORKSPACE_EXCLUSIVE;
    const uint32_t all = common | EITS_WORKSPACE_LINKER_APPROVED |
        EITS_WORKSPACE_BOOT_APPROVED;
    if (storage->kind == EITS_WORKSPACE_HOST_OWNED) {
#if defined(__riscv)
        return EITS_ERR_STATE;
#else
        *required = common;
#endif
    } else if (storage->kind == EITS_WORKSPACE_TARGET_DDR) {
#if EITS_ENABLE_TARGET_DDR_WORKSPACE
        *required = all;
#else
        return EITS_ERR_STATE;
#endif
    } else return EITS_ERR_CONFIG;
    if ((storage->properties & ~all) != 0u ||
        (storage->properties & *required) != *required ||
        !storage->reservation_id || !storage->authorize) return EITS_ERR_STATE;
    if (!span_from_address(storage->region_address, storage->region_bytes, &region) ||
        !span_contains(region, workspace)) return EITS_ERR_RANGE;
    if (storage->context == NULL) {
        if (storage->context_bytes != 0u) return EITS_ERR_RANGE;
    } else if (!object_span(storage->context, storage->context_bytes, 1u, &context) ||
               spans_overlap(context, workspace) || spans_overlap(context, handle))
        return EITS_ERR_RANGE;
    return EITS_OK;
}

static EitsError authorize_storage(const EitsWorkspaceStorage *storage,
                                   EitsWorkspaceSpan workspace,
                                   uint32_t required) {
    EitsError error = storage->authorize(storage->context, storage->kind,
                                        workspace.begin,
                                        (size_t)(workspace.end - workspace.begin),
                                        storage->reservation_id, required);
    return error == EITS_OK ? EITS_OK : EITS_ERR_STATE;
}

size_t eits_workspace_bytes(void) { return sizeof(EitsRuntimeWorkspace); }
size_t eits_workspace_alignment(void) { return _Alignof(EitsRuntimeWorkspace); }
size_t eits_workspace_handle_bytes(void) { return sizeof(EitsWorkspaceHandle); }
size_t eits_workspace_handle_alignment(void) { return _Alignof(EitsWorkspaceHandle); }

EitsError eits_workspace_bind(EitsWorkspaceHandle *handle,
                              EitsRuntimeWorkspace *workspace,
                              size_t available_bytes,
                              const EitsWorkspaceStorage *storage) {
    EitsWorkspaceSpan handle_span, workspace_span, storage_span;
    EitsError error;
    uint32_t required = 0u;
    if (!object_span(handle, sizeof(*handle), _Alignof(EitsWorkspaceHandle), &handle_span) ||
        !object_span(storage, sizeof(*storage), _Alignof(EitsWorkspaceStorage), &storage_span) ||
        !object_span(workspace, available_bytes, _Alignof(EitsRuntimeWorkspace), &workspace_span))
        return EITS_ERR_RANGE;
    if (available_bytes < sizeof(*workspace)) return EITS_ERR_CAPACITY;
    if (spans_overlap(handle_span, workspace_span) ||
        spans_overlap(storage_span, workspace_span) || spans_overlap(handle_span, storage_span))
        return EITS_ERR_RANGE;
    if (handle->lifecycle != EITS_WORKSPACE_UNBOUND || handle->workspace != NULL ||
        handle->available_bytes != 0u) return EITS_ERR_STATE;
    error = storage_preflight(storage, workspace_span, handle_span, &required);
    if (error != EITS_OK) return error;
    error = authorize_storage(storage, workspace_span, required);
    if (error != EITS_OK) return error;
    handle->workspace = workspace;
    handle->available_bytes = available_bytes;
    handle->storage = *storage;
    handle->lifecycle = EITS_WORKSPACE_BOUND;
    return EITS_OK;
}

EitsError eits_workspace_init(EitsWorkspaceHandle *handle,
                              const EitsWorkspaceInit *config,
                              EitsControllerOutput *controller_output) {
    EitsWorkspaceSpan handle_span, workspace_span, inputs[4], output, context;
    EitsWorkspaceInit init;
    EitsControllerOutput first_command;
    EitsRuntimeWorkspace *workspace;
    EitsError error;
    uint32_t required = 0u;
    size_t i, j;
    if (!object_span(handle, sizeof(*handle), _Alignof(EitsWorkspaceHandle), &handle_span))
        return EITS_ERR_RANGE;
    if (handle->lifecycle != EITS_WORKSPACE_BOUND) return EITS_ERR_STATE;
    workspace = handle->workspace;
    if (!object_span(workspace, handle->available_bytes, _Alignof(EitsRuntimeWorkspace), &workspace_span) ||
        handle->available_bytes < sizeof(*workspace) || spans_overlap(handle_span, workspace_span))
        return EITS_ERR_RANGE;
    if (!object_span(config, sizeof(*config), _Alignof(EitsWorkspaceInit), &inputs[0]) ||
        !object_span(controller_output, sizeof(*controller_output), _Alignof(EitsControllerOutput), &output) ||
        spans_overlap(inputs[0], workspace_span) || spans_overlap(inputs[0], handle_span) ||
        spans_overlap(output, workspace_span) || spans_overlap(output, handle_span) ||
        spans_overlap(output, inputs[0])) return EITS_ERR_RANGE;
    init = *config;
    if (!init.line_count || init.line_count > EITS_MAX_LINES) return EITS_ERR_CONFIG;
    if (!object_span(init.package, sizeof(*init.package), _Alignof(EitsPackageIdentity), &inputs[1]) ||
        !object_span(init.controller, sizeof(*init.controller), _Alignof(EitsControllerConfig), &inputs[2]) ||
        !object_span(init.lines, init.line_count * sizeof(*init.lines), _Alignof(EitsLineConfig), &inputs[3]))
        return EITS_ERR_RANGE;
    for (i = 0u; i < 4u; ++i) {
        if (spans_overlap(inputs[i], workspace_span) || spans_overlap(inputs[i], handle_span) ||
            spans_overlap(inputs[i], output)) return EITS_ERR_RANGE;
        for (j = 0u; j < i; ++j)
            if (spans_overlap(inputs[i], inputs[j])) return EITS_ERR_RANGE;
    }
    if (handle->storage.context != NULL) {
        if (!object_span(handle->storage.context, handle->storage.context_bytes, 1u, &context) ||
            spans_overlap(context, output)) return EITS_ERR_RANGE;
        for (i = 0u; i < 4u; ++i)
            if (spans_overlap(context, inputs[i])) return EITS_ERR_RANGE;
    }
    error = storage_preflight(&handle->storage, workspace_span, handle_span, &required);
    if (error != EITS_OK) return error;
    error = eits_controller_config_validate(init.controller);
    if (error != EITS_OK) return error;
    error = authorize_storage(&handle->storage, workspace_span, required);
    if (error != EITS_OK) return error;

    /* Only here may workspace bytes be accessed. Existing initializer return
     * values decide validity; no private lane/scheduler validation is copied. */
    handle->lifecycle = EITS_WORKSPACE_INITIALIZING;
    error = eits_scheduler_init(&workspace->scheduler, init.event_rate_per_second,
                                init.event_burst, init.now_us);
    if (error == EITS_OK)
        error = eits_lane_init(&workspace->lanes, init.camera_epoch, init.lines, init.line_count);
    if (error != EITS_OK) {
        handle->lifecycle = EITS_WORKSPACE_FAILED;
        return error;
    }
    eits_frame_ledger_init(&workspace->frames, init.package, init.camera_epoch);
    eits_evidence_init(&workspace->evidence);
    eits_event_queue_init(&workspace->events);
    error = eits_controller_init(&workspace->controller, init.controller, init.now_us, &first_command);
    if (error != EITS_OK) {
        handle->lifecycle = EITS_WORKSPACE_FAILED;
        return error;
    }
    *controller_output = first_command;
    handle->lifecycle = EITS_WORKSPACE_READY;
    return EITS_OK;
}

bool eits_workspace_ready(const EitsWorkspaceHandle *handle) {
    return handle != NULL && handle->lifecycle == EITS_WORKSPACE_READY &&
           handle->workspace != NULL;
}

EitsRuntimeWorkspace *eits_workspace_get(EitsWorkspaceHandle *handle) {
    return eits_workspace_ready(handle) ? handle->workspace : NULL;
}
