#include "platform_mock.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

typedef struct {
    EitsP1Platform platform;
    EitsP1Mock mock;
    EitsP1Hal hal;
    EitsP1Dma dma;
    EitsP1Completion completion;
    uint8_t source[64], destination[64], candidate[32];
} Fixture;

static void fixture(Fixture *f) {
    size_t i;
    memset(f, 0, sizeof *f);
    f->candidate[0] = 7;
    f->hal = eits_p1_mock_hal(&f->mock);
    assert(eits_p1_init(&f->platform, &f->hal, f->candidate, 1) == EITS_P1_OK);
    f->dma.abi_version = EITS_PHASE1_ABI_VERSION;
    f->dma.epoch = 1;
    memcpy(f->dma.candidate_id, f->candidate, 32);
    f->dma.sequence = 1;
    f->dma.frame_id = 99;
    f->dma.source.data = f->source;
    f->dma.source.capacity = sizeof f->source;
    f->dma.source.lease_id = 11;
    f->dma.destination.data = f->destination;
    f->dma.destination.capacity = sizeof f->destination;
    f->dma.destination.lease_id = 12;
    f->dma.bytes = 32;
    f->dma.timeout_us = 100;
    f->completion.abi_version = EITS_PHASE1_ABI_VERSION;
    f->completion.epoch = 1;
    memcpy(f->completion.candidate_id, f->candidate, 32);
    f->completion.sequence = 1;
    f->completion.frame_id = 99;
    f->completion.transferred_bytes = 32;
    for (i = 0; i < sizeof f->source; ++i) f->source[i] = (uint8_t)i;
}
static void happy_order_release(void) {
    Fixture f; fixture(&f);
    f.mock.order_size = 0; f.mock.order[0] = '\0';
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_OK);
    assert(!f.platform.published && f.platform.state == EITS_P1_RUNNING);
    assert(strcmp(f.mock.order, "MCCFDE") == 0);
    f.mock.now_us = 50;
    assert(eits_p1_complete(&f.platform, &f.completion) == EITS_P1_OK);
    assert(strcmp(f.mock.order, "MCCFDEMAIF") == 0);
    assert(f.platform.published && !f.mock.irq_enabled);
    assert(memcmp(f.source, f.destination, 32) == 0);
    assert(eits_p1_release_result(&f.platform, 1, 1, 12) == EITS_P1_OK);
    assert(!f.platform.published && !f.platform.active.source.data);
}
static void hold_without_binding(void) {
    Fixture f; EitsP1Platform p = {0}; fixture(&f);
    f.hal.host_adapter = false;
    assert(eits_p1_init(&p, &f.hal, f.candidate, 1) == EITS_P1_HOLD);
    assert(p.state == EITS_P1_COLD);
    f.hal.host_adapter = true; f.hal.cache = NULL;
    assert(eits_p1_init(&p, &f.hal, f.candidate, 1) == EITS_P1_HOLD);
}
static void cold_invalid_inputs(void) {
    Fixture f; EitsP1Platform p = {0}; uint8_t zero[32] = {0}; fixture(&f);
    assert(eits_p1_init(&p, &f.hal, zero, 1) == EITS_P1_INPUT);
    assert(eits_p1_init(&p, &f.hal, f.candidate, 0) == EITS_P1_INPUT);
    assert(eits_p1_init(&f.platform, &f.hal, f.candidate, 1) == EITS_P1_STATE);
    assert(eits_p1_submit(NULL, &f.dma) == EITS_P1_INPUT);
    assert(eits_p1_complete(&f.platform, NULL) == EITS_P1_INPUT);
}
static void identity_reject_before_side_effect(void) {
    Fixture f; size_t i;
    for (i = 0; i < 5; ++i) {
        fixture(&f);
        if (i == 0) ++f.dma.epoch;
        if (i == 1) ++f.dma.abi_version;
        if (i == 2) ++f.dma.candidate_id[0];
        if (i == 3) f.dma.frame_id = 0;
        if (i == 4) f.dma.sequence = 0;
        assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_STALE);
        assert(f.mock.starts == 0 && f.mock.cleans == 0);
    }
}
static void range_and_overlap_reject(void) {
    Fixture f; size_t i;
    for (i = 0; i < 7; ++i) {
        fixture(&f);
        if (i == 0) f.dma.bytes = 0;
        if (i == 1) f.dma.source_offset = SIZE_MAX;
        if (i == 2) f.dma.destination_offset = 63;
        if (i == 3) f.dma.destination.lease_id = 11;
        if (i == 4) f.dma.source.data = NULL;
        if (i == 5) f.dma.timeout_us = 0;
        if (i == 6) f.dma.destination.data = f.source + 8;
        assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_RANGE);
        assert(f.mock.starts == 0);
    }
}
static void boundary_offsets(void) {
    Fixture f; fixture(&f);
    f.dma.source_offset = 32; f.dma.destination_offset = 32;
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_OK);
    assert(eits_p1_complete(&f.platform, &f.completion) == EITS_P1_OK);
    assert(memcmp(f.source + 32, f.destination + 32, 32) == 0);
}
static void stale_completion_has_no_side_effect(void) {
    Fixture f; EitsP1Completion c; size_t i; fixture(&f);
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_OK);
    for (i = 0; i < 5; ++i) {
        c = f.completion;
        if (i == 0) ++c.epoch;
        if (i == 1) ++c.sequence;
        if (i == 2) ++c.frame_id;
        if (i == 3) ++c.candidate_id[0];
        if (i == 4) ++c.abi_version;
        assert(eits_p1_complete(&f.platform, &c) == EITS_P1_STALE);
        assert(f.platform.state == EITS_P1_RUNNING && !f.platform.published);
        assert(f.mock.invalidates == 0 && f.mock.acks == 0);
    }
}
static void duplicate_and_busy_reject(void) {
    Fixture f; fixture(&f);
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_OK);
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_STATE);
    assert(eits_p1_complete(&f.platform, &f.completion) == EITS_P1_OK);
    assert(eits_p1_complete(&f.platform, &f.completion) == EITS_P1_STATE);
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_STATE);
    assert(f.mock.starts == 1 && f.mock.invalidates == 1);
}
static void partial_and_error_do_not_publish(void) {
    Fixture f; size_t i;
    for (i = 0; i < 3; ++i) {
        fixture(&f); assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_OK);
        if (i == 0) f.completion.transferred_bytes = 31;
        if (i == 1) f.completion.transferred_bytes = 33;
        if (i == 2) f.completion.result = EITS_P1_IO;
        assert(eits_p1_complete(&f.platform, &f.completion) == (i == 2 ? EITS_P1_IO : EITS_P1_PARTIAL));
        assert(!f.platform.published && f.platform.state == EITS_P1_FAULT);
        assert(f.platform.active.destination.data == f.destination);
    }
}
static void deadline_boundary(void) {
    Fixture f; fixture(&f); assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_OK);
    f.mock.now_us = 99;
    assert(eits_p1_poll_timeout(&f.platform) == EITS_P1_OK);
    f.mock.now_us = 100;
    assert(eits_p1_complete(&f.platform, &f.completion) == EITS_P1_TIMEOUT);
    assert(!f.platform.published);
}
static void timeout_recovery_needs_quiescence(void) {
    Fixture f; fixture(&f); assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_OK);
    f.mock.now_us = 100;
    assert(eits_p1_poll_timeout(&f.platform) == EITS_P1_TIMEOUT);
    f.mock.failure = EITS_P1_MOCK_FAIL_QUIESCE;
    assert(eits_p1_recover(&f.platform) == EITS_P1_IO);
    assert(f.platform.epoch == 1 && f.platform.active.destination.data == f.destination);
    f.mock.failure = EITS_P1_MOCK_FAIL_NONE;
    assert(eits_p1_recover(&f.platform) == EITS_P1_OK);
    assert(f.platform.epoch == 2 && !f.platform.active.destination.data);
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_STALE);
    f.dma.epoch = 2; f.dma.sequence = 2;
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_OK);
    assert(eits_p1_complete(&f.platform, &f.completion) == EITS_P1_STALE);
}
static void submit_callback_failures_retain_lease(void) {
    Fixture f; EitsP1MockFailure errors[] = {EITS_P1_MOCK_FAIL_IRQ_MASK, EITS_P1_MOCK_FAIL_CLEAN,
        EITS_P1_MOCK_FAIL_FENCE, EITS_P1_MOCK_FAIL_START, EITS_P1_MOCK_FAIL_IRQ_ENABLE};
    size_t i;
    for (i = 0; i < sizeof errors / sizeof errors[0]; ++i) {
        fixture(&f); f.mock.failure = errors[i];
        assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_IO);
        assert(f.platform.state == EITS_P1_FAULT && !f.platform.published);
        assert(f.platform.active.destination.data == f.destination);
        f.mock.failure = EITS_P1_MOCK_FAIL_NONE;
        assert(eits_p1_recover(&f.platform) == EITS_P1_OK);
        assert(f.mock.quiesces == 1);
    }
}
static void complete_callback_failures_never_publish(void) {
    Fixture f; EitsP1MockFailure errors[] = {EITS_P1_MOCK_FAIL_IRQ_MASK, EITS_P1_MOCK_FAIL_ACK,
        EITS_P1_MOCK_FAIL_INVALIDATE, EITS_P1_MOCK_FAIL_FENCE};
    size_t i;
    for (i = 0; i < sizeof errors / sizeof errors[0]; ++i) {
        fixture(&f); assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_OK);
        f.mock.failure = errors[i];
        assert(eits_p1_complete(&f.platform, &f.completion) == EITS_P1_IO);
        assert(!f.platform.published && f.platform.state == EITS_P1_FAULT);
    }
}
static void clock_failure_and_backward_fault(void) {
    Fixture f; fixture(&f); f.mock.now_us = 50;
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_OK);
    f.mock.now_us = 49;
    assert(eits_p1_poll_timeout(&f.platform) == EITS_P1_RANGE);
    assert(!f.platform.published);
    fixture(&f); f.mock.failure = EITS_P1_MOCK_FAIL_CLOCK;
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_IO);
}
static void deadline_addition_overflow(void) {
    Fixture f; fixture(&f); f.mock.now_us = UINT64_MAX - 10;
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_RANGE);
    assert(f.mock.starts == 0 && f.platform.state == EITS_P1_READY);
}
static void callback_time_cannot_publish_late(void) {
    Fixture f; fixture(&f); f.mock.cache_cost_us = 50;
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_TIMEOUT);
    assert(f.mock.starts == 0 && !f.platform.published);
    fixture(&f); assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_OK);
    f.mock.now_us = 99; f.mock.cache_cost_us = 1;
    assert(eits_p1_complete(&f.platform, &f.completion) == EITS_P1_TIMEOUT);
    assert(!f.platform.published && f.platform.active.destination.data == f.destination);
}
static void epoch_overflow_cannot_reset(void) {
    Fixture f; fixture(&f); f.platform.epoch = UINT32_MAX; f.dma.epoch = UINT32_MAX;
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_OK);
    f.mock.now_us = 100;
    assert(eits_p1_poll_timeout(&f.platform) == EITS_P1_TIMEOUT);
    assert(eits_p1_recover(&f.platform) == EITS_P1_RANGE);
    assert(f.mock.quiesces == 0 && f.platform.active.destination.data == f.destination);
}
static void result_release_identity_and_sequence(void) {
    Fixture f; fixture(&f);
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_OK);
    assert(eits_p1_complete(&f.platform, &f.completion) == EITS_P1_OK);
    assert(eits_p1_release_result(&f.platform, 2, 1, 12) == EITS_P1_STALE);
    assert(eits_p1_release_result(&f.platform, 1, 2, 12) == EITS_P1_STALE);
    assert(eits_p1_release_result(&f.platform, 1, 1, 13) == EITS_P1_STALE);
    assert(f.platform.published);
    assert(eits_p1_release_result(&f.platform, 1, 1, 12) == EITS_P1_OK);
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_STALE);
    f.dma.sequence = 2;
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_OK);
}
static void mock_register_contract(void) {
    Fixture f; uint32_t value = 0; fixture(&f);
    assert(eits_p1_write_mock_register(&f.platform, 3, UINT32_MAX) == EITS_P1_OK);
    assert(eits_p1_read_mock_register(&f.platform, 3, &value) == EITS_P1_OK && value == UINT32_MAX);
    assert(eits_p1_write_mock_register(&f.platform, 4, 1) == EITS_P1_RANGE);
    assert(eits_p1_submit(&f.platform, &f.dma) == EITS_P1_OK);
    assert(eits_p1_write_mock_register(&f.platform, 0, 1) == EITS_P1_STATE);
}

int main(void) {
    struct { const char *name; void (*test)(void); } tests[] = {
        {"happy_order_release", happy_order_release}, {"hold_without_binding", hold_without_binding},
        {"cold_invalid_inputs", cold_invalid_inputs}, {"identity_reject", identity_reject_before_side_effect},
        {"range_overlap", range_and_overlap_reject}, {"boundary_offsets", boundary_offsets},
        {"stale_completion", stale_completion_has_no_side_effect}, {"duplicate_busy", duplicate_and_busy_reject},
        {"partial_error", partial_and_error_do_not_publish}, {"deadline_boundary", deadline_boundary},
        {"timeout_quiescence", timeout_recovery_needs_quiescence}, {"submit_failures", submit_callback_failures_retain_lease},
        {"complete_failures", complete_callback_failures_never_publish}, {"clock_fault", clock_failure_and_backward_fault},
        {"deadline_overflow", deadline_addition_overflow}, {"epoch_overflow", epoch_overflow_cannot_reset},
        {"callback_time", callback_time_cannot_publish_late},
        {"release_identity", result_release_identity_and_sequence}, {"mock_registers", mock_register_contract}
    };
    size_t i;
    for (i = 0; i < sizeof tests / sizeof tests[0]; ++i) {
        tests[i].test();
        printf("PASS HOST %s\n", tests[i].name);
    }
    printf("HOST-only: %zu lifecycle scenarios; native/boot/board HOLD\n", sizeof tests / sizeof tests[0]);
    return 0;
}
