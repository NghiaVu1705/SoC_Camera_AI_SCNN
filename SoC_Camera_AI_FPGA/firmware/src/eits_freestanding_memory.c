#include <stddef.h>

/*
 * Own C11 freestanding byte-copy implementation.
 * The caller supplies valid, nonoverlapping n-byte source and destination
 * ranges with appropriate readable/writable lifetimes. Overlap is unsupported.
 * The loop accesses exactly those n bytes; n == 0 performs no byte access.
 * Compile with freestanding/no-builtin flags and inspect undefined symbols so
 * compiler loop recognition cannot introduce a call back to memcpy.
 */
void *memcpy(void *restrict destination, const void *restrict source, size_t n)
{
    unsigned char *out = (unsigned char *)destination;
    const unsigned char *in = (const unsigned char *)source;
    size_t i;

    for (i = 0; i < n; ++i) {
        out[i] = in[i];
    }

    return destination;
}
