/*
 * console.h - tiny printf for the UART2 log (no libc: the image is linked with
 * -nostdlib). Supported: %c %s %d %i %u %x %X %%, flags '-' and '0', decimal
 * width, and the length modifiers h/l (ignored: int and long are both 32 bit on
 * RV32). '\n' is sent as "\r\n" so the log is readable in a terminal and still
 * grep-friendly (strip the trailing '\r' on the host).
 *
 * Arguments: on this toolchain uint32_t is `long unsigned int`, so pass numbers
 * through PU()/PD() to match %u/%x/%d exactly (keeps -Wformat quiet and the
 * code identical on the host build).
 */
#ifndef EITS_CONSOLE_H
#define EITS_CONSOLE_H

#include <stdarg.h>

#define PU(x) ((unsigned)(x))
#define PD(x) ((int)(x))

void con_putc(char c);
void con_puts(const char *s);
void con_vprintf(const char *fmt, va_list ap);
void con_printf(const char *fmt, ...) __attribute__((format(printf, 1, 2)));

#endif /* EITS_CONSOLE_H */
