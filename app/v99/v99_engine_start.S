/* Entry of /v99/engine.bin, called by v99_boot at offset 0 on its own stack. */
	.section .text.entry, "ax"
	.align	2
	.global	v99_entry
v99_entry:
	br	1f
	.align	2
	.long	0x41393956		/* "V99A": v99_boot.cxx checks it at offset 4 */
1:
	/* The loader's callee-saved registers and return address go on its own stack (40 bytes) and come back when
	 * the game has ended; r4 keeps that frame's address across the engine's run. */
	subi	r14, r14, 40
	st.w	r4, (r14, 0)
	st.w	r5, (r14, 4)
	st.w	r6, (r14, 8)
	st.w	r7, (r14, 12)
	st.w	r8, (r14, 16)
	st.w	r9, (r14, 20)
	st.w	r10, (r14, 24)
	st.w	r11, (r14, 28)
	st.w	r15, (r14, 32)
	mov	r4, r14
	lrw	r14, __stack_top
	lrw	r2, __bss_start
	lrw	r3, __bss_end
	movi	r1, 0
2:	cmphs	r2, r3
	bt	3f
	st.w	r1, (r2, 0)
	addi	r2, 4
	br	2b
3:	jbsr	v99_engine_main		/* returns when the game has ended: back to the loader's list */
	mov	r14, r4
	ld.w	r4, (r14, 0)
	ld.w	r5, (r14, 4)
	ld.w	r6, (r14, 8)
	ld.w	r7, (r14, 12)
	ld.w	r8, (r14, 16)
	ld.w	r9, (r14, 20)
	ld.w	r10, (r14, 24)
	ld.w	r11, (r14, 28)
	ld.w	r15, (r14, 32)
	addi	r14, r14, 40
	rts

/* A CPU exception. A first misaligned access (vector 1) is retried with PSR.MM set and its PC noted. Anything else
 * resumes in v99_engine_crashed() on a fresh stack, as an ordinary task with interrupts on, so it can draw. */
	.text
	.align	2
	.global	v99_engine_fault
v99_engine_fault:
	subi	r14, r14, 8
	st.w	r0, (r14, 0)
	st.w	r1, (r14, 4)
	mfcr	r0, cr<0, 0>		/* PSR: the vector number is in bits 16..23 */
	lsri	r0, r0, 16
	zextb	r0, r0
	cmpnei	r0, 1
	bt	1f
	mfcr	r0, cr<2, 0>		/* EPSR */
	btsti	r0, 9
	bt	1f
	bseti	r0, 9
	mtcr	r0, cr<2, 0>
	lrw	r1, v99_engine_unaligned_pc
	mfcr	r0, cr<4, 0>
	st.w	r0, (r1, 0)
	ld.w	r0, (r14, 0)
	ld.w	r1, (r14, 4)
	addi	r14, r14, 8
	rte
1:	lrw	r1, v99_engine_fault_regs
	mfcr	r0, cr<4, 0>		/* EPC */
	st.w	r0, (r1, 0)
	mfcr	r0, cr<0, 0>		/* PSR */
	st.w	r0, (r1, 4)
	addi	r14, r14, 8
	st.w	r14, (r1, 8)
	st.w	r15, (r1, 12)
	lrw	r14, __stack_top
	lrw	r0, v99_engine_crashed
	mtcr	r0, cr<4, 0>
	rte

/* PROFILE BUILD ONLY: count the PC the tick interrupted, in 128-byte buckets, then run the firmware's handler. */
	.text
	.align	2
	.global	v99_prof_tick
v99_prof_tick:
	subi	r14, r14, 8
	st.w	r0, (r14, 0)
	st.w	r1, (r14, 4)
	mfcr	r0, cr<4, 0>		/* EPC */
	movih	r1, 0x3800
	subu	r0, r1
	movih	r1, 0x28		/* 2.5 MB of PSRAM */
	cmphs	r0, r1
	bf	1f
	movi	r0, 0			/* elsewhere: bucket 0 */
	br	2f
1:	lsri	r0, r0, 8
2:	lsli	r0, r0, 2
	lrw	r1, v99_prof_buckets
	addu	r0, r1
	ld.w	r1, (r0, 0)
	addi	r1, 1
	st.w	r1, (r0, 0)
	ld.w	r0, (r14, 0)
	ld.w	r1, (r14, 4)
	addi	r14, r14, 8
	jmpi	0x38011354
