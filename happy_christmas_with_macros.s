// happy_christmas.s - rotating 3D "HAPPY CHRISTMAS", green phosphor.
// AArch64 Linux (Android/Termux), GNU as syntax - no libc, raw syscalls.
//
// Build:
//   as happy_christmas.s -o happy_christmas.o
//   ld happy_christmas.o -o happy_christmas
// Run: ./happy_christmas   (Ctrl+C to exit; rerun after rotating)
//
// The two lines of text are a vector stroke font (each letter drawn
// as line segments on an 8x12 grid; CHRISTMAS letters are 11x14
// world units at advance 16, HAPPY letters stretch to 15 wide at
// advance 21), extruded in z: front face at z=+3, back face at
// z=-3, with a connecting edge at every stroke endpoint, so the
// letters are genuinely three-dimensional wireframes. The back
// face is drawn at half intensity (its vertices are the second
// half of the table) so the extrusion reads as depth without
// filling the letter counters. The strokes are listed once, in the
// `glyphs` macro; both faces, the edge list and the counts are
// generated from it at assembly time (194 vertices, 241 edges).
// Same engine as christmas_tree.s / green_polyhedra.s: terminal size
// from TIOCGWINSZ, upper-half-block pixels (two per cell), truecolour
// escapes only on shade change, intensity buffer decaying to 1/4
// each frame for phosphor trails, depth-shaded Bresenham lines,
// falling snow. All integer/fixed-point maths; vertices are signed
// bytes, rotation uses a 256-entry sine table scaled by 127.
//
// The text spins about the vertical (Y) axis, one step per frame
// (256 steps = full turn, about 10 s at 40 ms/frame), with a slow
// X-axis wobble so the extrusion catches the light. Projection
// scales x with terminal width and y with terminal height
// separately, so CHRISTMAS fills the width in portrait (~50 cols)
// and landscape alike; letters come out tall and narrow in
// portrait, which is the price of nine letters across a phone.
//
// Knobs: the angle_y increment in the main loop (spin speed; 2 =
// twice as fast, -1 = other way), the angle_x wobble amplitude
// (asr #6) and centre (#2) in the main loop, NFLAKES below, the
// decay in decay_buffer, and the 40 ms frame time in timespec_val.

.equ MAXW, 160
.equ MAXH, 100                    // pixel rows (2 per text row)
.equ MAXV, 256
.equ NFLAKES, 40

.equ SYS_IOCTL, 29
.equ SYS_WRITE, 64
.equ SYS_EXIT, 93
.equ SYS_NANOSLEEP, 101
.equ SYS_RT_SIGACTION, 134
.equ TIOCGWINSZ, 0x5413

// ======== macros ========
// x16/w16 is the macros' private scratch register; nothing else uses it.

// ---- memory ----
.macro addr reg, sym              // reg = &sym
    adrp \reg, \sym
    add \reg, \reg, :lo12:\sym
.endm
.macro load reg, sym              // reg = sym (64-bit global)
    adrp \reg, \sym
    ldr \reg, [\reg, :lo12:\sym]
.endm
.macro store reg, sym             // sym = reg
    adrp x16, \sym
    str \reg, [x16, :lo12:\sym]
.endm
.macro loadi reg, arr, idx        // reg = arr[idx]
    addr x16, \arr
    ldr \reg, [x16, \idx, lsl #3]
.endm
.macro storei reg, arr, idx       // arr[idx] = reg
    addr x16, \arr
    str \reg, [x16, \idx, lsl #3]
.endm

// ---- stack: registers in pairs, same list for push and pop ----
.macro push a, b, rest:vararg
    stp \a, \b, [sp, #-16]!
    .ifnb \rest
    push \rest
    .endif
.endm
.macro pop a, b, rest:vararg
    .ifnb \rest
    pop \rest
    .endif
    ldp \a, \b, [sp], #16
.endm

// ---- syscalls and output ----
.macro syscall nr
    mov x8, #\nr
    svc #0
.endm
.macro write_str sym              // write(1, sym, sym_len)
    mov x0, #1
    addr x1, \sym
    mov x2, #\sym\()_len
    syscall SYS_WRITE
.endm
.macro append_str sym             // copy sym to the output cursor x22
    addr x0, \sym
    mov x1, x22
    mov x2, #\sym\()_len
    bl copy_bytes
    mov x22, x1
.endm
.macro emit ptr, bytes:vararg     // *ptr++ = each byte; clobbers w0
    .irp c, \bytes
    mov w0, #\c
    strb w0, [\ptr], #1
    .endr
.endm

// ---- arithmetic ----
// clamp w-register to lo..hi; pass hi, lo as conditions for unsigned
.macro clamp reg, min, max, above=gt, below=lt
    mov w16, #\max
    cmp \reg, w16
    csel \reg, w16, \reg, \above
    mov w16, #\min
    cmp \reg, w16
    csel \reg, w16, \reg, \below
.endm
// dist = |to - from|, sign = +1/-1 (globals from, to; clobbers x16)
.macro delta dist, sign, from, to
    load \dist, \to
    load x16, \from
    subs \dist, \dist, x16
    mov \sign, #1
    cneg \dist, \dist, lt
    cneg \sign, \sign, lt
.endm
.macro add_to sym, inc            // sym += inc (globals); clobbers x4, x5
    load x4, \sym
    load x5, \inc
    add x4, x4, x5
    store x4, \sym
.endm
// (a, b) = (a cos - b sin, a sin + b cos) >> 7; clobbers w0-w2, w27
.macro rotate a, b, angle
    load x0, \angle
    bl sin_of
    mov w27, w0
    load x0, \angle
    bl cos_of
    mul w1, \a, w0
    msub w1, \b, w27, w1
    mul w2, \a, w27
    madd w2, \b, w0, w2
    asr \a, w1, #7
    asr \b, w2, #7
.endm

// ---- data ----
.macro quads names:vararg         // 8-byte zeroed globals
    .irp name, \names
\name: .skip 8
    .endr
.endm

// The lettering. Each line is one stroke, a polyline of x,y points;
// `op` is the macro applied to every stroke.
.macro glyphs op
    // H
    \op -50,5, -50,19
    \op -35,5, -35,19
    \op -50,12, -35,12
    // A
    \op -29,5, -22,19, -14,5
    \op -28,9, -16,9
    // P
    \op -8,5, -8,19, 3,19, 7,16, 7,13, 3,10, -8,10
    // P
    \op 13,5, 13,19, 24,19, 28,16, 28,13, 24,10, 13,10
    // Y
    \op 34,19, 41,12, 49,19
    \op 41,12, 41,5

    // C
    \op -59,-8, -62,-5, -68,-5, -70,-8, -70,-17, -68,-19, -62,-19, -59,-17
    // H
    \op -54,-19, -54,-5
    \op -43,-19, -43,-5
    \op -54,-12, -43,-12
    // R
    \op -38,-19, -38,-5, -30,-5, -27,-8, -27,-11, -30,-14, -38,-14
    \op -33,-14, -27,-19
    // I
    \op -17,-19, -17,-5
    \op -21,-5, -13,-5
    \op -21,-19, -13,-19
    // S
    \op 5,-8, 2,-5, -4,-5, -6,-8, -6,-10, -4,-12, 2,-12, 5,-15, 5,-17, 2,-19, -4,-19, -6,-17
    // T
    \op 10,-5, 21,-5
    \op 15,-5, 15,-19
    // M
    \op 26,-19, 26,-5, 31,-12, 37,-5, 37,-19
    // A
    \op 42,-19, 47,-5, 53,-19
    \op 43,-15, 51,-15
    // S
    \op 69,-8, 66,-5, 60,-5, 58,-8, 58,-10, 60,-12, 66,-12, 69,-15, 69,-17, 66,-19, 60,-19, 58,-17
.endm

// The stroke operations: count points and segments, emit the
// vertices of one face, emit the segments of both faces.
.macro op_count x, y, rest:vararg
    .set npoints, npoints + 1
    .ifnb \rest
    .set nsegs, nsegs + 1
    op_count \rest
    .endif
.endm
.macro op_front x, y, rest:vararg
    .byte \x, \y, 3
    .ifnb \rest
    op_front \rest
    .endif
.endm
.macro op_back x, y, rest:vararg
    .byte \x, \y, -3
    .ifnb \rest
    op_back \rest
    .endif
.endm
.macro op_edges x, y, rest:vararg
    .ifnb \rest
    .byte v, v + 1, v + npoints, v + npoints + 1
    .endif
    .set v, v + 1
    .ifnb \rest
    op_edges \rest
    .endif
.endm

.macro scaled sign, vals:vararg    // .byte sign*val, ...
    .irp s, \vals
    .byte \sign * \s
    .endr
.endm
.macro half_sine sign             // sin*127 over half a turn, times sign
    scaled \sign, 0, 3, 6, 9, 12, 16, 19, 22, 25, 28, 31, 34, 37, 40, 43, 46
    scaled \sign, 49, 51, 54, 57, 60, 63, 65, 68, 71, 73, 76, 78, 81, 83, 85, 88
    scaled \sign, 90, 92, 94, 96, 98, 100, 102, 104, 106, 107, 109, 111, 112, 113, 115, 116
    scaled \sign, 117, 118, 120, 121, 122, 122, 123, 124, 125, 125, 126, 126, 126, 127, 127, 127
    scaled \sign, 127, 127, 127, 127, 126, 126, 126, 125, 125, 124, 123, 122, 122, 121, 120, 118
    scaled \sign, 117, 116, 115, 113, 112, 111, 109, 107, 106, 104, 102, 100, 98, 96, 94, 92
    scaled \sign, 90, 88, 85, 83, 81, 78, 76, 73, 71, 68, 65, 63, 60, 57, 54, 51
    scaled \sign, 49, 46, 43, 40, 37, 34, 31, 28, 25, 22, 19, 16, 12, 9, 6, 3
.endm

// ======== data ========
.section .bss
.balign 8
quads width, height               // height in pixel rows, even
quads angle_x, angle_y, angle_z, shape_idx, frame_ctr, rng_state
// line-drawing state (globals keep the Bresenham code simple);
// lint is intensity scaled x256
quads lx0, ly0, lx1, ly1, lint, ldi, ldx, ldy, lsx, lsy, lerr
projx:    .skip MAXV * 8
projy:    .skip MAXV * 8
proji:    .skip MAXV * 8          // intensity per vertex
snow_x:   .skip NFLAKES * 8
snow_y:   .skip NFLAKES * 8
snow_v:   .skip NFLAKES * 8
sigact:   .skip 152
winsize:  .skip 8
pixbuf:   .skip MAXW * MAXH       // intensity 0..255
outbuf:   .skip 420000

.section .data
.balign 8
timespec_val: .quad 0, 40000000   // 40 ms per frame
shape_ptrs:   .quad text_data

esc_enter: .ascii "\033[?1049h\033[?25l\033[2J"
esc_enter_len = . - esc_enter
esc_home: .ascii "\033[H"
esc_home_len = . - esc_home
esc_reset_nl: .ascii "\033[0m\n"
esc_reset_nl_len = . - esc_reset_nl
esc_exit: .ascii "\033[0m\033[?25h\033[?1049l"
esc_exit_len = . - esc_exit

.set npoints, 0                   // per face
.set nsegs, 0
glyphs op_count
.if 2 * npoints > 255 || 2 * nsegs + npoints > 255
    .error "too many vertices or edges: counts and indices are bytes"
.endif

text_data:
    .byte 2 * npoints, 2 * nsegs + npoints  // vertex count, edge count
    glyphs op_front
    glyphs op_back
    .set v, 0
    glyphs op_edges
    .set v, 0
    .rept npoints                 // front-to-back connecting edges
    .byte v, v + npoints
    .set v, v + 1
    .endr
sin_table:
    half_sine 1
    half_sine -1
palette:
    .byte 0,16,4
    .byte 6,35,9
    .byte 7,43,12
    .byte 9,53,14
    .byte 11,65,18
    .byte 14,78,21
    .byte 16,92,25
    .byte 19,107,29
    .byte 22,123,34
    .byte 25,140,39
    .byte 28,157,43
    .byte 31,175,49
    .byte 34,194,54
    .byte 38,214,59
    .byte 42,234,65
    .byte 45,255,71

// ======== code ========
.section .text
.globl _start
.type _start, %function

_start:
    bl install_sigint
    bl get_term_size
    bl init_snow
    mov x1, #2                    // slight tilt; wobble takes over below
    store x1, angle_x
    write_str esc_enter

.main_loop:
    bl decay_buffer
    bl project_shape
    bl draw_edges
    bl update_snow
    bl render
    // advance angles (256 = full turn)
    load x0, frame_ctr
    add x0, x0, #1
    store x0, frame_ctr
    bl sin_of                     // wobble: angle_x = 2 + sin(frame)/64
    asr w0, w0, #6                // -2..1, so angle_x swings 0..3
    add w0, w0, #2
    store x0, angle_x
    load x1, angle_y
    add x1, x1, #1                // spin: 1 step/frame, ~10 s per turn
    and x1, x1, #255
    store x1, angle_y
    addr x0, timespec_val
    mov x1, #0
    syscall SYS_NANOSLEEP
    b .main_loop

// ---- terminal size ----
get_term_size:
    mov x0, #1
    mov x1, #TIOCGWINSZ
    addr x2, winsize
    syscall SYS_IOCTL
    addr x3, winsize
    ldrh w4, [x3]
    ldrh w5, [x3, #2]
    cbnz w5, 1f
    mov w4, #24
    mov w5, #80
1:  clamp w5, 20, MAXW, hi, lo
    store x5, width
    sub w4, w4, #1                // spare row at the bottom
    lsl w4, w4, #1
    clamp w4, 10, MAXH, hi, lo
    and w4, w4, #-2
    store x4, height
    ret

// phosphor decay: intensity *= 1/4
decay_buffer:
    addr x0, pixbuf
    load x1, width
    load x2, height
    mul x1, x1, x2
1:  ldrb w2, [x0]
    lsr w3, w2, #2                // *1/4: short trails, dense lettering
    strb w3, [x0], #1
    subs x1, x1, #1
    b.ne 1b
    ret

// sin_of: w0 = angle 0..255 -> w0 = sin*127 (signed)
// cos_of: same, shifted a quarter turn. Clobber x1.
sin_of:
    and w0, w0, #255
    addr x1, sin_table
    ldrsb w0, [x1, x0]
    ret
cos_of:
    add w0, w0, #64
    b sin_of

// ---- rotate + project every vertex of the current shape ----
// x19 = vertex ptr, x20 = count, x21 = i, x22 = width, x23 = height
// w24,w25,w26 = x,y,z being rotated; w27 = scratch angle trig
project_shape:
    push x19, x20, x21, x22, x23, x24, x25, x26, x27, x30
    load x0, shape_idx
    loadi x19, shape_ptrs, x0
    ldrb w20, [x19]               // vertex count
    add x19, x19, #2              // skip counts
    load x22, width
    load x23, height
    mov x21, #0
1:  cmp x21, x20
    b.ge 9f
    ldrsb w24, [x19], #1
    ldrsb w25, [x19], #1
    ldrsb w26, [x19], #1
    rotate w25, w26, angle_x      // y,z
    rotate w26, w24, angle_y      // z,x
    rotate w24, w25, angle_z      // x,y
    // perspective: denom = 260 - z (z toward viewer)
    mov w0, #260
    sub w0, w0, w26
    // sx = width/2 + x*width*5 / (3*denom)   (~ x*width/156 at z=0,
    // so the 141-unit-wide CHRISTMAS line fills ~90% of the width)
    mul w2, w24, w22
    mov w3, #5
    mul w2, w2, w3
    mov w3, #3
    mul w3, w3, w0
    sdiv w2, w2, w3
    add w2, w2, w22, lsr #1       // sx
    // sy = height/2 - y*height*13 / (4*denom)  (~ y*height/80 at
    // z=0, so the two lines together fill ~half the pixel height)
    mul w4, w25, w23
    mov w3, #13
    mul w4, w4, w3
    lsl w3, w0, #2
    sdiv w4, w4, w3
    lsr w3, w23, #1
    sub w4, w3, w4                // sy (y up -> row down)
    // intensity from depth: 170 + z, clamped 50..255
    add w5, w26, #170
    clamp w5, 50, 255
    cmp x21, x20, lsr #1          // back-face vertices are the second half
    b.lo 2f
    lsr w5, w5, #1                // back face at half intensity
2:  storei x2, projx, x21
    storei x4, projy, x21
    storei x5, proji, x21
    add x21, x21, #1
    b 1b
9:  pop x19, x20, x21, x22, x23, x24, x25, x26, x27, x30
    ret

// ---- draw every edge ----
draw_edges:
    push x19, x20, x21, x22, x23, x24, x29, x30
    load x0, shape_idx
    loadi x19, shape_ptrs, x0
    ldrb w20, [x19]               // verts
    ldrb w21, [x19, #1]           // edges
    add x19, x19, #2
    add x19, x19, x20, lsl #1
    add x19, x19, x20             // edge list = data + 2 + 3*verts
    mov x22, #0
1:  cmp x22, x21
    b.ge 9f
    ldrb w23, [x19], #1           // a
    ldrb w24, [x19], #1           // b
    // load endpoints into line globals
    .irp axis, x, y
    loadi x1, proj\axis, x23
    store x1, l\axis\()0
    loadi x1, proj\axis, x24
    store x1, l\axis\()1
    .endr
    loadi x1, proji, x23
    lsl x1, x1, #8
    store x1, lint
    loadi x3, proji, x24
    lsl x3, x3, #8
    sub x3, x3, x1                // total intensity change x256
    // steps = max(|dx|, |dy|), at least 1
    delta x1, x4, lx0, lx1
    delta x2, x4, ly0, ly1
    cmp x1, x2
    csel x1, x1, x2, gt
    cmp x1, #1
    csinc x1, x1, xzr, ge
    sdiv x3, x3, x1
    store x3, ldi
    bl draw_line
    add x22, x22, #1
    b 1b
9:  pop x19, x20, x21, x22, x23, x24, x29, x30
    ret

// ---- Bresenham line over the globals ----
draw_line:
    push x19, x30
    delta x1, x4, lx0, lx1        // dx = |x1-x0|, sx = sign
    store x1, ldx
    store x4, lsx
    delta x3, x4, ly0, ly1        // dy = -|y1-y0|, sy = sign
    neg x3, x3
    store x3, ldy
    store x4, lsy
    add x1, x1, x3
    store x1, lerr
3:  bl plot_point
    .irp axis, x, y               // done when both coordinates match
    load x1, l\axis\()0
    load x2, l\axis\()1
    cmp x1, x2
    b.ne 4f
    .endr
    pop x19, x30
    ret
4:  load x1, lerr
    lsl x2, x1, #1                // e2
    load x3, ldy
    cmp x2, x3
    b.lt 5f
    add x1, x1, x3
    add_to lx0, lsx
5:  load x3, ldx
    cmp x2, x3
    b.gt 6f
    add x1, x1, x3
    add_to ly0, lsy
6:  store x1, lerr
    add_to lint, ldi
    b 3b

plot_point:
    load x1, lx0
    cmp x1, #0
    b.lt 9f
    load x2, width
    cmp x1, x2
    b.ge 9f
    load x3, ly0
    cmp x3, #0
    b.lt 9f
    load x4, height
    cmp x3, x4
    b.ge 9f
    madd x3, x3, x2, x1           // offset = y*width + x
    addr x0, pixbuf
    load x1, lint
    asr x1, x1, #8
    clamp w1, 0, 255
    ldrb w2, [x0, x3]
    cmp w1, w2
    b.le 9f
    strb w1, [x0, x3]
9:  ret


// ---- phosphor snow ----
// xorshift64 RNG; state must never be zero.
next_rand:                        // -> x0 = random 64-bit
    load x0, rng_state
    eor x0, x0, x0, lsl #13
    eor x0, x0, x0, lsr #7
    eor x0, x0, x0, lsl #17
    store x0, rng_state
    ret

rand_below:                       // x0 = bound -> x0 in [0, bound)
    push x19, x30
    mov x19, x0
    bl next_rand
    udiv x1, x0, x19
    msub x0, x1, x19, x0
    pop x19, x30
    ret

init_snow:
    push x19, x30
    movz x1, #0x9e37
    movk x1, #0x79b9, lsl #16
    movk x1, #0x7f4a, lsl #32
    movk x1, #0x9e37, lsl #48
    store x1, rng_state
    mov x19, #0                   // i
1:  cmp x19, #NFLAKES
    b.ge 9f
    load x0, width
    bl rand_below
    storei x0, snow_x, x19
    load x0, height
    bl rand_below
    storei x0, snow_y, x19
    bl next_rand
    and x0, x0, #3
    cmp x0, #3
    mov x0, #1
    cinc x0, x0, eq               // fall speed 1, occasionally 2
    storei x0, snow_v, x19
    add x19, x19, #1
    b 1b
9:  pop x19, x30
    ret

// move every flake, wrap at the edges, plot into pixbuf (max-blend)
update_snow:
    push x19, x20, x21, x22, x23, x30
    load x21, width
    load x22, height
    load x23, frame_ctr           // for drift
    mov x19, #0                   // i
1:  cmp x19, #NFLAKES
    b.ge 9f
    loadi x20, snow_y, x19
    loadi x3, snow_v, x19
    add x20, x20, x3
    cmp x20, x22
    b.lt 2f
    mov x20, #0                   // back to the top, new column
    mov x0, x21
    bl rand_below
    storei x0, snow_x, x19
2:  storei x20, snow_y, x19
    // sideways drift: +1 on one frame in 16, -1 eight frames later
    add x0, x19, x23
    and x0, x0, #15
    loadi x2, snow_x, x19
    cmp x0, #0
    b.ne 4f
    add x2, x2, #1
    cmp x2, x21
    csel x2, xzr, x2, ge
    b 5f
4:  cmp x0, #8
    b.ne 5f
    sub x2, x2, #1
    cmp x2, #0
    b.ge 5f
    sub x2, x21, #1
5:  storei x2, snow_x, x19
    // plot: brightness 80..143 by flake index
    madd x0, x20, x21, x2         // offset = y*width + x
    addr x1, pixbuf
    mov x3, #37
    mul x3, x19, x3
    and x3, x3, #63
    add x3, x3, #80               // dimmer than the lettering
    ldrb w4, [x1, x0]
    cmp w3, w4
    b.le 6f
    strb w3, [x1, x0]
6:  add x19, x19, #1
    b 1b
9:  pop x19, x20, x21, x22, x23, x30
    ret

// ---- helpers from the fire demo ----
copy_bytes:
    cbz x2, 1f
2:  ldrb w3, [x0], #1
    strb w3, [x1], #1
    subs x2, x2, #1
    b.ne 2b
1:  ret

.macro digit div                  // emit w0 / div, leave the remainder
    mov w2, #\div
    udiv w4, w0, w2
    msub w0, w4, w2, w0
    add w4, w4, #'0'
    strb w4, [x1], #1
.endm
append_u8_decimal:                // w0 = value, x1 = out -> x1 advanced
    cmp w0, #10
    b.lo 3f
    cmp w0, #100
    b.lo 2f
    digit 100
2:  digit 10
3:  digit 1
    ret

// emit_color: w0 = shade 0..15, w1 = 38/48, x2 = out -> x2 advanced
emit_color:
    push x19, x30
    mov x19, x2
    mov w9, w0
    mov w8, w1
    emit x19, 27, '['
    mov w0, w8
    mov x1, x19
    bl append_u8_decimal
    mov x19, x1
    emit x19, ';', '2'
    addr x7, palette
    add x7, x7, w9, uxtw #1
    add x7, x7, w9, uxtw
    mov x6, #3
1:  emit x19, ';'
    ldrb w0, [x7], #1
    mov x1, x19
    bl append_u8_decimal
    mov x19, x1
    subs x6, x6, #1
    b.ne 1b
    emit x19, 'm'
    mov x2, x19
    pop x19, x30
    ret

// emit a colour escape only if this shade differs from the last one
.macro set_shade shade, last, code
    cmp \shade, \last
    b.eq 3f
    mov \last, \shade
    mov w0, \shade
    mov w1, #\code
    mov x2, x22
    bl emit_color
    mov x22, x2
3:
.endm

// x19 = row, x20 = column, x21 = pixbuf, x22 = output cursor,
// x23 = width, x24 = height, w25/w26 = last fg/bg shade
render:
    push x19, x20, x21, x22, x23, x24, x25, x26, x27, x28, x29, x30
    addr x22, outbuf
    append_str esc_home
    addr x21, pixbuf
    load x23, width
    load x24, height
    mov x19, #0
1:  cmp x19, x24
    b.ge 6f
    mov w25, #-1
    mov w26, #-1
    mov x20, #0
2:  cmp x20, x23
    b.ge 5f
    madd x0, x19, x23, x20
    ldrb w27, [x21, x0]
    lsr w27, w27, #4              // shade 0..15
    add x0, x0, x23
    ldrb w28, [x21, x0]
    lsr w28, w28, #4
    set_shade w27, w25, 38        // foreground: upper pixel
    set_shade w28, w26, 48        // background: lower pixel
    emit x22, 0xe2, 0x96, 0x80    // upper half block
    add x20, x20, #1
    b 2b
5:  append_str esc_reset_nl
    add x19, x19, #2
    b 1b
6:  addr x1, outbuf
    sub x2, x22, x1
    mov x0, #1
    syscall SYS_WRITE
    pop x19, x20, x21, x22, x23, x24, x25, x26, x27, x28, x29, x30
    ret

install_sigint:                   // sigact is in .bss, already zero
    addr x1, sigint_handler
    store x1, sigact
    mov x0, #2
    addr x1, sigact
    mov x2, #0
    mov x3, #8
    syscall SYS_RT_SIGACTION
    ret

sigint_handler:
    write_str esc_exit
    mov x0, #0
    syscall SYS_EXIT

.section .note.GNU-stack,"",%progbits
