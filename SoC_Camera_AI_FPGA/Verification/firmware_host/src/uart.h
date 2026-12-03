/*
 * uart.h - UART2 driver (Andes ATCUART100, 16550-style) for the V0 smoke test.
 *
 * Base 0xF0300000, TX = U16, RX = V16 [BOARD]. Registers are the 16550 set
 * shifted by +0x20, plus OSCR (oversampling control) at +0x14 - exactly as in
 * the proven predecessor driver (ICDC/.../src/drivers/uart.c); the programming
 * order OSCR -> LCR(DLAB) -> DLL/DLM -> LCR(8N1) -> FCR is kept.
 *
 *   baud = UCLK / (OSC * DIV)          OSC in 8..31 (OSCR[4:0]), DIV in 1..65535
 *
 * UCLK is ASSUMED to be the APB clock (50 MHz in the new profile). The IP is an
 * encrypted netlist with no separate UART clock port, so this is an inference
 * (the predecessor's source says the same), not a measurement. If the log is
 * garbled on the first power-up try, rebuild with
 *     make EITS_UART_UCLK_HZ=100000000      (old 100 MHz profile)
 * or, if the OSCR write turns out to be ignored (oversample stuck at 16):
 *     make EITS_UART_FORCE_OSC=16 EITS_UART_FORCE_DIV=27     (+0.47 % error)
 */
#ifndef EITS_UART_H
#define EITS_UART_H

#include <stdint.h>
#include "ae350_soc.h"

#ifndef EITS_UART_UCLK_HZ
#define EITS_UART_UCLK_HZ  AE350_APB_CLK_HZ
#endif
#define EITS_UART_BAUD     115200u

/* Optional manual override of the (OSC, DIV) pair; 0 = automatic search. */
#ifndef EITS_UART_FORCE_OSC
#define EITS_UART_FORCE_OSC 0u
#endif
#ifndef EITS_UART_FORCE_DIV
#define EITS_UART_FORCE_DIV 0u
#endif

typedef struct {
    uint32_t uclk_hz;     /* assumed UART clock */
    uint32_t baud;        /* requested baud rate */
    uint32_t osc;         /* OSCR value written */
    uint32_t div;         /* divisor latch value written */
    uint32_t actual_hz;   /* resulting baud rate, rounded to Hz */
    int32_t  err_ppm;     /* (actual - requested) / requested, in ppm */
} uart_cfg_t;

/*
 * Pure function (host-testable): choose OSC in 8..31 and DIV that minimise the
 * relative baud error; ties keep the lowest OSC, then the lowest DIV.
 * Returns 0 on success, -1 if no divisor fits in 16 bits.
 */
int uart_pick_divisor(uint32_t uclk_hz, uint32_t baud, uint32_t *osc, uint32_t *div);

/* Fill a uart_cfg_t for (uclk, baud) without touching hardware. */
int uart_plan(uart_cfg_t *cfg, uint32_t uclk_hz, uint32_t baud);

/* Program UART2: 8N1, FIFOs enabled and reset, no interrupts. */
void uart_init(uint32_t uclk_hz, uint32_t baud);

/* Configuration written by the last uart_init(). */
const uart_cfg_t *uart_config(void);

/* Blocking transmit with a bounded wait: after one timeout the port is declared
 * dead and later bytes are dropped (counted) so a dead UART cannot stall the
 * LED heartbeat or the test flow. */
void     uart_putc(char c);
unsigned uart_dropped(void);

/* Non-blocking receive; returns 1 and stores the byte when one is waiting. */
int uart_getc_nb(uint8_t *c);

#endif /* EITS_UART_H */
