/*
 * console.c - tiny printf over uart_putc(), see console.h.
 */
#include "console.h"
#include "uart.h"

void con_putc(char c)
{
    if (c == '\n')
        uart_putc('\r');
    uart_putc(c);
}

void con_puts(const char *s)
{
    while (*s)
        con_putc(*s++);
}

/* Emit `pad` copies of `c`. */
static void put_pad(int pad, char c)
{
    while (pad-- > 0)
        con_putc(c);
}

/*
 * Print an unsigned magnitude in `base` with optional '-' sign, honouring width
 * and the '-' / '0' flags exactly like C printf (zero padding goes between the
 * sign and the digits; the '0' flag is ignored when '-' is given).
 */
static void put_number(uint32_t v, unsigned base, int upper, int negative,
                       int width, int left, int zero)
{
    char tmp[12];                       /* 32-bit octal/decimal/hex fits */
    int n = 0;
    const char *digits = upper ? "0123456789ABCDEF" : "0123456789abcdef";

    do {
        tmp[n++] = digits[v % base];
        v /= base;
    } while (v != 0u);

    int len = n + (negative ? 1 : 0);
    int pad = (width > len) ? (width - len) : 0;

    if (!left && !zero)
        put_pad(pad, ' ');
    if (negative)
        con_putc('-');
    if (!left && zero)
        put_pad(pad, '0');
    while (n > 0)
        con_putc(tmp[--n]);
    if (left)
        put_pad(pad, ' ');
}

void con_vprintf(const char *fmt, va_list ap)
{
    for (; *fmt != '\0'; fmt++) {
        if (*fmt != '%') {
            con_putc(*fmt);
            continue;
        }
        fmt++;

        int left = 0, zero = 0, width = 0;
        for (;; fmt++) {
            if (*fmt == '-')      left = 1;
            else if (*fmt == '0') zero = 1;
            else                  break;
        }
        while (*fmt >= '0' && *fmt <= '9')
            width = width * 10 + (*fmt++ - '0');
        while (*fmt == 'l' || *fmt == 'h')
            fmt++;

        switch (*fmt) {
        case 'd':
        case 'i': {
            int32_t v = (int32_t)va_arg(ap, int);
            int neg = (v < 0);
            uint32_t mag = neg ? (0u - (uint32_t)v) : (uint32_t)v;
            put_number(mag, 10u, 0, neg, width, left, zero);
            break;
        }
        case 'u':
            put_number((uint32_t)va_arg(ap, unsigned), 10u, 0, 0, width, left, zero);
            break;
        case 'x':
            put_number((uint32_t)va_arg(ap, unsigned), 16u, 0, 0, width, left, zero);
            break;
        case 'X':
            put_number((uint32_t)va_arg(ap, unsigned), 16u, 1, 0, width, left, zero);
            break;
        case 'c': {
            int pad = (width > 1) ? (width - 1) : 0;
            if (!left)
                put_pad(pad, ' ');
            con_putc((char)va_arg(ap, int));
            if (left)
                put_pad(pad, ' ');
            break;
        }
        case 's': {
            const char *s = va_arg(ap, const char *);
            if (s == 0)
                s = "(null)";
            int len = 0;
            while (s[len] != '\0')
                len++;
            int pad = (width > len) ? (width - len) : 0;
            if (!left)
                put_pad(pad, ' ');
            con_puts(s);
            if (left)
                put_pad(pad, ' ');
            break;
        }
        case '%':
            con_putc('%');
            break;
        case '\0':
            return;                     /* dangling '%' at the end of the format */
        default:                        /* unknown conversion: echo it */
            con_putc('%');
            con_putc(*fmt);
            break;
        }
    }
}

void con_printf(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    con_vprintf(fmt, ap);
    va_end(ap);
}
