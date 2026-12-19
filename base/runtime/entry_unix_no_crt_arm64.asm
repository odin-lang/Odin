.extern _start_odin

.globl _start

.section .text
_start:
    mov x29, xzr
    ldr x0, [sp]
    add x1, sp, #8
    mov x2, sp
    and sp, x2, #-16
    bl _start_odin
    brk #0