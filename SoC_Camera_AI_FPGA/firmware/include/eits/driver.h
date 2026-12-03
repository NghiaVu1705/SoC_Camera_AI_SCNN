#ifndef EITS_DRIVER_H
#define EITS_DRIVER_H
#include "eits/runtime.h"

/* The new RTL/AE350 physical ABI, MMIO base and SPI wiring are not frozen.
 * Default builds are deliberately incapable of physical register writes. */
#ifndef EITS_ENABLE_PHYSICAL_MMIO
#define EITS_ENABLE_PHYSICAL_MMIO 0
#endif
#if EITS_ENABLE_PHYSICAL_MMIO
#error "Physical MMIO requires a separately reviewed RTL ABI, base, pin map and board activation"
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint64_t sequence;
    uint32_t config_epoch;
    bool quiescent, psum_owned, weight_owned, temporal_transaction_closed;
} EitsSafeBoundary;
typedef EitsError (*EitsSubmitJobFn)(void *context, const EitsJob *job);
typedef EitsError (*EitsRequestLampFn)(void *context, const EitsLampCommand *command);
typedef EitsError (*EitsReadBoundaryFn)(void *context, EitsSafeBoundary *boundary);
typedef struct {
    void *context;
    EitsSubmitJobFn submit_job;
    EitsRequestLampFn request_demo_lamp;
    EitsReadBoundaryFn read_boundary;
    bool host_adapter;
} EitsAbstractDriver;

/* Explicit calls only. Missing bindings fail without side effects. These are
 * capability callbacks, not guessed register offsets or direct host inference. */
EitsError eits_driver_submit(const EitsAbstractDriver *driver, const EitsJob *job);
EitsError eits_driver_request_demo_lamp(const EitsAbstractDriver *driver, const EitsLampCommand *command);
EitsError eits_driver_safe_boundary(const EitsAbstractDriver *driver, uint32_t config_epoch,
                                   uint64_t previous_sequence, EitsSafeBoundary *boundary);

#ifdef __cplusplus
}
#endif
#endif
