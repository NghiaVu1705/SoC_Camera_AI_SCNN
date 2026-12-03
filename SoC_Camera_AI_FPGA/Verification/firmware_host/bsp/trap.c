/*
 * bsp/trap.c - M-mode trap dispatcher (called from bsp/start.S:trap_entry).
 *
 * Adapted from the predecessor BSP: the PLIC/SNNA interrupt path is gone (V0
 * polls, mstatus.MIE and mie are 0, so no interrupt can arrive). Any synchronous
 * exception - typically a load/store access fault from an EXTS bus ERROR such as
 * a byte access, an address outside the slots or a write to a RO register - is
 * recorded and REPORTED on UART2, then the core stops. The report repeats every
 * second so a terminal opened late still sees it.
 *
 *   TRAP: mcause=0x00000005 mepc=0x80001234 mtval=0xe8000034
 * mcause 5 = load access fault, 7 = store access fault, 2 = illegal instruction.
 */
#include <stdint.h>
#include "ae350_soc.h"
#include "console.h"

volatile uint32_t g_trap_mcause;
volatile uint32_t g_trap_mepc;
volatile uint32_t g_trap_mtval;

#define MCAUSE_IRQ_BIT  0x80000000u

void trap_handler_c(uint32_t mcause, uint32_t mepc);

void trap_handler_c(uint32_t mcause, uint32_t mepc)
{
    uint32_t mtval;

    __asm__ volatile("csrr %0, mtval" : "=r"(mtval));

    if (mcause & MCAUSE_IRQ_BIT)
        return;                                 /* spurious interrupt: nothing is enabled, ignore */

    g_trap_mcause = mcause;
    g_trap_mepc   = mepc;
    g_trap_mtval  = mtval;

    for (;;) {
        con_printf("TRAP: mcause=0x%08x mepc=0x%08x mtval=0x%08x\n", PU(mcause), PU(mepc), PU(mtval));
        cpu_wait_cycles(AE350_CPU_CLK_HZ);
    }
}
