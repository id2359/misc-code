// green_polyhedra.s - demoscene wireframe polyhedra, green phosphor.
// AArch64 Linux (Android/Termux), GNU as syntax - no libc, raw syscalls.
//
// Build:
//   as green_polyhedra.s -o green_polyhedra.o
//   ld green_polyhedra.o -o green_polyhedra
// Run: ./green_polyhedra     (Ctrl+C to exit; rerun after rotating)
//
// The five Platonic solids, tumbling in turn, drawn as glowing green
// wireframes on a dark green screen. All integer/fixed-point maths:
// vertices are signed bytes, rotation uses a 256-entry sine table
// scaled by 127, projection is one integer divide per vertex.
// Rendering reuses the fire demo's tricks: terminal size from
// TIOCGWINSZ, upper-half-block characters (two near-square pixels
// per cell), truecolour escapes only when the shade changes.
// The intensity buffer decays to 5/8 each frame instead of
// being cleared, which leaves phosphor trails behind the edges.

.equ MAXW, 160
.equ MAXH, 100                    // pixel rows (2 per text row)
.equ MAXV, 20
.equ NSHAPES, 5
.equ FRAMES_PER_SHAPE, 200

.equ SYS_IOCTL, 29
.equ SYS_WRITE, 64
.equ SYS_EXIT, 93
.equ SYS_NANOSLEEP, 101
.equ SYS_RT_SIGACTION, 134
.equ TIOCGWINSZ, 0x5413

.section .bss
pixbuf:   .skip MAXW * MAXH       // intensity 0..255
outbuf:   .skip 420000
projx:    .skip MAXV * 8
projy:    .skip MAXV * 8
proji:    .skip MAXV * 8          // intensity per vertex
sigact:   .skip 152
winsize:  .skip 8
width:    .skip 8
height:   .skip 8                 // pixel rows, even
angle_x:  .skip 8
angle_y:  .skip 8
angle_z:  .skip 8
shape_idx: .skip 8
frame_ctr: .skip 8
// line-drawing state (globals keep the Bresenham code simple)
lx0: .skip 8
ly0: .skip 8
lx1: .skip 8
ly1: .skip 8
lint: .skip 8                     // intensity, scaled x256
ldi: .skip 8
ldx: .skip 8
ldy: .skip 8
lsx: .skip 8
lsy: .skip 8
lerr: .skip 8

.section .data
esc_enter: .ascii "\033[?1049h\033[?25l\033[2J"
esc_enter_len = . - esc_enter
esc_home: .ascii "\033[H"
esc_home_len = . - esc_home
esc_reset_nl: .ascii "\033[0m\n"
esc_reset_nl_len = . - esc_reset_nl
esc_name: .ascii "\033[38;2;40;220;90m"
esc_name_len = . - esc_name
esc_exit: .ascii "\033[0m\033[?25h\033[?1049l"
esc_exit_len = . - esc_exit
timespec_val: .quad 0, 40000000   // 40 ms per frame

tetrahedron_data:
    .byte 4, 6
    .byte 48, 48, 48
    .byte 48, -48, -48
    .byte -48, 48, -48
    .byte -48, -48, 48
    .byte 0, 1
    .byte 0, 2
    .byte 0, 3
    .byte 1, 2
    .byte 1, 3
    .byte 2, 3
tetrahedron_name: .asciz "TETRAHEDRON"
tetrahedron_name_len = . - tetrahedron_name - 1
cube_data:
    .byte 8, 12
    .byte -42, -42, -42
    .byte -42, -42, 42
    .byte -42, 42, -42
    .byte -42, 42, 42
    .byte 42, -42, -42
    .byte 42, -42, 42
    .byte 42, 42, -42
    .byte 42, 42, 42
    .byte 0, 1
    .byte 0, 2
    .byte 0, 4
    .byte 1, 3
    .byte 1, 5
    .byte 2, 3
    .byte 2, 6
    .byte 3, 7
    .byte 4, 5
    .byte 4, 6
    .byte 5, 7
    .byte 6, 7
cube_name: .asciz "CUBE"
cube_name_len = . - cube_name - 1
octahedron_data:
    .byte 6, 12
    .byte 68, 0, 0
    .byte -68, 0, 0
    .byte 0, 68, 0
    .byte 0, -68, 0
    .byte 0, 0, 68
    .byte 0, 0, -68
    .byte 0, 2
    .byte 0, 3
    .byte 0, 4
    .byte 0, 5
    .byte 1, 2
    .byte 1, 3
    .byte 1, 4
    .byte 1, 5
    .byte 2, 4
    .byte 2, 5
    .byte 3, 4
    .byte 3, 5
octahedron_name: .asciz "OCTAHEDRON"
octahedron_name_len = . - octahedron_name - 1
icosahedron_data:
    .byte 12, 30
    .byte 0, -40, -65
    .byte -40, -65, 0
    .byte -65, 0, -40
    .byte 0, -40, 65
    .byte -40, 65, 0
    .byte -65, 0, 40
    .byte 0, 40, -65
    .byte 40, -65, 0
    .byte 65, 0, -40
    .byte 0, 40, 65
    .byte 40, 65, 0
    .byte 65, 0, 40
    .byte 0, 1
    .byte 0, 2
    .byte 0, 6
    .byte 0, 7
    .byte 0, 8
    .byte 1, 2
    .byte 1, 3
    .byte 1, 5
    .byte 1, 7
    .byte 2, 4
    .byte 2, 5
    .byte 2, 6
    .byte 3, 5
    .byte 3, 7
    .byte 3, 9
    .byte 3, 11
    .byte 4, 5
    .byte 4, 6
    .byte 4, 9
    .byte 4, 10
    .byte 5, 9
    .byte 6, 8
    .byte 6, 10
    .byte 7, 8
    .byte 7, 11
    .byte 8, 10
    .byte 8, 11
    .byte 9, 10
    .byte 9, 11
    .byte 10, 11
icosahedron_name: .asciz "ICOSAHEDRON"
icosahedron_name_len = . - icosahedron_name - 1
dodecahedron_data:
    .byte 20, 30
    .byte -40, -40, -40
    .byte -40, -40, 40
    .byte -40, 40, -40
    .byte -40, 40, 40
    .byte 40, -40, -40
    .byte 40, -40, 40
    .byte 40, 40, -40
    .byte 40, 40, 40
    .byte 0, -25, -65
    .byte -25, -65, 0
    .byte -65, 0, -25
    .byte 0, -25, 65
    .byte -25, 65, 0
    .byte -65, 0, 25
    .byte 0, 25, -65
    .byte 25, -65, 0
    .byte 65, 0, -25
    .byte 0, 25, 65
    .byte 25, 65, 0
    .byte 65, 0, 25
    .byte 0, 8
    .byte 0, 9
    .byte 0, 10
    .byte 1, 9
    .byte 1, 11
    .byte 1, 13
    .byte 2, 10
    .byte 2, 12
    .byte 2, 14
    .byte 3, 12
    .byte 3, 13
    .byte 3, 17
    .byte 4, 8
    .byte 4, 15
    .byte 4, 16
    .byte 5, 11
    .byte 5, 15
    .byte 5, 19
    .byte 6, 14
    .byte 6, 16
    .byte 6, 18
    .byte 7, 17
    .byte 7, 18
    .byte 7, 19
    .byte 8, 14
    .byte 9, 15
    .byte 10, 13
    .byte 11, 17
    .byte 12, 18
    .byte 16, 19
dodecahedron_name: .asciz "DODECAHEDRON"
dodecahedron_name_len = . - dodecahedron_name - 1
shape_ptrs:
    .quad tetrahedron_data
    .quad cube_data
    .quad octahedron_data
    .quad icosahedron_data
    .quad dodecahedron_data
name_ptrs:
    .quad tetrahedron_name
    .quad cube_name
    .quad octahedron_name
    .quad icosahedron_name
    .quad dodecahedron_name
name_lens:
    .quad tetrahedron_name_len
    .quad cube_name_len
    .quad octahedron_name_len
    .quad icosahedron_name_len
    .quad dodecahedron_name_len
sin_table:
    .byte 0, 3, 6, 9, 12, 16, 19, 22, 25, 28, 31, 34, 37, 40, 43, 46, 49, 51, 54, 57, 60, 63, 65, 68, 71, 73, 76, 78, 81, 83, 85, 88, 90, 92, 94, 96, 98, 100, 102, 104, 106, 107, 109, 111, 112, 113, 115, 116, 117, 118, 120, 121, 122, 122, 123, 124, 125, 125, 126, 126, 126, 127, 127, 127, 127, 127, 127, 127, 126, 126, 126, 125, 125, 124, 123, 122, 122, 121, 120, 118, 117, 116, 115, 113, 112, 111, 109, 107, 106, 104, 102, 100, 98, 96, 94, 92, 90, 88, 85, 83, 81, 78, 76, 73, 71, 68, 65, 63, 60, 57, 54, 51, 49, 46, 43, 40, 37, 34, 31, 28, 25, 22, 19, 16, 12, 9, 6, 3, 0, -3, -6, -9, -12, -16, -19, -22, -25, -28, -31, -34, -37, -40, -43, -46, -49, -51, -54, -57, -60, -63, -65, -68, -71, -73, -76, -78, -81, -83, -85, -88, -90, -92, -94, -96, -98, -100, -102, -104, -106, -107, -109, -111, -112, -113, -115, -116, -117, -118, -120, -121, -122, -122, -123, -124, -125, -125, -126, -126, -126, -127, -127, -127, -127, -127, -127, -127, -126, -126, -126, -125, -125, -124, -123, -122, -122, -121, -120, -118, -117, -116, -115, -113, -112, -111, -109, -107, -106, -104, -102, -100, -98, -96, -94, -92, -90, -88, -85, -83, -81, -78, -76, -73, -71, -68, -65, -63, -60, -57, -54, -51, -49, -46, -43, -40, -37, -34, -31, -28, -25, -22, -19, -16, -12, -9, -6, -3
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


.section .text
.globl _start
.type _start, %function

_start:
    bl install_sigint
    bl get_term_size
    mov x0, #1
    adrp x1, esc_enter
    add x1, x1, :lo12:esc_enter
    mov x2, #esc_enter_len
    mov x8, #SYS_WRITE
    svc #0

.main_loop:
    bl decay_buffer
    bl project_shape
    bl draw_edges
    bl render
    // advance angles (256 = full turn)
    adrp x0, angle_x
    add x0, x0, :lo12:angle_x
    ldr x1, [x0]
    add x1, x1, #1
    and x1, x1, #255
    str x1, [x0]
    adrp x0, angle_y
    add x0, x0, :lo12:angle_y
    ldr x1, [x0]
    add x1, x1, #2
    and x1, x1, #255
    str x1, [x0]
    adrp x0, angle_z
    add x0, x0, :lo12:angle_z
    ldr x1, [x0]
    add x1, x1, #1
    and x1, x1, #255
    str x1, [x0]
    // next shape every FRAMES_PER_SHAPE frames
    adrp x0, frame_ctr
    add x0, x0, :lo12:frame_ctr
    ldr x1, [x0]
    add x1, x1, #1
    cmp x1, #FRAMES_PER_SHAPE
    b.lo 1f
    mov x1, #0
    str x1, [x0]                  // store before clear_buffer clobbers x0/x1
    adrp x2, shape_idx
    add x2, x2, :lo12:shape_idx
    ldr x3, [x2]
    add x3, x3, #1
    cmp x3, #NSHAPES
    csel x3, xzr, x3, ge
    str x3, [x2]
    bl clear_buffer
    b 2f
1:  str x1, [x0]
2:
    adrp x0, timespec_val
    add x0, x0, :lo12:timespec_val
    mov x1, #0
    mov x8, #SYS_NANOSLEEP
    svc #0
    b .main_loop

// ---- terminal size ----
get_term_size:
    mov x0, #1
    mov x1, #TIOCGWINSZ
    adrp x2, winsize
    add x2, x2, :lo12:winsize
    mov x8, #SYS_IOCTL
    svc #0
    adrp x3, winsize
    add x3, x3, :lo12:winsize
    ldrh w4, [x3]
    ldrh w5, [x3, #2]
    cbnz w5, 1f
    mov w4, #24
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
    sub w4, w4, #2                // name row + spare row
    lsl w4, w4, #1
    cmp w4, #MAXH
    mov w6, #MAXH
    csel w4, w6, w4, hi
    cmp w4, #10
    mov w6, #10
    csel w4, w6, w4, lo
    and w4, w4, #-2
    adrp x3, height
    add x3, x3, :lo12:height
    str x4, [x3]
    ret

clear_buffer:
    adrp x0, pixbuf
    add x0, x0, :lo12:pixbuf
    mov x1, #(MAXW * MAXH)
1:  strb wzr, [x0], #1
    subs x1, x1, #1
    b.ne 1b
    ret

// phosphor decay: intensity *= 3/4
decay_buffer:
    adrp x0, pixbuf
    add x0, x0, :lo12:pixbuf
    adrp x1, width
    add x1, x1, :lo12:width
    ldr x1, [x1]
    adrp x2, height
    add x2, x2, :lo12:height
    ldr x2, [x2]
    mul x1, x1, x2
1:  ldrb w2, [x0]
    add w3, w2, w2, lsl #2
    lsr w3, w3, #3                // *5/8
    strb w3, [x0], #1
    subs x1, x1, #1
    b.ne 1b
    ret

// sin_of: w0 = angle 0..255 -> w0 = sin*127 (signed)
// cos_of: same, shifted a quarter turn. Clobber x1.
sin_of:
    and w0, w0, #255
    adrp x1, sin_table
    add x1, x1, :lo12:sin_table
    ldrsb w0, [x1, x0]
    ret
cos_of:
    add w0, w0, #64
    b sin_of

// ---- rotate + project every vertex of the current shape ----
// x19 = vertex ptr, x20 = count, x21 = i, x22 = width, x23 = height
// w24,w25,w26 = x,y,z being rotated; w27 = scratch angle trig
project_shape:
    stp x19, x20, [sp, #-80]!
    stp x21, x22, [sp, #16]
    stp x23, x24, [sp, #32]
    stp x25, x26, [sp, #48]
    stp x27, x30, [sp, #64]
    adrp x19, shape_ptrs
    add x19, x19, :lo12:shape_ptrs
    adrp x0, shape_idx
    add x0, x0, :lo12:shape_idx
    ldr x0, [x0]
    ldr x19, [x19, x0, lsl #3]
    ldrb w20, [x19]               // vertex count
    add x19, x19, #2              // skip counts
    adrp x22, width
    add x22, x22, :lo12:width
    ldr x22, [x22]
    adrp x23, height
    add x23, x23, :lo12:height
    ldr x23, [x23]
    mov x21, #0
1:  cmp x21, x20
    b.ge 9f
    ldrsb w24, [x19], #1
    ldrsb w25, [x19], #1
    ldrsb w26, [x19], #1
    // rotate about X: y,z
    adrp x0, angle_x
    add x0, x0, :lo12:angle_x
    ldr w0, [x0]
    bl sin_of
    mov w27, w0                   // sin
    adrp x0, angle_x
    add x0, x0, :lo12:angle_x
    ldr w0, [x0]
    bl cos_of                     // cos in w0
    mul w1, w25, w0
    mul w2, w26, w27
    sub w1, w1, w2
    asr w1, w1, #7                // new y
    mul w2, w25, w27
    mul w3, w26, w0
    add w2, w2, w3
    asr w26, w2, #7               // new z
    mov w25, w1
    // rotate about Y: x,z
    adrp x0, angle_y
    add x0, x0, :lo12:angle_y
    ldr w0, [x0]
    bl sin_of
    mov w27, w0
    adrp x0, angle_y
    add x0, x0, :lo12:angle_y
    ldr w0, [x0]
    bl cos_of
    mul w1, w24, w0
    mul w2, w26, w27
    add w1, w1, w2
    asr w1, w1, #7                // new x
    mul w2, w26, w0
    mul w3, w24, w27
    sub w2, w2, w3
    asr w26, w2, #7               // new z
    mov w24, w1
    // rotate about Z: x,y
    adrp x0, angle_z
    add x0, x0, :lo12:angle_z
    ldr w0, [x0]
    bl sin_of
    mov w27, w0
    adrp x0, angle_z
    add x0, x0, :lo12:angle_z
    ldr w0, [x0]
    bl cos_of
    mul w1, w24, w0
    mul w2, w25, w27
    sub w1, w1, w2
    asr w1, w1, #7                // new x
    mul w2, w24, w27
    mul w3, w25, w0
    add w2, w2, w3
    asr w25, w2, #7               // new y
    mov w24, w1
    // perspective: denom = 260 - z (z toward viewer)
    mov w0, #260
    sub w0, w0, w26
    // K = min(width,height) * 3/2
    cmp x22, x23
    csel x1, x22, x23, lt
    add x1, x1, x1, lsr #1
    mul w2, w24, w1
    sdiv w2, w2, w0
    lsr x3, x22, #1
    add w2, w2, w3                // sx
    mul w4, w25, w1
    sdiv w4, w4, w0
    lsr x3, x23, #1
    sub w4, w3, w4                // sy (y up -> row down)
    // intensity from depth: 170 + z, clamped 50..255
    add w5, w26, #170
    cmp w5, #255
    mov w6, #255
    csel w5, w6, w5, gt
    cmp w5, #50
    mov w6, #50
    csel w5, w6, w5, lt
    adrp x0, projx
    add x0, x0, :lo12:projx
    str x2, [x0, x21, lsl #3]
    adrp x0, projy
    add x0, x0, :lo12:projy
    str x4, [x0, x21, lsl #3]
    adrp x0, proji
    add x0, x0, :lo12:proji
    str x5, [x0, x21, lsl #3]
    add x21, x21, #1
    b 1b
9:  ldp x27, x30, [sp, #64]
    ldp x25, x26, [sp, #48]
    ldp x23, x24, [sp, #32]
    ldp x21, x22, [sp, #16]
    ldp x19, x20, [sp], #80
    ret

// ---- draw every edge ----
draw_edges:
    stp x19, x20, [sp, #-48]!
    stp x21, x22, [sp, #16]
    stp x23, x30, [sp, #32]
    adrp x19, shape_ptrs
    add x19, x19, :lo12:shape_ptrs
    adrp x0, shape_idx
    add x0, x0, :lo12:shape_idx
    ldr x0, [x0]
    ldr x19, [x19, x0, lsl #3]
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
    adrp x0, projx
    add x0, x0, :lo12:projx
    ldr x1, [x0, x23, lsl #3]
    adrp x2, lx0
    add x2, x2, :lo12:lx0
    str x1, [x2]
    ldr x1, [x0, x24, lsl #3]
    adrp x2, lx1
    add x2, x2, :lo12:lx1
    str x1, [x2]
    adrp x0, projy
    add x0, x0, :lo12:projy
    ldr x1, [x0, x23, lsl #3]
    adrp x2, ly0
    add x2, x2, :lo12:ly0
    str x1, [x2]
    ldr x1, [x0, x24, lsl #3]
    adrp x2, ly1
    add x2, x2, :lo12:ly1
    str x1, [x2]
    adrp x0, proji
    add x0, x0, :lo12:proji
    ldr x1, [x0, x23, lsl #3]
    lsl x1, x1, #8
    adrp x2, lint
    add x2, x2, :lo12:lint
    str x1, [x2]
    ldr x3, [x0, x24, lsl #3]
    lsl x3, x3, #8
    sub x3, x3, x1                // total intensity change x256
    // steps = max(|dx|, |dy|), at least 1
    adrp x0, lx1
    add x0, x0, :lo12:lx1
    ldr x1, [x0]
    adrp x0, lx0
    add x0, x0, :lo12:lx0
    ldr x2, [x0]
    sub x1, x1, x2
    cmp x1, #0
    cneg x1, x1, lt
    adrp x0, ly1
    add x0, x0, :lo12:ly1
    ldr x2, [x0]
    adrp x0, ly0
    add x0, x0, :lo12:ly0
    ldr x4, [x0]
    sub x2, x2, x4
    cmp x2, #0
    cneg x2, x2, lt
    cmp x1, x2
    csel x1, x1, x2, gt
    cmp x1, #1
    mov x2, #1
    csel x1, x2, x1, lt
    sdiv x3, x3, x1
    adrp x0, ldi
    add x0, x0, :lo12:ldi
    str x3, [x0]
    bl draw_line
    add x22, x22, #1
    b 1b
9:  ldp x23, x30, [sp, #32]
    ldp x21, x22, [sp, #16]
    ldp x19, x20, [sp], #48
    ret

// ---- Bresenham line over the globals ----
draw_line:
    stp x19, x30, [sp, #-16]!
    // dx = |x1-x0|, sx = sign
    adrp x0, lx1
    add x0, x0, :lo12:lx1
    ldr x1, [x0]
    adrp x0, lx0
    add x0, x0, :lo12:lx0
    ldr x2, [x0]
    sub x3, x1, x2
    mov x4, #1
    cmp x3, #0
    b.ge 1f
    neg x3, x3
    mov x4, #-1
1:  adrp x0, ldx
    add x0, x0, :lo12:ldx
    str x3, [x0]
    adrp x0, lsx
    add x0, x0, :lo12:lsx
    str x4, [x0]
    // dy = -|y1-y0|, sy = sign
    adrp x0, ly1
    add x0, x0, :lo12:ly1
    ldr x1, [x0]
    adrp x0, ly0
    add x0, x0, :lo12:ly0
    ldr x2, [x0]
    sub x3, x1, x2
    mov x4, #1
    cmp x3, #0
    b.ge 2f
    neg x3, x3
    mov x4, #-1
2:  neg x3, x3
    adrp x0, ldy
    add x0, x0, :lo12:ldy
    str x3, [x0]
    adrp x0, lsy
    add x0, x0, :lo12:lsy
    str x4, [x0]
    adrp x0, ldx
    add x0, x0, :lo12:ldx
    ldr x1, [x0]
    add x1, x1, x3
    adrp x0, lerr
    add x0, x0, :lo12:lerr
    str x1, [x0]
3:  bl plot_point
    adrp x0, lx0
    add x0, x0, :lo12:lx0
    ldr x1, [x0]
    adrp x0, lx1
    add x0, x0, :lo12:lx1
    ldr x2, [x0]
    cmp x1, x2
    b.ne 4f
    adrp x0, ly0
    add x0, x0, :lo12:ly0
    ldr x1, [x0]
    adrp x0, ly1
    add x0, x0, :lo12:ly1
    ldr x2, [x0]
    cmp x1, x2
    b.eq 9f
4:  adrp x0, lerr
    add x0, x0, :lo12:lerr
    ldr x1, [x0]
    lsl x2, x1, #1                // e2
    adrp x0, ldy
    add x0, x0, :lo12:ldy
    ldr x3, [x0]
    cmp x2, x3
    b.lt 5f
    add x1, x1, x3
    adrp x0, lx0
    add x0, x0, :lo12:lx0
    ldr x4, [x0]
    adrp x0, lsx
    add x0, x0, :lo12:lsx
    ldr x5, [x0]
    add x4, x4, x5
    adrp x0, lx0
    add x0, x0, :lo12:lx0
    str x4, [x0]
5:  adrp x0, ldx
    add x0, x0, :lo12:ldx
    ldr x3, [x0]
    cmp x2, x3
    b.gt 6f
    add x1, x1, x3
    adrp x0, ly0
    add x0, x0, :lo12:ly0
    ldr x4, [x0]
    adrp x0, lsy
    add x0, x0, :lo12:lsy
    ldr x5, [x0]
    add x4, x4, x5
    adrp x0, ly0
    add x0, x0, :lo12:ly0
    str x4, [x0]
6:  adrp x0, lerr
    add x0, x0, :lo12:lerr
    str x1, [x0]
    adrp x0, lint
    add x0, x0, :lo12:lint
    ldr x1, [x0]
    adrp x0, ldi
    add x0, x0, :lo12:ldi
    ldr x2, [x0]
    add x1, x1, x2
    adrp x0, lint
    add x0, x0, :lo12:lint
    str x1, [x0]
    b 3b
9:  ldp x19, x30, [sp], #16
    ret

plot_point:
    adrp x0, lx0
    add x0, x0, :lo12:lx0
    ldr x1, [x0]
    cmp x1, #0
    b.lt 9f
    adrp x0, width
    add x0, x0, :lo12:width
    ldr x2, [x0]
    cmp x1, x2
    b.ge 9f
    adrp x0, ly0
    add x0, x0, :lo12:ly0
    ldr x3, [x0]
    cmp x3, #0
    b.lt 9f
    adrp x0, height
    add x0, x0, :lo12:height
    ldr x4, [x0]
    cmp x3, x4
    b.ge 9f
    mul x3, x3, x2
    add x3, x3, x1
    adrp x0, pixbuf
    add x0, x0, :lo12:pixbuf
    adrp x1, lint
    add x1, x1, :lo12:lint
    ldr x1, [x1]
    asr x1, x1, #8
    cmp x1, #255
    mov x2, #255
    csel x1, x2, x1, gt
    cmp x1, #0
    csel x1, xzr, x1, lt
    ldrb w2, [x0, x3]
    cmp w1, w2
    b.le 9f
    strb w1, [x0, x3]
9:  ret

// ---- helpers from the fire demo ----
copy_bytes:
    cbz x2, 1f
2:  ldrb w3, [x0], #1
    strb w3, [x1], #1
    subs x2, x2, #1
    b.ne 2b
1:  ret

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

// emit_color: w0 = shade 0..15, w1 = 38/48, x2 = out -> x2 advanced
emit_color:
    stp x19, x30, [sp, #-16]!
    mov x19, x2
    mov w9, w0
    mov w8, w1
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
    add x7, x7, w9, uxtw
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
    adrp x21, pixbuf
    add x21, x21, :lo12:pixbuf
    adrp x23, width
    add x23, x23, :lo12:width
    ldr x23, [x23]
    adrp x24, height
    add x24, x24, :lo12:height
    ldr x24, [x24]
    mov x19, #0
1:  cmp x19, x24
    b.ge 6f
    mov w25, #-1
    mov w26, #-1
    mov x20, #0
2:  cmp x20, x23
    b.ge 5f
    mul x0, x19, x23
    add x0, x0, x20
    ldrb w27, [x21, x0]
    lsr w27, w27, #4              // shade 0..15
    add x0, x0, x23
    ldrb w28, [x21, x0]
    lsr w28, w28, #4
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
4:  mov w0, #0xe2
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
6:  // shape name, centred on the row below
    adrp x0, esc_name
    add x0, x0, :lo12:esc_name
    mov x1, x22
    mov x2, #esc_name_len
    bl copy_bytes
    mov x22, x1
    adrp x19, name_lens
    add x19, x19, :lo12:name_lens
    adrp x0, shape_idx
    add x0, x0, :lo12:shape_idx
    ldr x0, [x0]
    ldr x19, [x19, x0, lsl #3]    // name length
    sub x1, x23, x19
    lsr x1, x1, #1                // leading spaces
7:  cbz x1, 8f
    mov w0, #' '
    strb w0, [x22], #1
    subs x1, x1, #1
    b.ne 7b
8:  adrp x20, name_ptrs
    add x20, x20, :lo12:name_ptrs
    adrp x0, shape_idx
    add x0, x0, :lo12:shape_idx
    ldr x0, [x0]
    ldr x20, [x20, x0, lsl #3]
    mov x0, x20
    mov x1, x22
    mov x2, x19
    bl copy_bytes
    mov x22, x1
    adrp x0, esc_reset_nl
    add x0, x0, :lo12:esc_reset_nl
    mov x1, x22
    mov x2, #esc_reset_nl_len
    bl copy_bytes
    mov x22, x1
    adrp x1, outbuf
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
