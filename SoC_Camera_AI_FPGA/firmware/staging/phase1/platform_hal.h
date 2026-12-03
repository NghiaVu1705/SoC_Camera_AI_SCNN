#ifndef EITS_PHASE1_PLATFORM_HAL_H
#define EITS_PHASE1_PLATFORM_HAL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* HOST-only proposal. No physical register address, startup or linker binding. */
#define EITS_PHASE1_ABI_VERSION UINT32_C(1)
#ifndef EITS_PHASE1_ENABLE_PHYSICAL_MMIO
#define EITS_PHASE1_ENABLE_PHYSICAL_MMIO 0
#endif
#if EITS_PHASE1_ENABLE_PHYSICAL_MMIO
#error "Phase1 is HOST-only; exact BSP/ABI/revision and board activation are required"
#endif

typedef enum {
    EITS_P1_OK = 0, EITS_P1_INPUT, EITS_P1_STATE, EITS_P1_STALE, EITS_P1_IO,
    EITS_P1_RANGE, EITS_P1_TIMEOUT, EITS_P1_PARTIAL, EITS_P1_HOLD
} EitsP1Error;
typedef enum {
    EITS_P1_COLD = 0, EITS_P1_READY, EITS_P1_RUNNING, EITS_P1_DONE, EITS_P1_FAULT
} EitsP1State;
typedef enum { EITS_P1_CACHE_CLEAN = 1, EITS_P1_CACHE_INVALIDATE = 2 } EitsP1CacheOp;

/* Actual HOST typed byte arrays owned by the caller for the full lease lifetime.
 * Buffer bounds are asserted capabilities; never deserialize them from a graph.
 * Completion alone does not release a buffer for reuse. */
typedef struct {
    uint8_t *data;
    size_t capacity;
    uint64_t lease_id;
} EitsP1Buffer;
typedef struct {
    uint32_t abi_version, epoch;
    uint8_t candidate_id[32];
    uint64_t sequence, frame_id;
    EitsP1Buffer source, destination;
    size_t source_offset, destination_offset;
    uint32_t bytes;
    uint64_t timeout_us;
} EitsP1Dma;
typedef struct {
    uint32_t abi_version, epoch;
    uint8_t candidate_id[32];
    uint64_t sequence, frame_id;
    uint32_t transferred_bytes;
    EitsP1Error result;
} EitsP1Completion;
/* Only a trusted DMA/IRQ adapter may supply completion. An OK full transfer
 * asserts that all writes are finished and no later DMA write can occur for
 * this descriptor. Identity and byte count alone do not establish that fact. */

typedef EitsP1Error (*EitsP1ClockFn)(void *, uint64_t *);
typedef EitsP1Error (*EitsP1MmioReadFn)(void *, uint32_t logical_token, uint32_t *);
typedef EitsP1Error (*EitsP1MmioWriteFn)(void *, uint32_t logical_token, uint32_t);
typedef EitsP1Error (*EitsP1IrqEnableFn)(void *, bool);
typedef EitsP1Error (*EitsP1IrqAckFn)(void *);
typedef EitsP1Error (*EitsP1CacheFn)(void *, EitsP1CacheOp, uint8_t *, size_t);
typedef EitsP1Error (*EitsP1FenceFn)(void *);
typedef EitsP1Error (*EitsP1DmaStartFn)(void *, const EitsP1Dma *);
/* OK means all prior DMA writes have quiesced, including failed/partial starts.
 * The caller must retain buffers on failure; epoch changes are not quiescence. */
typedef EitsP1Error (*EitsP1DmaQuiesceFn)(void *);

typedef struct {
    void *context;
    bool host_adapter;
    EitsP1ClockFn clock_us;
    EitsP1MmioReadFn mmio_read;
    EitsP1MmioWriteFn mmio_write;
    EitsP1IrqEnableFn irq_enable;
    EitsP1IrqAckFn irq_ack;
    EitsP1CacheFn cache;
    EitsP1FenceFn fence;
    EitsP1DmaStartFn dma_start;
    EitsP1DmaQuiesceFn dma_quiesce;
} EitsP1Hal;
typedef struct {
    EitsP1Hal hal;
    EitsP1State state;
    uint8_t candidate_id[32];
    uint32_t epoch;
    uint64_t last_sequence, last_clock_us, deadline_us;
    EitsP1Dma active;
    EitsP1Error fault;
    bool published;
} EitsP1Platform;

/* One serialized trusted caller; callbacks must not reenter this object.
 * Init requires a zero-initialized COLD object and valid typed HOST storage.
 * Tokens identify mock registers only; there is no default register mapping. */
EitsP1Error eits_p1_init(EitsP1Platform *, const EitsP1Hal *, const uint8_t candidate_id[32], uint32_t epoch);
EitsP1Error eits_p1_read_mock_register(EitsP1Platform *, uint32_t logical_token, uint32_t *);
EitsP1Error eits_p1_write_mock_register(EitsP1Platform *, uint32_t logical_token, uint32_t);
EitsP1Error eits_p1_submit(EitsP1Platform *, const EitsP1Dma *);
EitsP1Error eits_p1_complete(EitsP1Platform *, const EitsP1Completion *);
EitsP1Error eits_p1_poll_timeout(EitsP1Platform *);
EitsP1Error eits_p1_release_result(EitsP1Platform *, uint32_t epoch, uint64_t sequence, uint64_t destination_lease);
EitsP1Error eits_p1_recover(EitsP1Platform *);

#endif
