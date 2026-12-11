	.file	"dot16_rv32.c"
	.option nopic
	.attribute arch, "rv32i2p1_m2p0_a2p1_c2p0_zmmul1p0_zaamo1p0_zalrsc1p0_zca1p0"
	.attribute unaligned_access, 0
	.attribute stack_align, 16
	.text
	.align	1
	.globl	dot16_sw_scalar
	.type	dot16_sw_scalar, @function
dot16_sw_scalar:
	mv	a5,a0
	addi	a2,a0,16
	li	a0,0
.L2:
	lb	a4,0(a5)
	lb	a3,0(a1)
	addi	a5,a5,1
	addi	a1,a1,1
	mul	a4,a4,a3
	add	a0,a0,a4
	bne	a2,a5,.L2
	ret
	.size	dot16_sw_scalar, .-dot16_sw_scalar
	.ident	"GCC: (GNU) 16.1.0"
	.section	.note.GNU-stack,"",@progbits
