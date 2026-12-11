/*
 * uart.c - UART2 driver, see uart.h.
 *
 * Adapted from the proven predecessor driver. The register offsets, the OSCR
 * semantics (value = oversampling ratio 8..31) and the init order are copied
 * unchanged; the divisor search is rewritten (no 64-bit division in the loop)
 * and retuned for UCLK = 50 MHz.
 *
 * ---- Baud math: UCLK = 50 MHz, 115200 baud, 8N1 --------------------------
 *   baud = UCLK / (OSC * DIV)
 *   OSC * DIV = 50 000 000 / 115 200 = 434.03
 *   434 = 2 * 7 * 31  ->  (OSC, DIV) = (14, 31) or (31, 14) gives exactly 434
 *   baud = 50 000 000 / 434 = 115 207.4 Hz  ->  error = +0.0064 % (+64 ppm)
 *   Neighbours for comparison: 435 (OSC 29 x DIV 15) = 114 942 Hz (-0.22 %),
 *                              432 (OSC 16 x DIV 27) = 115 741 Hz (+0.47 %).
 *   The search below keeps the lowest OSC on a tie, so the choice is
 *   OSCR = 14, DLL = 31, DLM = 0.
 * ---------------------------------------------------------------------------
 */
#include "uart.h"

/* ATCUART100 register offsets: 16550 registers are shifted by +0x20 */
#define UART_OSCR   0x14u               /* [4:0] oversampling ratio (8..31) */
#define UART_RBR    0x20u               /* read,  LCR.DLAB = 0 */
#define UART_THR    0x20u               /* write, LCR.DLAB = 0 */
#define UART_DLL    0x20u               /* LCR.DLAB = 1 */
#define UART_DLM    0x24u               /* LCR.DLAB = 1 */
#define UART_FCR    0x28u               /* write only */
#define UART_LCR    0x2Cu
#define UART_LSR    0x34u

#define LCR_8N1     0x03u
#define LCR_DLAB    0x80u
#define FCR_EN_RST  0x07u               /* FIFO enable + reset RX + reset TX */
#define LSR_DR      0x01u
#define LSR_THRE    0x20u

/* Bounded wait for THRE: one LSR read costs about 0.2-0.5 us, a byte lasts
 * 87 us at 115200 baud, so 200000 polls is far more than any healthy wait. */
#define UART_TX_SPIN_MAX 200000u

static uart_cfg_t g_cfg;
static int        g_tx_dead;
static unsigned   g_dropped;

int uart_pick_divisor(uint32_t uclk_hz, uint32_t baud, uint32_t *osc_out, uint32_t *div_out)
{
    uint32_t best_osc = 0u, best_div = 0u;
    uint64_t best_num = 0u, best_den = 1u;

    if (uclk_hz == 0u || baud == 0u)
        return -1;

    for (uint32_t osc = 8u; osc <= 31u; osc++) {
        uint32_t base = uclk_hz / (osc * baud);          /* floor */
        for (uint32_t d = base; d <= base + 1u; d++) {   /* floor and ceil */
            if (d == 0u || d > 0xFFFFu)
                continue;
            /* generated baud = uclk / (osc*d); relative error = num / prod */
            uint64_t prod = (uint64_t)osc * d * baud;
            uint64_t num  = (prod > uclk_hz) ? (prod - uclk_hz) : (uclk_hz - prod);
            if (best_osc == 0u || num * best_den < best_num * prod) {
                best_osc = osc;
                best_div = d;
                best_num = num;
                best_den = prod;
            }
        }
    }
    if (best_osc == 0u)
        return -1;
    *osc_out = best_osc;
    *div_out = best_div;
    return 0;
}

int uart_plan(uart_cfg_t *cfg, uint32_t uclk_hz, uint32_t baud)
{
    uint32_t osc, div;

    if (EITS_UART_FORCE_OSC != 0u && EITS_UART_FORCE_DIV != 0u) {
        osc = EITS_UART_FORCE_OSC;
        div = EITS_UART_FORCE_DIV;
    } else if (uart_pick_divisor(uclk_hz, baud, &osc, &div) != 0) {
        return -1;
    }

    uint32_t p = osc * div;                              /* <= 31 * 65535 */
    uint64_t prod = (uint64_t)p * baud;

    cfg->uclk_hz   = uclk_hz;
    cfg->baud      = baud;
    cfg->osc       = osc;
    cfg->div       = div;
    cfg->actual_hz = (uclk_hz + p / 2u) / p;
    cfg->err_ppm   = (int32_t)(((int64_t)uclk_hz - (int64_t)prod) * 1000000 / (int64_t)prod);
    return 0;
}

void uart_init(uint32_t uclk_hz, uint32_t baud)
{
    uart_cfg_t cfg;

    if (uart_plan(&cfg, uclk_hz, baud) != 0) {
        /* Cannot happen for sane inputs; fall back to 16x oversampling, DIV 1. */
        cfg.uclk_hz = uclk_hz; cfg.baud = baud; cfg.osc = 16u; cfg.div = 1u;
        cfg.actual_hz = uclk_hz / 16u; cfg.err_ppm = 0;
    }
    g_cfg = cfg;

    const uint32_t b = AE350_UART2_BASE;
    mmio_wr32(b + UART_OSCR, cfg.osc);
    mmio_wr32(b + UART_LCR,  LCR_DLAB);
    mmio_wr32(b + UART_DLL,  cfg.div & 0xFFu);
    mmio_wr32(b + UART_DLM,  (cfg.div >> 8) & 0xFFu);
    mmio_wr32(b + UART_LCR,  LCR_8N1);
    mmio_wr32(b + UART_FCR,  FCR_EN_RST);

    g_tx_dead = 0;
    g_dropped = 0;
}

const uart_cfg_t *uart_config(void)
{
    return &g_cfg;
}

void uart_putc(char c)
{
    if (g_tx_dead) {
        g_dropped++;
        return;
    }
    for (uint32_t i = 0; i < UART_TX_SPIN_MAX; i++) {
        if (mmio_rd32(AE350_UART2_BASE + UART_LSR) & LSR_THRE) {
            mmio_wr32(AE350_UART2_BASE + UART_THR, (uint32_t)(uint8_t)c);
            return;
        }
    }
    g_tx_dead = 1;
    g_dropped++;
}

unsigned uart_dropped(void)
{
    return g_dropped;
}

int uart_getc_nb(uint8_t *c)
{
    if (mmio_rd32(AE350_UART2_BASE + UART_LSR) & LSR_DR) {
        *c = (uint8_t)mmio_rd32(AE350_UART2_BASE + UART_RBR);
        return 1;
    }
    return 0;
}
