/*
 * bsp/start.S - M-mode startup for the Gowin AE350, BUILD_XIP flavour.
 *
 * Copied from the proven predecessor BSP (ICDC/EyeInTheSky/.../bsp/start.S);
 * the instruction sequence is UNCHANGED (only the comments were translated and
 * the D-cache note was updated for the EXTS window).
 *
 * Reset vector 0x80000000 (the CPU sees the SPI flash; the .bin image is
 * programmed at physical flash offset 0x600000 with "exFlash C Bin Erase,
 * Program"). The sequence ran on the real board; three points are mandatory,
 * missing any of them means "dies silently":
 *   1. Enable the I-cache (reset = OFF, MUG1029 Table 6-3). Without it every
 *      instruction fetch is an SPI read, ~1000x slower.
 *   2. Enable ILM/DLM (mdlmb) BEFORE touching RAM: stack/.data/.bss live in DLM.
 *   3. The fabric PLL must sit on site PLL_R[0] (.cst constraint - FPGA side).
 */

/* Andes V5 CSRs (numeric: binutils usually lacks the Andes names) */
.equ CSR_MICM_CFG,   0xFC0  /* micm_cfg: [14:12] ILMB != 0 -> ILM present */
.equ CSR_MDCM_CFG,   0xFC1  /* mdcm_cfg: [14:12] DLMB != 0 -> DLM present */
.equ CSR_MILMB,      0x7C0  /* milmb: ILM base | bit0 = IEN */
.equ CSR_MDLMB,      0x7C1  /* mdlmb: DLM base | bit0 = IEN */
.equ CSR_MCACHE_CTL, 0x7CA  /* mcache_ctl: bit0 IC_EN, bit1 DC_EN */

    .section .text.init, "ax", @progbits
    .globl  _start
    .type   _start, @function
_start:
    /* Interrupts off during init; point mtvec at trap_entry (direct mode) */
    csrci   mstatus, 0x8
    csrw    mie, zero
    la      t0, trap_entry
    csrw    mtvec, t0

    /* Enable the I-cache (point 1). DO NOT ENABLE THE D-CACHE (bit1): the EXTS
     * window at 0xE8000000 (ENGINE / SYS CSRs and windows) is MMIO; a D-cache
     * would cache registers and issue line-fill bursts, and the EXTS bridge
     * only accepts 32-bit NONSEQ SINGLE accesses. */
    csrsi   CSR_MCACHE_CTL, 0x1

    /* Enable ILM/DLM when the core reports them (point 2) */
    csrr    t0, CSR_MICM_CFG
    srli    t0, t0, 12
    andi    t0, t0, 0x7
    beqz    t0, 1f
    li      t0, 0xA0000001          /* ILM base | IEN */
    csrw    CSR_MILMB, t0
1:
    csrr    t0, CSR_MDCM_CFG
    srli    t0, t0, 12
    andi    t0, t0, 0x7
    beqz    t0, 2f
    li      t0, 0xA0200001          /* DLM base | IEN */
    csrw    CSR_MDLMB, t0
2:
    /* Global pointer */
    .option push
    .option norelax
    la      gp, __global_pointer$
    .option pop

    /* Stack at the top of DLM */
    la      sp, _stack_top

    /* Clear BSS */
    la      t0, _sbss
    la      t1, _ebss
3:
    bgeu    t0, t1, 4f
    sw      zero, 0(t0)
    addi    t0, t0, 4
    j       3b
4:
    /* Copy .data: flash (LMA) -> DLM (VMA) */
    la      t0, _sdata
    la      t1, _edata
    la      t2, _sidata
5:
    bgeu    t0, t1, 6f
    lw      t3, 0(t2)
    sw      t3, 0(t0)
    addi    t0, t0, 4
    addi    t2, t2, 4
    j       5b
6:
    call    main

    /* main never returns; if it does, sleep and let the board watchdog act */
7:
    wfi
    j       7b
    .size   _start, .-_start

/*
 * trap_entry - save the caller-saved registers per the ABI, call the C
 * dispatcher, then mret. Nested interrupts are not supported (mstatus.MIE is
 * cleared automatically on an M-mode trap).
 */
    .align 2
    .globl  trap_entry
    .type   trap_entry, @function
trap_entry:
    addi    sp, sp, -64
    sw      ra,  0(sp)
    sw      t0,  4(sp)
    sw      t1,  8(sp)
    sw      t2, 12(sp)
    sw      t3, 16(sp)
    sw      t4, 20(sp)
    sw      t5, 24(sp)
    sw      t6, 28(sp)
    sw      a0, 32(sp)
    sw      a1, 36(sp)
    sw      a2, 40(sp)
    sw      a3, 44(sp)
    sw      a4, 48(sp)
    sw      a5, 52(sp)
    sw      a6, 56(sp)
    sw      a7, 60(sp)

    csrr    a0, mcause
    csrr    a1, mepc
    call    trap_handler_c

    lw      ra,  0(sp)
    lw      t0,  4(sp)
    lw      t1,  8(sp)
    lw      t2, 12(sp)
    lw      t3, 16(sp)
    lw      t4, 20(sp)
    lw      t5, 24(sp)
    lw      t6, 28(sp)
    lw      a0, 32(sp)
    lw      a1, 36(sp)
    lw      a2, 40(sp)
    lw      a3, 44(sp)
    lw      a4, 48(sp)
    lw      a5, 52(sp)
    lw      a6, 56(sp)
    lw      a7, 60(sp)
    addi    sp, sp, 64
    mret
    .size   trap_entry, .-trap_entry
