// compute.s - sum or multiply the numbers in a text file.
// AArch64 Linux (Android/Termux), GNU as syntax - no libc, raw syscalls.
//
// Build:
//   as compute.s -o compute.o
//   ld compute.o -o compute
//
// Usage:
//   ./compute sum ./data.txt          print the sum
//   ./compute multiply ./data.txt     print the product
//   ./compute interactive ./data.txt  ask for an op, then compute it
//
// data.txt holds decimal numbers separated by whitespace, e.g.
//   23.32
//   18.100
//   23.09
// Signs and exponents (1.5e3, -2.5E-2) are accepted too.
// Arithmetic is IEEE double (the AArch64 FP registers); the result is
// printed rounded to 6 decimal places with trailing zeros trimmed,
// so the file above sums to 64.51, not 64.510000.

.equ SYS_OPENAT, 56
.equ SYS_READ, 63
.equ SYS_WRITE, 64
.equ SYS_EXIT, 93
.equ AT_FDCWD, -100
.equ BUFSIZE, 65536

.section .bss
filebuf: .skip BUFSIZE
linebuf: .skip 128
outbuf:  .skip 128

.section .data
str_sum:  .asciz "sum"
str_mul:  .asciz "multiply"
str_int:  .asciz "interactive"
prompt:   .ascii "op (sum or multiply): "
prompt_len = . - prompt
usage_msg: .ascii "usage: ./compute (sum|multiply|interactive) <file>\n"
usage_len = . - usage_msg
open_msg: .ascii "error: cannot open file\n"
open_len = . - open_msg
parse_msg: .ascii "error: could not parse a number in the file\n"
parse_len = . - parse_msg
op_msg: .ascii "error: op must be sum or multiply\n"
op_len = . - op_msg
one_million: .double 1000000.0

.section .text
.globl _start
.type _start, %function

// x19 = mode (0 sum, 1 multiply, 2 interactive)
// d8 = running sum, d9 = running product
_start:
    ldr x0, [sp]                  // argc
    cmp x0, #3
    b.ne usage
    ldr x20, [sp, #16]            // argv[1]
    ldr x21, [sp, #24]            // argv[2] (path)

    mov x0, x20
    adrp x1, str_sum
    add x1, x1, :lo12:str_sum
    bl streq
    cbnz w0, .mode_sum
    mov x0, x20
    adrp x1, str_mul
    add x1, x1, :lo12:str_mul
    bl streq
    cbnz w0, .mode_mul
    mov x0, x20
    adrp x1, str_int
    add x1, x1, :lo12:str_int
    bl streq
    cbnz w0, .mode_int
    b usage
.mode_sum:
    mov x19, #0
    b .open_file
.mode_mul:
    mov x19, #1
    b .open_file
.mode_int:
    mov x19, #2

.open_file:
    mov x0, #AT_FDCWD
    mov x1, x21
    mov x2, #0                    // O_RDONLY
    mov x3, #0
    mov x8, #SYS_OPENAT
    svc #0
    cmp x0, #0
    b.lt open_error
    mov x22, x0                   // fd
    adrp x23, filebuf
    add x23, x23, :lo12:filebuf
    mov x24, x23                  // write cursor
.read_loop:
    adrp x0, filebuf
    add x0, x0, :lo12:filebuf
    add x0, x0, #BUFSIZE
    sub x2, x0, x24               // space left
    cbz x2, .read_done
    mov x0, x22
    mov x1, x24
    mov x8, #SYS_READ
    svc #0
    cmp x0, #0
    b.le .read_done               // 0 = EOF (error treated as EOF too)
    add x24, x24, x0
    b .read_loop
.read_done:
    // x23 = cursor, x24 = end
    fmov d8, xzr                  // sum = 0.0
    fmov d9, #1.0                 // product = 1.0
.parse_loop:
    bl skip_ws
    cmp x23, x24
    b.ge .parsed
    bl parse_number               // -> d0, w0 = ok?
    cbz w0, parse_error
    fadd d8, d8, d0
    fmul d9, d9, d0
    b .parse_loop
.parsed:
    cmp x19, #2
    b.eq .interactive
    cmp x19, #1
    b.eq .print_product
    fmov d0, d8
    b .print
.print_product:
    fmov d0, d9
.print:
    bl print_result
    mov x0, #0
    mov x8, #SYS_EXIT
    svc #0

.interactive:
    mov x0, #1
    adrp x1, prompt
    add x1, x1, :lo12:prompt
    mov x2, #prompt_len
    mov x8, #SYS_WRITE
    svc #0
    mov x0, #0
    adrp x1, linebuf
    add x1, x1, :lo12:linebuf
    mov x2, #127
    mov x8, #SYS_READ
    svc #0
    cmp x0, #0
    b.le op_error
    // NUL-terminate at first newline/CR (or at bytes read)
    adrp x1, linebuf
    add x1, x1, :lo12:linebuf
    mov x2, #0
1:  cmp x2, x0
    b.ge 2f
    ldrb w3, [x1, x2]
    cmp w3, #'\n'
    b.eq 2f
    cmp w3, #'\r'
    b.eq 2f
    add x2, x2, #1
    b 1b
2:  strb wzr, [x1, x2]
    adrp x0, linebuf
    add x0, x0, :lo12:linebuf
    adrp x1, str_sum
    add x1, x1, :lo12:str_sum
    bl streq
    cbnz w0, .int_sum
    adrp x0, linebuf
    add x0, x0, :lo12:linebuf
    adrp x1, str_mul
    add x1, x1, :lo12:str_mul
    bl streq
    cbnz w0, .print_product
    b op_error
.int_sum:
    fmov d0, d8
    b .print

// ---- errors ----
usage:
    mov x0, #2
    adrp x1, usage_msg
    add x1, x1, :lo12:usage_msg
    mov x2, #usage_len
    mov x8, #SYS_WRITE
    svc #0
    mov x0, #1
    mov x8, #SYS_EXIT
    svc #0
open_error:
    mov x0, #2
    adrp x1, open_msg
    add x1, x1, :lo12:open_msg
    mov x2, #open_len
    mov x8, #SYS_WRITE
    svc #0
    mov x0, #1
    mov x8, #SYS_EXIT
    svc #0
parse_error:
    mov x0, #2
    adrp x1, parse_msg
    add x1, x1, :lo12:parse_msg
    mov x2, #parse_len
    mov x8, #SYS_WRITE
    svc #0
    mov x0, #1
    mov x8, #SYS_EXIT
    svc #0
op_error:
    mov x0, #2
    adrp x1, op_msg
    add x1, x1, :lo12:op_msg
    mov x2, #op_len
    mov x8, #SYS_WRITE
    svc #0
    mov x0, #1
    mov x8, #SYS_EXIT
    svc #0

// streq: x0, x1 = NUL-terminated strings -> w0 = 1 if equal else 0
streq:
1:  ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    cmp w2, w3
    b.ne 2f
    cbnz w2, 1b
    mov w0, #1
    ret
2:  mov w0, #0
    ret

// skip_ws: advance x23 past space/tab/CR/LF (x24 = end)
skip_ws:
1:  cmp x23, x24
    b.ge 2f
    ldrb w0, [x23]
    cmp w0, #' '
    b.eq 3f
    cmp w0, #'\t'
    b.eq 3f
    cmp w0, #'\n'
    b.eq 3f
    cmp w0, #'\r'
    b.ne 2f
3:  add x23, x23, #1
    b 1b
2:  ret

// parse_number: at x23 (not whitespace), end x24.
// -> d0 = value, w0 = 1 ok / 0 fail, x23 advanced past the number.
// Grammar: [+-] digits [. digits] [(e|E) [+-] digits]
//          [+-] . digits [exponent]   also accepted.
parse_number:
    mov w1, #0                    // negative flag
    ldrb w0, [x23]
    cmp w0, #'-'
    b.ne 1f
    mov w1, #1
    add x23, x23, #1
    b 2f
1:  cmp w0, #'+'
    b.ne 2f
    add x23, x23, #1
2:  mov x2, #0                    // integer part
    mov x3, #0                    // fraction digits as integer
    mov x4, #0                    // fraction digit count
    mov w5, #0                    // saw any digit
3:  cmp x23, x24
    b.ge 4f
    ldrb w0, [x23]
    sub w6, w0, #'0'
    cmp w6, #9
    b.hi 4f
    mov w5, #1
    mov x7, #10
    mul x2, x2, x7
    add x2, x2, w6, uxtw
    add x23, x23, #1
    b 3b
4:  cmp x23, x24
    b.ge 7f
    ldrb w0, [x23]
    cmp w0, #'.'
    b.ne 7f
    add x23, x23, #1
5:  cmp x23, x24
    b.ge 7f
    ldrb w0, [x23]
    sub w6, w0, #'0'
    cmp w6, #9
    b.hi 7f
    mov w5, #1
    mov x7, #10
    mul x3, x3, x7
    add x3, x3, w6, uxtw
    add x4, x4, #1
    add x23, x23, #1
    b 5b
7:  cbz w5, .parse_fail
    scvtf d0, x2                  // integer part
    cbz x4, 9f
    scvtf d1, x3
    fmov d2, #1.0
    fmov d3, #10.0
8:  fmul d2, d2, d3               // 10^fracdigits
    subs x4, x4, #1
    b.ne 8b
    fdiv d1, d1, d2
    fadd d0, d0, d1
9:  // optional exponent
    cmp x23, x24
    b.ge .apply_sign
    ldrb w0, [x23]
    cmp w0, #'e'
    b.eq 10f
    cmp w0, #'E'
    b.ne .apply_sign
10: add x23, x23, #1
    mov w6, #0                    // exponent negative flag
    cmp x23, x24
    b.ge .apply_sign
    ldrb w0, [x23]
    cmp w0, #'-'
    b.ne 11f
    mov w6, #1
    add x23, x23, #1
    b 12f
11: cmp w0, #'+'
    b.ne 12f
    add x23, x23, #1
12: mov x7, #0                    // exponent value
13: cmp x23, x24
    b.ge 14f
    ldrb w0, [x23]
    sub w0, w0, #'0'
    cmp w0, #9
    b.hi 14f
    mov x3, #10
    mul x7, x7, x3
    add x7, x7, w0, uxtw
    add x23, x23, #1
    b 13b
14: cbz x7, .apply_sign
    fmov d3, #10.0
15: cbz w6, 16f
    fdiv d0, d0, d3
    b 17f
16: fmul d0, d0, d3
17: subs x7, x7, #1
    b.ne 15b
.apply_sign:
    cbz w1, 18f
    fneg d0, d0
18: mov w0, #1
    ret
.parse_fail:
    mov w0, #0
    ret

// print_result: d0 -> decimal string on stdout, newline included.
// Rounds to 6 decimal places, trims trailing zeros.
// (Magnitudes beyond about 9e12 overflow the 64-bit scaled integer.)
print_result:
    stp x19, x30, [sp, #-16]!
    adrp x19, outbuf
    add x19, x19, :lo12:outbuf    // write cursor
    fcmp d0, #0.0
    b.ge 1f
    mov w1, #'-'
    strb w1, [x19], #1
    fabs d0, d0
1:  adrp x1, one_million
    add x1, x1, :lo12:one_million
    ldr d1, [x1]
    fmul d0, d0, d1
    frintn d0, d0                 // round to nearest integer (scaled)
    fcvtzs x2, d0                 // scaled = round(|value| * 1e6)
    movz x3, #0x4240
    movk x3, #0xf, lsl #16        // 1000000
    udiv x4, x2, x3               // integer part
    msub x5, x4, x3, x2           // fraction part (0..999999)
    // integer part digits, built backwards on the stack
    sub sp, sp, #32
    mov x6, sp
    mov x7, #10
2:  udiv x8, x4, x7
    msub x9, x8, x7, x4
    add w9, w9, #'0'
    strb w9, [x6], #1
    mov x4, x8
    cbnz x4, 2b
3:  ldrb w9, [x6, #-1]!
    strb w9, [x19], #1
    mov x10, sp
    cmp x6, x10
    b.ne 3b
    add sp, sp, #32
    // fraction: '.' + exactly 6 digits, then trim zeros
    mov w1, #'.'
    strb w1, [x19], #1
    movz x3, #0x86a0
    movk x3, #1, lsl #16          // 100000
4:  udiv x4, x5, x3
    msub x5, x4, x3, x5
    add w4, w4, #'0'
    strb w4, [x19], #1
    mov x7, #10
    udiv x3, x3, x7
    cbnz x3, 4b
5:  ldrb w1, [x19, #-1]           // trim trailing zeros...
    cmp w1, #'0'
    b.ne 6f
    sub x19, x19, #1
    b 5b
6:  ldrb w1, [x19, #-1]           // ...and a bare '.'
    cmp w1, #'.'
    b.ne 7f
    sub x19, x19, #1
7:  mov w1, #'\n'
    strb w1, [x19], #1
    adrp x1, outbuf
    add x1, x1, :lo12:outbuf
    sub x2, x19, x1
    mov x0, #1
    mov x8, #SYS_WRITE
    svc #0
    ldp x19, x30, [sp], #16
    ret

.section .note.GNU-stack,"",%progbits
