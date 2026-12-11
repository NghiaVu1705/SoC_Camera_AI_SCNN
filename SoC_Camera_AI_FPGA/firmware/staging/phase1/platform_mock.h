#ifndef EITS_PHASE1_PLATFORM_MOCK_H
#define EITS_PHASE1_PLATFORM_MOCK_H
#include "platform_hal.h"

typedef enum {
    EITS_P1_MOCK_FAIL_NONE = 0, EITS_P1_MOCK_FAIL_CLOCK,
    EITS_P1_MOCK_FAIL_IRQ_MASK, EITS_P1_MOCK_FAIL_IRQ_ENABLE, EITS_P1_MOCK_FAIL_ACK,
    EITS_P1_MOCK_FAIL_CLEAN, EITS_P1_MOCK_FAIL_INVALIDATE, EITS_P1_MOCK_FAIL_FENCE,
    EITS_P1_MOCK_FAIL_START, EITS_P1_MOCK_FAIL_QUIESCE
} EitsP1MockFailure;
typedef struct {
    uint64_t now_us;
    uint64_t cache_cost_us;
    uint32_t registers[4];
    uint32_t starts, quiesces, cleans, invalidates, fences, acks;
    bool irq_enabled;
    EitsP1MockFailure failure;
    char order[128];
    size_t order_size;
} EitsP1Mock;

/* Mock tokens are 0..3 array indices, never physical addresses. Start copies
 * HOST RAM synchronously; caller invokes the trusted completion separately.
 * This intentionally does not model AE350 caches/DDR/IRQ or device timing. */
EitsP1Hal eits_p1_mock_hal(EitsP1Mock *);
#endif
