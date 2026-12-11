/*
 * bsp/ae350_soc.h - SoC map of the Gowin RiscV_AE350 hard core on the Sipeed
 * Tang Mega 138K Pro Dock (EyeInTheSky_Next smoke-test profile, V0).
 *
 * Adapted from the proven predecessor BSP
 *   ICDC/EyeInTheSky/Software/Firmware/AE350/bsp/ae350_soc.h
 * (that BSP ran on this very board). What changed:
 *   - NEW clock profile: AHB = APB = 50 MHz (the old reference used 100 MHz).
 *     The core (mcycle) is still 800 MHz.
 *   - EXTS (extended AHB32) slot macros for ENGINE / SYS / CAM, taken from
 *     hardware/fpga/soc/ENGINE_CSR_V0.md section 1.
 *   - mmio_rd32/mmio_wr32 + cpu_cycles helpers, with a HOST_TEST hook so the
 *     driver and main flow can be run against a software mock on the host.
 * Values marked [BOARD] were confirmed on the board by the predecessor demo.
 */
#ifndef BSP_AE350_SOC_H
#define BSP_AE350_SOC_H

#include <stdint.h>

/* ---------------- clocks ---------------- */
#define AE350_CPU_CLK_HZ    800000000u  /* hard core A25; mcycle counts at this clock */
#define AE350_AHB_CLK_HZ    50000000u   /* NEW profile (old reference: 100 MHz) */
#define AE350_APB_CLK_HZ    50000000u   /* = UCLK of ATCUART100 (inference, see uart.c) */

/* ---------------- memory map ---------------- */
#define AE350_DDR_BASE      0x00000000u /* V0: terminator that answers ERROR; V1: DDR3 bridge */
#define AE350_FLASH_BASE    0x80000000u /* [BOARD] XIP, CPU sees physical flash offset 0x600000 */
#define AE350_ILM_BASE      0xA0000000u /* [BOARD] 64 KiB */
#define AE350_DLM_BASE      0xA0200000u /* [BOARD] 64 KiB: .data/.bss/stack */
#define AE350_DLM_SIZE      0x00010000u

/* ---------------- interrupt / timer ---------------- */
#define AE350_PLIC_BASE     0xE4000000u /* NCEPLIC100; EXT_INT[0] = engine IRQ (unused in V0: polling) */
#define AE350_PLMT_BASE     0xE6000000u

/* ---------------- EXTS: extended AHB32 (ENGINE_CSR_V0.md section 1) ----------------
 * 32-bit aligned, NONSEQ, SINGLE accesses ONLY. Anything else (byte/half access,
 * address outside a slot, write to a RO register) is answered with AHB ERROR. */
#define AE350_EXTS_BASE         0xE8000000u
#define AE350_EXTS_SLOT_SIZE    0x00010000u /* 64 KiB per slot */
#define AE350_EXTS_ENGINE_BASE  (AE350_EXTS_BASE + 0u * AE350_EXTS_SLOT_SIZE) /* 0xE8000000 */
#define AE350_EXTS_SYS_BASE     (AE350_EXTS_BASE + 1u * AE350_EXTS_SLOT_SIZE) /* 0xE8010000 */
#define AE350_EXTS_CAM_BASE     (AE350_EXTS_BASE + 2u * AE350_EXTS_SLOT_SIZE) /* 0xE8020000, V1 */

/* ---------------- APB peripherals (MUG1029 Table 3-1) ---------------- */
#define AE350_SMU_BASE      0xF0100000u
#define AE350_UART1_BASE    0xF0200000u /* NOT instantiated in the current IP (ENABLE_UART1=false) */
#define AE350_UART2_BASE    0xF0300000u /* [BOARD] TXD = U16, RXD = V16 */
#define AE350_PIT_BASE      0xF0400000u
#define AE350_WDT_BASE      0xF0500000u
#define AE350_RTC_BASE      0xF0600000u
#define AE350_GPIO_BASE     0xF0700000u /* ATCGPIO100; not used by the V0 smoke test (LEDs go through SYS.LED) */

/* ---------------- MMIO accessors + cycle counter ----------------
 * Every access is one volatile 32-bit load/store: byte/half accesses to the
 * EXTS slots would be answered with ERROR. */
#ifdef HOST_TEST
/* Host build: the test harness (tests/mock_hw.c) provides these. */
uint32_t eits_mock_rd32(uint32_t addr);
void     eits_mock_wr32(uint32_t addr, uint32_t val);
uint32_t eits_mock_cycles(void);
void     eits_mock_wait_until(uint32_t deadline);

static inline uint32_t mmio_rd32(uint32_t addr)               { return eits_mock_rd32(addr); }
static inline void     mmio_wr32(uint32_t addr, uint32_t val) { eits_mock_wr32(addr, val); }
static inline uint32_t cpu_cycles(void)                       { return eits_mock_cycles(); }
static inline void     cpu_wait_until(uint32_t deadline)      { eits_mock_wait_until(deadline); }
#else
static inline uint32_t mmio_rd32(uint32_t addr)
{
    return *(volatile uint32_t *)(uintptr_t)addr;
}

static inline void mmio_wr32(uint32_t addr, uint32_t val)
{
    *(volatile uint32_t *)(uintptr_t)addr = val;
}

/* mcycle (low 32 bits): 800 MHz -> wraps every 5.37 s; always use differences. */
static inline uint32_t cpu_cycles(void)
{
    uint32_t v;
    __asm__ volatile("csrr %0, mcycle" : "=r"(v));
    return v;
}

/*
 * Busy-wait until mcycle reaches `deadline` (wrap-safe, window < 2^31 cycles).
 * Bounded: one pass takes at least 3 cycles, so d/2 passes always cover d cycles
 * when mcycle runs; if mcycle is frozen (counter inhibited) the loop still ends
 * after ~1.5 d cycles instead of hanging the firmware.
 */
static inline void cpu_wait_until(uint32_t deadline)
{
    int32_t d = (int32_t)(deadline - cpu_cycles());

    if (d <= 0)
        return;
    for (uint32_t n = (uint32_t)d / 2u + 16u; n != 0u; n--) {
        if ((int32_t)(cpu_cycles() - deadline) >= 0)
            return;
    }
}

/* M-mode external interrupt enable (kept from the predecessor BSP; V0 polls). */
static inline void cpu_irq_enable(void)
{
    uint32_t v = 1u << 11;                       /* mie.MEIE */
    __asm__ volatile("csrs mie, %0" :: "r"(v));
    v = 1u << 3;                                 /* mstatus.MIE */
    __asm__ volatile("csrs mstatus, %0" :: "r"(v));
}

static inline void cpu_irq_disable(void)
{
    uint32_t v = 1u << 3;
    __asm__ volatile("csrc mstatus, %0" :: "r"(v));
}
#endif /* HOST_TEST */

static inline void cpu_wait_cycles(uint32_t n)
{
    cpu_wait_until(cpu_cycles() + n);
}

#endif /* BSP_AE350_SOC_H */
