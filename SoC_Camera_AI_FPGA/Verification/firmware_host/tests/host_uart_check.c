/*
 * host_uart_check.c - src/uart.c on the host with a register-level mock:
 *   1. uart_pick_divisor(): the (OSC, DIV) it picks is the true optimum of an
 *      exhaustive search (OSC 8..31, DIV 1..65535) for many (UCLK, baud) pairs;
 *   2. 50 MHz / 115200 -> OSC 14, DIV 31, 115207 Hz, +64 ppm;
 *   3. uart_init() writes exactly the proven sequence
 *        OSCR, LCR=DLAB, DLL, DLM, LCR=8N1, FCR=FIFO-enable+reset   and reads nothing;
 *   4. uart_putc() polls LSR.THRE, writes THR once, gives up after the bounded wait
 *      and then drops bytes without touching the bus again;
 *   5. uart_getc_nb().
 * Exit 0 = PASS.
 */
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "uart.h"

/* ---- register-level mock of the UART2 bus window ---- */
static struct { uint32_t addr, val; int is_write; } log_[64];
static unsigned nlog;
static unsigned lsr_ready_after;        /* LSR.THRE appears after this many LSR reads */
static unsigned lsr_reads;
static uint32_t rbr_value;
static int rx_ready;

uint32_t eits_mock_rd32(uint32_t addr)
{
    if (nlog < 64u) {
        log_[nlog].addr = addr; log_[nlog].val = 0; log_[nlog].is_write = 0; nlog++;
    }
    if (addr == AE350_UART2_BASE + 0x34u) {
        lsr_reads++;
        return ((lsr_reads > lsr_ready_after) ? 0x20u : 0u) | (rx_ready ? 1u : 0u);
    }
    if (addr == AE350_UART2_BASE + 0x20u)
        return rbr_value;
    return 0u;
}

void eits_mock_wr32(uint32_t addr, uint32_t val)
{
    if (nlog < 64u) {
        log_[nlog].addr = addr; log_[nlog].val = val; log_[nlog].is_write = 1; nlog++;
    }
}

uint32_t eits_mock_cycles(void) { return 0u; }
void eits_mock_wait_until(uint32_t d) { (void)d; }

static unsigned fails;

static void expect(int cond, const char *what)
{
    if (!cond) {
        printf("FAIL %s\n", what);
        fails++;
    }
}

/* exhaustive reference: smallest relative error over the whole OSC/DIV space */
static double best_rel_err(double uclk, double baud)
{
    double best = 1e30;
    for (unsigned osc = 8; osc <= 31; osc++) {
        double ideal = uclk / (osc * baud);
        for (double d = floor(ideal) - 1.0; d <= ceil(ideal) + 1.0; d += 1.0) {
            if (d < 1.0 || d > 65535.0)
                continue;
            double e = fabs(uclk / (osc * d) - baud) / baud;
            if (e < best)
                best = e;
        }
    }
    return best;
}

int main(void)
{
    /* 1. optimality of the divisor search */
    static const uint32_t uclks[] = { 25000000u, 48000000u, 50000000u, 80000000u, 100000000u };
    static const uint32_t bauds[] = { 9600u, 19200u, 38400u, 57600u, 115200u, 230400u, 460800u, 921600u };
    unsigned pairs = 0;
    for (unsigned i = 0; i < sizeof uclks / sizeof uclks[0]; i++)
        for (unsigned j = 0; j < sizeof bauds / sizeof bauds[0]; j++) {
            uint32_t osc = 0, div = 0;
            int rc = uart_pick_divisor(uclks[i], bauds[j], &osc, &div);
            expect(rc == 0 && osc >= 8u && osc <= 31u && div >= 1u && div <= 65535u, "divisor range");
            double got = fabs((double)uclks[i] / ((double)osc * div) - bauds[j]) / bauds[j];
            double want = best_rel_err(uclks[i], bauds[j]);
            if (got > want + 1e-12) {
                printf("FAIL uclk=%u baud=%u picked osc=%u div=%u err=%.3e, best possible %.3e\n",
                       uclks[i], bauds[j], osc, div, got, want);
                fails++;
            }
            pairs++;
        }

    /* 2. the project's operating point */
    uart_cfg_t cfg;
    expect(uart_plan(&cfg, 50000000u, 115200u) == 0, "plan 50 MHz");
    expect(cfg.osc == 14u && cfg.div == 31u, "50 MHz / 115200 -> OSC 14, DIV 31");
    expect(cfg.actual_hz == 115207u, "actual baud 115207 Hz");
    expect(cfg.err_ppm == 64, "baud error +64 ppm");
    expect(uart_plan(&cfg, 100000000u, 115200u) == 0 && cfg.osc * cfg.div == 868u, "100 MHz -> OSC*DIV = 868");
    expect(uart_pick_divisor(0u, 115200u, &cfg.osc, &cfg.div) != 0, "uclk 0 rejected");

    /* 3. uart_init() register sequence */
    nlog = 0;
    uart_init(50000000u, 115200u);
    static const struct { uint32_t off, val; } seq[6] = {
        { 0x14, 14 }, { 0x2C, 0x80 }, { 0x20, 31 }, { 0x24, 0 }, { 0x2C, 0x03 }, { 0x28, 0x07 } };
    expect(nlog == 6u, "uart_init performs exactly 6 bus accesses");
    for (unsigned i = 0; i < 6u && i < nlog; i++) {
        expect(log_[i].is_write, "uart_init only writes");
        expect(log_[i].addr == AE350_UART2_BASE + seq[i].off && log_[i].val == seq[i].val, "uart_init sequence");
    }
    expect(uart_config()->osc == 14u && uart_config()->div == 31u, "uart_config() reports OSC/DIV");

    /* 4. transmit: wait for THRE, then one THR write */
    nlog = 0; lsr_reads = 0; lsr_ready_after = 5u;
    uart_putc('A');
    expect(lsr_reads == 6u, "putc polled LSR until THRE (6 reads)");
    expect(nlog == 7u && log_[6].is_write && log_[6].addr == AE350_UART2_BASE + 0x20u && log_[6].val == 'A',
           "putc wrote 'A' to THR");
    nlog = 0; lsr_reads = 0; lsr_ready_after = 0u;
    uart_putc('\r');
    expect(nlog == 2u && log_[1].val == '\r', "putc with THRE already set: 1 read + 1 write");

    /* bounded wait: LSR never ready -> the first byte times out, later bytes are dropped silently */
    nlog = 0; lsr_reads = 0; lsr_ready_after = 0xFFFFFFFFu;
    uart_putc('x');
    expect(lsr_reads == 200000u, "TX wait is bounded (200000 polls)");
    unsigned reads_after_first = lsr_reads;
    uart_putc('y');
    uart_putc('z');
    expect(lsr_reads == reads_after_first, "a dead port is not polled again");
    expect(uart_dropped() == 3u, "three bytes counted as dropped");
    uart_init(50000000u, 115200u);                      /* re-init revives the port */
    nlog = 0; lsr_reads = 0; lsr_ready_after = 0u;
    uart_putc('k');
    expect(uart_dropped() == 0u && nlog == 2u, "re-init clears the dead flag");

    /* 5. receive */
    uint8_t c = 0;
    rx_ready = 0;
    expect(uart_getc_nb(&c) == 0, "getc_nb with nothing waiting");
    rx_ready = 1; rbr_value = 'r'; lsr_ready_after = 0u;
    expect(uart_getc_nb(&c) == 1 && c == 'r', "getc_nb returns the byte");

    printf("HOST-UART: %s (%u divisor optimality checks, 50 MHz/115200 -> OSC=14 DIV=31 +64 ppm)\n",
           fails == 0 ? "PASS" : "FAIL", pairs);
    return fails == 0 ? 0 : 1;
}
