// fire_arm64_v2.s - demoscene fire, terminal version, improved.
// AArch64 Linux (Android/Termux), GNU as syntax - no libc, raw syscalls.
//
// Build:
//   as fire_arm64_v2.s -o fire_arm64_v2.o
//   ld fire_arm64_v2.o -o fire_arm64_v2
// Run: ./fire_arm64_v2     (Ctrl+C to exit; rerun after rotating the phone)
//
// What changed from v1, and why it looked blocky/flickery:
//  1. Size: v1 hardcoded 80x40. On a phone terminal narrower than 80
//     columns every line wraps, and 40 rows scrolls - that alone
//     destroys the image. v2 asks the terminal its size (TIOCGWINSZ)
//     and fits exactly, leaving one spare row so nothing scrolls.
//  2. Resolution: v1 drew one solid space per heat cell, and terminal
//     cells are about twice as tall as wide, so pixels were big
//     rectangles. v2 uses the upper-half-block character with the
//     top pixel as foreground and the bottom as background: two
//     near-square pixels per cell, double the vertical resolution.
//  3. Colour: v1 had ~18 distinct 256-colour steps with the top
//     seven heat values all pure white, so the bottom third was a
//     white slab with hard bands above it. v2 uses a 256-entry
//     truecolour gradient; white is only reached at the very base.
//  4. Simulation: v1 wrote each cell to a random x offset, so some
//     cells were never written in a frame and kept stale values -
//     black holes and speckles inside the flame, changing every
//     frame (the flicker). Its bottom row was also 25% uniformly
//     random, punching holes in the base. v2 writes every cell every
//     frame: heat rises from below with a slight random sideways
//     drift, light averaging (3:1) to soften edges, and random
//     cooling. The fuel row is a per-column random walk, smoothed
//     across neighbours, so tongues of flame persist and evolve
//     instead of re-rolling dice every frame.
//  5. Output: colour escapes are only emitted when the colour
//     actually changes, and the whole frame is one write() in the
//     alternate screen, so the terminal redraws far less.

.equ MAXW, 160
.equ MAXH, 100                    // heat rows (2 per text row)

.equ SYS_IOCTL,       29
.equ SYS_OPENAT,      56
.equ SYS_CLOSE,       57
.equ SYS_READ,        63
.equ SYS_WRITE,       64
.equ SYS_EXIT,        93
.equ SYS_NANOSLEEP,   101
.equ SYS_RT_SIGACTION, 134
.equ AT_FDCWD,        -100
.equ TIOCGWINSZ,      0x5413

.section .bss
firebuf:   .skip MAXW * MAXH
srcstate:  .skip MAXW             // fuel heat per column
srctmp:    .skip MAXW
outbuf:    .skip 420000
randstate: .skip 8
sigact:    .skip 152
winsize:   .skip 8                // rows u16, cols u16, xpix, ypix
width:     .skip 8
height:    .skip 8                // heat rows, even
coolmax:   .skip 8

.section .data
urandom_path: .asciz "/dev/urandom"
esc_enter: .ascii "\033[?1049h\033[?25l\033[2J"
esc_enter_len = . - esc_enter
esc_home: .ascii "\033[H"
esc_home_len = . - esc_home
esc_reset_nl: .ascii "\033[0m\n"
esc_reset_nl_len = . - esc_reset_nl
esc_exit: .ascii "\033[0m\033[?25h\033[?1049l"
esc_exit_len = . - esc_exit
timespec_val: .quad 0, 45000000   // 45 ms per frame

// 256-entry truecolour palette, heat 0..255 -> RGB
palette:
    .byte 0,0,0
    .byte 1,0,0
    .byte 2,0,0
    .byte 4,0,0
    .byte 5,0,0
    .byte 7,0,0
    .byte 8,0,0
    .byte 9,0,0
    .byte 11,0,0
    .byte 12,0,0
    .byte 14,0,0
    .byte 15,0,0
    .byte 16,0,0
    .byte 18,0,0
    .byte 19,0,0
    .byte 21,0,0
    .byte 22,0,0
    .byte 24,0,0
    .byte 25,0,0
    .byte 26,0,0
    .byte 28,0,0
    .byte 29,0,0
    .byte 31,0,0
    .byte 32,0,0
    .byte 33,0,0
    .byte 35,0,0
    .byte 36,0,0
    .byte 38,0,0
    .byte 39,0,0
    .byte 40,0,0
    .byte 42,0,0
    .byte 43,0,0
    .byte 45,0,0
    .byte 46,0,0
    .byte 48,0,0
    .byte 49,0,0
    .byte 50,0,0
    .byte 52,0,0
    .byte 53,0,0
    .byte 55,0,0
    .byte 56,0,0
    .byte 57,0,0
    .byte 59,0,0
    .byte 60,0,0
    .byte 62,0,0
    .byte 63,0,0
    .byte 64,0,0
    .byte 66,0,0
    .byte 67,0,0
    .byte 69,0,0
    .byte 70,0,0
    .byte 72,0,0
    .byte 73,0,0
    .byte 74,0,0
    .byte 76,0,0
    .byte 77,0,0
    .byte 79,0,0
    .byte 80,0,0
    .byte 81,0,0
    .byte 83,0,0
    .byte 84,0,0
    .byte 86,0,0
    .byte 87,0,0
    .byte 88,0,0
    .byte 90,0,0
    .byte 92,0,0
    .byte 94,1,0
    .byte 97,1,0
    .byte 99,2,0
    .byte 101,3,0
    .byte 103,3,0
    .byte 105,4,0
    .byte 107,4,0
    .byte 109,5,0
    .byte 112,6,0
    .byte 114,6,0
    .byte 116,7,0
    .byte 118,7,0
    .byte 120,8,0
    .byte 122,8,0
    .byte 125,9,0
    .byte 127,10,0
    .byte 129,10,0
    .byte 131,11,0
    .byte 133,11,0
    .byte 135,12,0
    .byte 137,13,0
    .byte 140,13,0
    .byte 142,14,0
    .byte 144,14,0
    .byte 146,15,0
    .byte 148,16,0
    .byte 150,16,0
    .byte 153,17,0
    .byte 155,17,0
    .byte 157,18,0
    .byte 159,18,0
    .byte 161,19,0
    .byte 163,20,0
    .byte 166,20,0
    .byte 168,21,0
    .byte 170,21,0
    .byte 172,22,0
    .byte 174,23,0
    .byte 176,23,0
    .byte 178,24,0
    .byte 181,24,0
    .byte 183,25,0
    .byte 185,26,0
    .byte 187,26,0
    .byte 189,27,0
    .byte 191,27,0
    .byte 194,28,0
    .byte 196,28,0
    .byte 198,29,0
    .byte 200,30,0
    .byte 201,31,0
    .byte 202,33,0
    .byte 203,35,0
    .byte 204,36,0
    .byte 205,38,0
    .byte 206,39,0
    .byte 207,41,0
    .byte 208,42,0
    .byte 209,44,0
    .byte 211,46,0
    .byte 212,47,0
    .byte 213,49,0
    .byte 214,50,0
    .byte 215,52,0
    .byte 216,53,0
    .byte 217,55,0
    .byte 218,57,0
    .byte 219,58,0
    .byte 220,60,0
    .byte 221,61,0
    .byte 222,63,0
    .byte 223,64,0
    .byte 225,66,0
    .byte 226,68,0
    .byte 227,69,0
    .byte 228,71,0
    .byte 229,72,0
    .byte 230,74,0
    .byte 231,75,0
    .byte 232,77,0
    .byte 233,79,0
    .byte 234,80,0
    .byte 235,82,0
    .byte 236,83,0
    .byte 238,85,0
    .byte 239,86,0
    .byte 240,88,0
    .byte 241,89,0
    .byte 242,91,0
    .byte 243,93,0
    .byte 244,94,0
    .byte 245,96,0
    .byte 246,97,0
    .byte 247,99,0
    .byte 248,100,0
    .byte 249,102,0
    .byte 250,104,0
    .byte 252,105,0
    .byte 253,107,0
    .byte 254,108,0
    .byte 255,110,0
    .byte 255,112,1
    .byte 255,114,2
    .byte 255,115,2
    .byte 255,117,3
    .byte 255,119,4
    .byte 255,121,5
    .byte 255,123,6
    .byte 255,125,7
    .byte 255,127,8
    .byte 255,128,9
    .byte 255,130,10
    .byte 255,132,11
    .byte 255,134,12
    .byte 255,136,13
    .byte 255,138,14
    .byte 255,139,14
    .byte 255,141,15
    .byte 255,143,16
    .byte 255,145,17
    .byte 255,147,18
    .byte 255,149,19
    .byte 255,151,20
    .byte 255,152,21
    .byte 255,154,22
    .byte 255,156,23
    .byte 255,158,24
    .byte 255,160,25
    .byte 255,162,26
    .byte 255,163,26
    .byte 255,165,27
    .byte 255,167,28
    .byte 255,169,29
    .byte 255,171,30
    .byte 255,173,31
    .byte 255,175,32
    .byte 255,176,33
    .byte 255,178,34
    .byte 255,180,35
    .byte 255,182,36
    .byte 255,184,37
    .byte 255,186,38
    .byte 255,187,38
    .byte 255,189,39
    .byte 255,191,44
    .byte 255,193,48
    .byte 255,195,53
    .byte 255,196,58
    .byte 255,198,62
    .byte 255,200,67
    .byte 255,202,71
    .byte 255,204,76
    .byte 255,205,81
    .byte 255,207,85
    .byte 255,209,90
    .byte 255,211,95
    .byte 255,212,99
    .byte 255,214,104
    .byte 255,216,109
    .byte 255,218,113
    .byte 255,220,118
    .byte 255,221,122
    .byte 255,223,127
    .byte 255,225,132
    .byte 255,227,136
    .byte 255,229,141
    .byte 255,230,146
    .byte 255,232,150
    .byte 255,234,155
    .byte 255,236,160
    .byte 255,237,164
    .byte 255,239,169
    .byte 255,240,174
    .byte 255,241,178
    .byte 255,242,183
    .byte 255,243,188
    .byte 255,244,193
    .byte 255,244,197
    .byte 255,245,202
    .byte 255,246,207
    .byte 255,247,212
    .byte 255,248,216
    .byte 255,249,221
    .byte 255,249,226
    .byte 255,250,231
    .byte 255,251,235
    .byte 255,252,240
    .byte 255,253,245
    .byte 255,254,250
    .byte 255,255,255

.section .text
.globl _start
.type _start, %function

_start:
    bl seed_rng
    bl install_sigint
    bl get_term_size

    // fuel columns start hot
    adrp x0, srcstate
    add x0, x0, :lo12:srcstate
    mov w1, #200
    mov x2, #MAXW
1:  strb w1, [x0], #1
    subs x2, x2, #1
    b.ne 1b

    mov x0, #1
    adrp x1, esc_enter
    add x1, x1, :lo12:esc_enter
    mov x2, #esc_enter_len
    mov x8, #SYS_WRITE
    svc #0

.main_loop:
    bl seed_bottom_row
    bl propagate_fire
    bl render
    adrp x0, timespec_val
    add x0, x0, :lo12:timespec_val
    mov x1, #0
    mov x8, #SYS_NANOSLEEP
    svc #0
    b .main_loop

// ---- terminal size -> width, height (heat rows), coolmax ----
// width  = min(cols, MAXW)
// height = min((rows-1)*2, MAXH), at least 10, even
// coolmax chosen so total cooling over the height is roughly
// constant whatever the terminal: flames fill a similar fraction
// of the screen in portrait or landscape.
get_term_size:
    mov x0, #1
    mov x1, #TIOCGWINSZ
    adrp x2, winsize
    add x2, x2, :lo12:winsize
    mov x8, #SYS_IOCTL
    svc #0
    adrp x3, winsize
    add x3, x3, :lo12:winsize
    ldrh w4, [x3]                 // rows
    ldrh w5, [x3, #2]             // cols
    cbnz w5, 1f
    mov w4, #24                   // fallback if ioctl failed
    mov w5, #80
1:  cmp w5, #MAXW
    mov w6, #MAXW
    csel w5, w6, w5, hi
    cmp w5, #20
    mov w6, #20
    csel w5, w6, w5, lo
    adrp x3, width
    add x3, x3, :lo12:width
    str x5, [x3]

    sub w4, w4, #1                // spare row: never scroll
    lsl w4, w4, #1                // two heat rows per text row
    cmp w4, #MAXH
    mov w6, #MAXH
    csel w4, w6, w4, hi
    cmp w4, #10
    mov w6, #10
    csel w4, w6, w4, lo
    and w4, w4, #-2               // even
    adrp x3, height
    add x3, x3, :lo12:height
    str x4, [x3]

    mov w6, #520
    udiv w6, w6, w4
    subs w6, w6, #2
    csel w6, wzr, w6, mi
    cmp w6, #12
    mov w7, #12
    csel w6, w7, w6, hi
    adrp x3, coolmax
    add x3, x3, :lo12:coolmax
    str x6, [x3]
    ret

// ---- helpers (from v1) ----
// copy_bytes: x0=src x1=dst x2=len -> x1 advanced
copy_bytes:
    cbz x2, 1f
2:  ldrb w3, [x0], #1
    strb w3, [x1], #1
    subs x2, x2, #1
    b.ne 2b
1:  ret

// append_u8_decimal: w0=value x1=dst -> x1 advanced (clobbers w0,w2-w4)
append_u8_decimal:
    cmp w0, #100
    b.lo 1f
    mov w2, #100
    udiv w4, w0, w2
    msub w0, w4, w2, w0
    add w4, w4, #'0'
    strb w4, [x1], #1
    b 2f
1:  cmp w0, #10
    b.lo 3f
2:  mov w2, #10
    udiv w4, w0, w2
    msub w0, w4, w2, w0
    add w4, w4, #'0'
    strb w4, [x1], #1
3:  add w0, w0, #'0'
    strb w0, [x1], #1
    ret

seed_rng:
    stp x19, x30, [sp, #-16]!
    mov x0, #AT_FDCWD
    adrp x1, urandom_path
    add x1, x1, :lo12:urandom_path
    mov x2, #0
    mov x3, #0
    mov x8, #SYS_OPENAT
    svc #0
    cmp x0, #0
    b.lt 1f
    mov x19, x0
    mov x0, x19
    adrp x1, randstate
    add x1, x1, :lo12:randstate
    mov x2, #8
    mov x8, #SYS_READ
    svc #0
    mov x0, x19
    mov x8, #SYS_CLOSE
    svc #0
    adrp x0, randstate
    add x0, x0, :lo12:randstate
    ldr x0, [x0]
    cbnz x0, 2f
1:  adrp x0, randstate
    add x0, x0, :lo12:randstate
    movz x1, #0xED03
    movk x1, #0xD192, lsl #16
    movk x1, #0x4A32, lsl #32
    movk x1, #0xD1B5, lsl #48
    str x1, [x0]
2:  ldp x19, x30, [sp], #16
    ret

// rand64 -> x0 (clobbers x0-x2)
rand64:
    adrp x2, randstate
    add x2, x2, :lo12:randstate
    ldr x0, [x2]
    mov x1, x0
    lsl x1, x1, #13
    eor x0, x0, x1
    mov x1, x0
    lsr x1, x1, #7
    eor x0, x0, x1
    mov x1, x0
    lsl x1, x1, #17
    eor x0, x0, x1
    str x0, [x2]
    ret

// ---- fuel row: per-column random walk, smoothed ----
// Each column's fuel heat wanders (biased upward, clamped 90..255),
// occasionally guttering. Smoothing across neighbours turns columns
// into patches, which become the tongues of the flame.
seed_bottom_row:
    stp x19, x20, [sp, #-48]!
    stp x21, x22, [sp, #16]
    stp x23, x30, [sp, #32]
    adrp x19, srcstate
    add x19, x19, :lo12:srcstate
    adrp x20, width
    add x20, x20, :lo12:width
    ldr x20, [x20]
    mov x21, #0                   // x
1:  cmp x21, x20
    b.ge 4f
    bl rand64
    and w1, w0, #63
    cbnz w1, 2f
    bl rand64                     // occasional gutter
    and w1, w0, #63
    add w1, w1, #70
    strb w1, [x19, x21]
    b 3f
2:  bl rand64                     // delta = (rand % 45) - 16
    mov x1, #45
    udiv x2, x0, x1
    msub x0, x2, x1, x0
    sub w0, w0, #16
    ldrb w1, [x19, x21]
    add w1, w1, w0
    cmp w1, #255
    mov w2, #255
    csel w1, w2, w1, gt
    cmp w1, #90
    mov w2, #90
    csel w1, w2, w1, lt
    strb w1, [x19, x21]
3:  add x21, x21, #1
    b 1b
4:  // smooth into srctmp, then copy to bottom row and back to srcstate
    adrp x22, srctmp
    add x22, x22, :lo12:srctmp
    mov x21, #0
5:  cmp x21, x20
    b.ge 6f
    sub x0, x21, #1
    cmp x0, #0
    csel x0, xzr, x0, lt
    add x1, x21, #1
    sub x2, x20, #1
    cmp x1, x2
    csel x1, x2, x1, gt
    ldrb w3, [x19, x0]
    ldrb w4, [x19, x21]
    ldrb w5, [x19, x1]
    add w3, w3, w5
    add w3, w3, w4, lsl #1
    lsr w3, w3, #2
    strb w3, [x22, x21]
    add x21, x21, #1
    b 5b
6:  adrp x23, firebuf
    add x23, x23, :lo12:firebuf
    adrp x0, height
    add x0, x0, :lo12:height
    ldr x0, [x0]
    sub x0, x0, #1
    mul x0, x0, x20
    add x23, x23, x0              // bottom row
    mov x21, #0
7:  cmp x21, x20
    b.ge 8f
    ldrb w3, [x22, x21]
    strb w3, [x23, x21]
    strb w3, [x19, x21]
    add x21, x21, #1
    b 7b
8:  ldp x23, x30, [sp, #32]
    ldp x21, x22, [sp, #16]
    ldp x19, x20, [sp], #48
    ret

// ---- propagation ----
// Every cell written every frame. Heat comes from the cell below,
// drifted sideways by -1/0/+1, lightly averaged with the cell
// directly below, minus 1 + random cooling.
// Top-down order, so the row below is still last frame's values.
propagate_fire:
    stp x19, x20, [sp, #-64]!
    stp x21, x22, [sp, #16]
    stp x23, x24, [sp, #32]
    stp x25, x30, [sp, #48]
    adrp x21, firebuf
    add x21, x21, :lo12:firebuf
    adrp x22, width
    add x22, x22, :lo12:width
    ldr x22, [x22]
    adrp x23, height
    add x23, x23, :lo12:height
    ldr x23, [x23]
    adrp x24, coolmax
    add x24, x24, :lo12:coolmax
    ldr x24, [x24]
    add x25, x24, #1              // cooling modulus
    mov x19, #0                   // y
1:  sub x0, x23, #1
    cmp x19, x0
    b.ge 5f
    mov x20, #0                   // x
2:  cmp x20, x22
    b.ge 4f
    bl rand64
    and w9, w0, #3                // drift: ((r+1)>>1)-1 = -1,0,0,+1
    add w9, w9, #1
    lsr w9, w9, #1
    sub w9, w9, #1
    add x10, x20, w9, sxtw        // xa = clamp(x+drift)
    cmp x10, #0
    csel x10, xzr, x10, lt
    sub x11, x22, #1
    cmp x10, x11
    csel x10, x11, x10, gt
    add x0, x19, #1
    mul x0, x0, x22               // below row offset
    add x1, x0, x10
    ldrb w12, [x21, x1]           // below[xa]
    add x1, x0, x20
    ldrb w13, [x21, x1]           // below[x]
    add w12, w12, w12, lsl #1     // 3*below[xa]
    add w12, w12, w13             // + below[x]
    lsr w12, w12, #2
    bl rand64
    udiv x1, x0, x25
    msub x0, x1, x25, x0          // cooling 0..coolmax
    sub w12, w12, w0
    subs w12, w12, #1             // subs: csel below needs the flags
    csel w12, wzr, w12, mi
    mul x0, x19, x22
    add x0, x0, x20
    strb w12, [x21, x0]
    add x20, x20, #1
    b 2b
4:  add x19, x19, #1
    b 1b
5:  ldp x25, x30, [sp, #48]
    ldp x23, x24, [sp, #32]
    ldp x21, x22, [sp, #16]
    ldp x19, x20, [sp], #64
    ret

// ---- render ----
// emit_color: w0=heat, w1=38 (fg) or 48 (bg), x2=out ptr
//   -> x2 advanced; clobbers x0-x9
emit_color:
    stp x19, x30, [sp, #-16]!
    mov x19, x2
    mov w9, w0                    // heat
    mov w8, w1                    // code
    mov w0, #27
    strb w0, [x19], #1
    mov w0, #'['
    strb w0, [x19], #1
    mov w0, w8
    mov x1, x19
    bl append_u8_decimal
    mov x19, x1
    mov w0, #';'
    strb w0, [x19], #1
    mov w0, #'2'
    strb w0, [x19], #1
    adrp x7, palette
    add x7, x7, :lo12:palette
    add x7, x7, w9, uxtw #1
    add x7, x7, w9, uxtw          // palette + heat*3
    mov x6, #3
1:  mov w0, #';'
    strb w0, [x19], #1
    ldrb w0, [x7], #1
    mov x1, x19
    bl append_u8_decimal
    mov x19, x1
    subs x6, x6, #1
    b.ne 1b
    mov w0, #'m'
    strb w0, [x19], #1
    mov x2, x19
    ldp x19, x30, [sp], #16
    ret

render:
    stp x19, x20, [sp, #-80]!
    stp x21, x22, [sp, #16]
    stp x23, x24, [sp, #32]
    stp x25, x26, [sp, #48]
    stp x27, x30, [sp, #64]
    adrp x22, outbuf
    add x22, x22, :lo12:outbuf
    adrp x0, esc_home
    add x0, x0, :lo12:esc_home
    mov x1, x22
    mov x2, #esc_home_len
    bl copy_bytes
    mov x22, x1
    adrp x21, firebuf
    add x21, x21, :lo12:firebuf
    adrp x23, width
    add x23, x23, :lo12:width
    ldr x23, [x23]
    adrp x24, height
    add x24, x24, :lo12:height
    ldr x24, [x24]
    mov x19, #0                   // y, steps of 2
1:  cmp x19, x24
    b.ge 6f
    mov w25, #-1                  // prev fg heat
    mov w26, #-1                  // prev bg heat
    mov x20, #0                   // x
2:  cmp x20, x23
    b.ge 5f
    mul x0, x19, x23
    add x0, x0, x20
    ldrb w27, [x21, x0]           // top heat
    add x0, x0, x23
    ldrb w28, [x21, x0]           // bottom heat
    and w27, w27, #0xfc           // quantise to 64 levels: far fewer
    and w28, w28, #0xfc           // colour escapes, no visible banding
    cmp w27, w25
    b.eq 3f
    mov w25, w27
    mov w0, w27
    mov w1, #38
    mov x2, x22
    bl emit_color
    mov x22, x2
3:  cmp w28, w26
    b.eq 4f
    mov w26, w28
    mov w0, w28
    mov w1, #48
    mov x2, x22
    bl emit_color
    mov x22, x2
4:  mov w0, #0xe2                 // U+2580 upper half block
    strb w0, [x22], #1
    mov w0, #0x96
    strb w0, [x22], #1
    mov w0, #0x80
    strb w0, [x22], #1
    add x20, x20, #1
    b 2b
5:  adrp x0, esc_reset_nl
    add x0, x0, :lo12:esc_reset_nl
    mov x1, x22
    mov x2, #esc_reset_nl_len
    bl copy_bytes
    mov x22, x1
    add x19, x19, #2
    b 1b
6:  adrp x1, outbuf
    add x1, x1, :lo12:outbuf
    sub x2, x22, x1
    mov x0, #1
    mov x8, #SYS_WRITE
    svc #0
    ldp x27, x30, [sp, #64]
    ldp x25, x26, [sp, #48]
    ldp x23, x24, [sp, #32]
    ldp x21, x22, [sp, #16]
    ldp x19, x20, [sp], #80
    ret

// ---- SIGINT: restore terminal, exit ----
install_sigint:
    stp x19, x30, [sp, #-16]!
    adrp x0, sigact
    add x0, x0, :lo12:sigact
    mov x1, #0
    mov x2, #152
1:  str x1, [x0], #8
    subs x2, x2, #8
    b.ne 1b
    adrp x1, sigint_handler
    add x1, x1, :lo12:sigint_handler
    adrp x0, sigact
    add x0, x0, :lo12:sigact
    str x1, [x0]
    mov x0, #2
    adrp x1, sigact
    add x1, x1, :lo12:sigact
    mov x2, #0
    mov x3, #8
    mov x8, #SYS_RT_SIGACTION
    svc #0
    ldp x19, x30, [sp], #16
    ret

sigint_handler:
    mov x0, #1
    adrp x1, esc_exit
    add x1, x1, :lo12:esc_exit
    mov x2, #esc_exit_len
    mov x8, #SYS_WRITE
    svc #0
    mov x0, #0
    mov x8, #SYS_EXIT
    svc #0

.section .note.GNU-stack,"",%progbits
