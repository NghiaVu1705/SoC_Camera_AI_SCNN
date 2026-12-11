/*
 * bsp/link.ld - Gowin AE350 BUILD_XIP (code runs from flash, data in DLM).
 *
 * Copied from the proven predecessor BSP; layout and symbols are UNCHANGED.
 * Only the FLASH ceiling was lowered from 2 MiB to 64 KiB: the V0 smoke test is
 * tiny, so a link-time error is the check that ".text + .rodata + .data image
 * fits easily in 64 KiB".
 *
 * FLASH (XIP)  : 0x80000000 - the CPU maps it to physical flash offset 0x600000
 * DLM          : 0xA0200000, 64 KiB - .data/.bss/stack (no malloc)
 * Reset vector : 0x80000000 (bsp/start.S puts .text.init first)
 */
OUTPUT_ARCH("riscv")
ENTRY(_start)

MEMORY
{
    FLASH (rx)  : ORIGIN = 0x80000000, LENGTH = 64K
    DLM   (rwx) : ORIGIN = 0xA0200000, LENGTH = 64K
}

/* Minimum stack that must remain after .data/.bss (ASSERT below) */
_min_stack = 8K;

SECTIONS
{
    .text : {
        KEEP(*(.text.init))
        *(.text .text.*)
        *(.rodata .rodata.*)
        *(.srodata .srodata.*)
        . = ALIGN(4);
        _etext = .;
    } > FLASH

    /* .data: LMA in FLASH, VMA in DLM (start.S copies it) */
    .data : AT(_etext) {
        . = ALIGN(4);
        _sdata = .;
        *(.data .data.*)
        *(.sdata .sdata.*)
        . = ALIGN(4);
        _edata = .;
    } > DLM

    _sidata = LOADADDR(.data);

    .bss (NOLOAD) : {
        . = ALIGN(4);
        _sbss = .;
        *(.bss .bss.*)
        *(.sbss .sbss.*)
        *(COMMON)
        . = ALIGN(4);
        _ebss = .;
    } > DLM

    /* The stack takes the rest of DLM and grows down from _stack_top */
    .stack (NOLOAD) : {
        . = ALIGN(16);
        _stack_bottom = .;
        . = ORIGIN(DLM) + LENGTH(DLM);
        _stack_top = .;
    } > DLM

    PROVIDE(__global_pointer$ = _sdata + 0x800);

    /DISCARD/ : {
        *(.comment)
        *(.note*)
        *(.eh_frame*)
    }
}

ASSERT(_stack_top - _stack_bottom >= _min_stack,
       "DLM overflow: .data + .bss leave less than 8K of stack")
