/* Entered from the stock game's frame function, so RTOS, LCD and pins are already set up. */
	.section .text.entry, "ax"
	.align	2
	.global	v99_entry
v99_entry:
	br	1f
	.align	2
	.long	0x41393956		/* "V99A": v99_boot.cxx checks it at offset 4 */
1:
	/* that function can run on a second task: only the first one gets the stack */
	lrw	r2, v99_owner
	ld.w	r3, (r2, 0)
	bnez	r3, 2f
	movi	r3, 1
	st.w	r3, (r2, 0)
	lrw	r14, v99_stack_top
	bsr	v99_main
2:	lrw	r0, 1000
	lrw	r3, 0x38026f80		/* sleep ms */
	jsr	r3
	br	2b

	.data
	.align	2
v99_owner:
	.long	0
	.section .bss, "aw", @nobits
	.align	3
	.space	32768
v99_stack_top:
