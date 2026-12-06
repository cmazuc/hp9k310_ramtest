| HP9000/310 RAM test, booted via rbootd.  Link/load at 0xFFF80000 (see Makefile).
|
| Test algorithm copied from the boot ROM (merged.bin.s, routine at 0x6C4):
|   seed memory with 0xEEEE1111, then 8 passes.  Each pass: swap the two pattern
|   registers, rotate each 16-bit half left by 1, then walk the region comparing
|   the OLD pattern and writing the NEW one.  Direction per pass (as ROM, from
|   bit 1 of its pass counter): up, down, down, up, up, down, down, up.
|   Last pass leaves 0xEEEE1111 in memory, so the cycle repeats forever.
|
| Output: ROM console (JSR 0x150) and serial (98626/98644 DCA, 9600 8N1).
| Runs until SPACE (serial ' ' or keyboard) -> cold restart through the ROM reset vector.
|
| Hardware facts: addresses/registers from NetBSD hp300 + the ROM dump; the LED
| latch 0x1FFFF is what the ROM itself writes.  Keyboard status/data addresses are
| taken from the ROM's own variable block (so DIO keyboards work too); space is
| data byte 0x63 with status bits 7:6 = 10 (from the ROM's key table at 0x676E).

        .text
        .globl  _start

        .equ    ROM_PRINT,   0x150
        .equ    ROM_VARS,    0xFFFFFED4     | ROM variable-block pointer
        .equ    LOWRAM_VAR,  0xFFFFFDCE
        .equ    RAM_TOP,     0xFFFFF000
        .equ    IMG_BASE,    0xFFF80000
        .equ    IMG_END,     0xFFF84000
        .equ    STACK_TOP,   0xFFF84000
        .equ    FALLBACK_LOW,0xFFE00000     | used if ROM's LOWRAM looks invalid (2MB)
        .equ    LED_ADDR,    0x0001FFFF
        .equ    LED_INVERT,  1              | set 0 if LEDs look inverted
        .equ    BLINK_CNT,   0x00030000
        .equ    L0,          8              | first screen line used
        .equ    HIL_BASE,    0x00428000     | data @+1, status/cmd @+3
        .equ    KEY_SPACE,   0x62           | data byte for space (ROM key table: 0x3C + index 39)
        .equ    DIO_BASE,    0x00600000
        .equ    CHUNK,       1024           | longs between key polls

| variables (inside image area, never tested)
        .equ    PROBE_SP,    0xFFF82000     | long
        .equ    SEG_S,       0xFFF82004     | long
        .equ    SEG_E,       0xFFF82008     | long
        .equ    LED_OK,      0xFFF8200C     | byte
        .equ    PRINT_FLAG,  0xFFF8200D     | byte
        .equ    HB,          0xFFF8200E     | byte  heartbeat
        .equ    PASSNO,      0xFFF8200F     | byte  led pass code
        .equ    SEGTAB,      0xFFF82010     | 4 longs
        .equ    SER_BASE,    0xFFF82020     | long (0 = none)
        .equ    CYCLE,       0xFFF82024     | long
        .equ    ERRCNT,      0xFFF82028     | long
        .equ    ERR_A,       0xFFF8202C     | long
        .equ    ERR_E,       0xFFF82030     | long
        .equ    ERR_G,       0xFFF82034     | long
        .equ    HIL_ST,      0xFFF82038     | byte
        .equ    HIL_DT,      0xFFF82039     | byte
        .equ    KBD_ST,      0xFFF8203A     | long: keyboard status register address
        .equ    KBD_DT,      0xFFF8203E     | long: keyboard data register address
        .equ    POLLS,       0xFFF82050     | long: poll count
        .equ    LSR_SEEN,    0xFFF82054     | OR of serial LSR values seen
        .equ    LSR_LAST,    0xFFF82055
        .equ    KST_SEEN,    0xFFF82056     | OR of kbd status values seen
        .equ    KST_LAST,    0xFFF82057
        .equ    BUF2,        0xFFF82180     | second text buffer
        .equ    BUF,         0xFFF82100     | text buffer

        .macro  LEDW reg                    | logical value in \reg (1 = lit), destroys \reg
        .if LED_INVERT
        not.b   \reg
        .endif
        move.b  \reg,LED_ADDR
        .endm

_start:
        bra.w   init

        .org    0x400
vectors:
        .long   STACK_TOP
        .long   _start
        .long   exc_bus                     | 2
        .long   exc_addr                    | 3
        .long   exc_ill                     | 4
        .rept   251
        .long   exc_other
        .endr

        .org    0x800
init:
        move.w  #0x2700,%sr
        lea     STACK_TOP,%sp
        clr.l   PROBE_SP
        clr.b   LED_OK
        clr.b   PRINT_FLAG
        clr.b   HB
        clr.l   SER_BASE
        clr.l   CYCLE
        clr.l   ERRCNT
        clr.l   ERR_A
        clr.l   ERR_E
        clr.l   ERR_G
        clr.l   POLLS
        clr.l   LSR_SEEN
        clr.b   HIL_ST
        clr.b   HIL_DT
        lea     s_banner,%a0                | proof of life, using ROM's own vectors
        moveq   #L0,%d0
        bsr     rom_print
        move.l  #vectors,%d0
        movec   %d0,%vbr                    | from here our handlers report faults

        bsr     probe_led
        bsr     find_serial                 | sets SER_BASE, inits UART
        bsr     find_kbd                    | sets KBD_ST / KBD_DT
        tst.b   LED_OK
        bne.s   i_led
        lea     s_ledbad,%a0                | only mention LEDs if the write faulted
        moveq   #L0+6,%d0
        bsr     say
i_led:  lea     s_serok,%a0
        tst.l   SER_BASE
        bne.s   i_ser
        lea     s_sernone,%a0
i_ser:  moveq   #L0+1,%d0
        bsr     say

        | ---- work out RAM segments from ROM's LOWRAM ----
        move.l  LOWRAM_VAR,%d4              | raw value (for display)
        move.l  %d4,%d0
        and.l   #0x00FFFFFF,%d0
        or.l    #0xFF000000,%d0
        add.l   #0x1FFF,%d0
        and.l   #0xFFFFE000,%d0             | round up to 8KB
        cmp.l   #0xFF800000,%d0
        bcs.s   lr_bad                      | below 8MB window: invalid
        cmp.l   #IMG_BASE,%d0
        bcs.s   lr_ok
lr_bad: move.l  #FALLBACK_LOW,%d0
lr_ok:  lea     SEGTAB,%a0
        move.l  %d0,(%a0)+
        move.l  #IMG_BASE,(%a0)+
        move.l  #IMG_END,(%a0)+
        move.l  #RAM_TOP,(%a0)+

        | ---- total memory: ROM's RAM base (variable block) .. top of address space ----
        move.l  ROM_VARS,%d0                | ROM keeps the block at the bottom of RAM
        cmp.l   #0xFF800000,%d0
        bcs.s   mm_bad
        cmp.l   #IMG_BASE,%d0
        bcs.s   mm_ok
mm_bad: move.l  SEGTAB,%d0                  | fallback: our own start address
mm_ok:  move.l  %d0,%d5                     | RAM base
        neg.l   %d0                         | bytes = 0 - base
        moveq   #10,%d1
        lsr.l   %d1,%d0                     | KB
        lea     BUF,%a1
        lea     s_mem,%a0
        bsr     cpystr
        bsr     dec16
        lea     s_kb,%a0
        bsr     cpystr
        move.l  %d5,%d0
        bsr     hex32
        lea     s_test,%a0
        bsr     cpystr
        move.l  SEGTAB,%d0
        bsr     hex32
        clr.b   (%a1)
        lea     BUF,%a0
        moveq   #L0+2,%d0
        bsr     say

| ================= main loop: forever, until SPACE =================
cycle:
        moveq   #1,%d7                      | two segments
        lea     SEGTAB,%a5
segloop:
        move.l  (%a5)+,SEG_S
        move.l  (%a5)+,SEG_E
        move.b  #0,PASSNO
        bsr     show_status                 | "seeding"
        bsr     seed                        | fill with 0xEEEE1111
        move.l  #0xEEEE1111,%d0             | ROM start values
        move.l  #0x88887777,%d1
        moveq   #-1,%d3                     | ROM's pass counter (bit1 = direction)
        moveq   #8,%d6                      | 8 passes
pass:   exg     %d0,%d1                     | D0 = new pattern, D1 = old (expected)
        rol.w   #1,%d0
        swap    %d0
        rol.w   #1,%d0
        swap    %d0
        move.b  #9,%d2
        sub.b   %d6,%d2                     | pass number 1..8
        move.b  %d2,PASSNO
        bsr     show_status
        btst    #1,%d3
        beq.s   p_down
        bsr     walk_up
        bra.s   p_next
p_down: bsr     walk_down
p_next: addq.w  #1,%d3
        subq.w  #1,%d6
        bne.s   pass
        dbra    %d7,segloop

        addq.l  #1,CYCLE
        bsr     show_status
        bra     cycle

| ---- seed: SEG_S..SEG_E <- 0xEEEE1111 ----
seed:
        movea.l SEG_S,%a0
        movea.l SEG_E,%a2
        move.l  #0xEEEE1111,%d2
        move.w  #CHUNK,%d4
sd_lp:  move.l  %d2,(%a0)+
        subq.w  #1,%d4
        bne.s   sd_c
        bsr     poll_keys
        move.w  #CHUNK,%d4
sd_c:   cmpa.l  %a2,%a0
        bcs.s   sd_lp
        rts

| ---- upward pass: compare D1, write D0 ----
walk_up:
        movea.l SEG_S,%a0
        movea.l SEG_E,%a2
        move.w  #CHUNK,%d4
wu_lp:  move.l  (%a0),%d2
        cmp.l   %d1,%d2
        beq.s   wu_ok
        bsr     note_err
wu_ok:  move.l  %d0,(%a0)+
        subq.w  #1,%d4
        bne.s   wu_c
        bsr     poll_keys
        move.w  #CHUNK,%d4
wu_c:   cmpa.l  %a2,%a0
        bcs.s   wu_lp
        rts

| ---- downward pass ----
walk_down:
        movea.l SEG_E,%a0
        movea.l SEG_S,%a2
        move.w  #CHUNK,%d4
wd_lp:  subq.l  #4,%a0
        move.l  (%a0),%d2
        cmp.l   %d1,%d2
        beq.s   wd_ok
        bsr     note_err
wd_ok:  move.l  %d0,(%a0)
        subq.w  #1,%d4
        bne.s   wd_c
        bsr     poll_keys
        move.w  #CHUNK,%d4
wd_c:   cmpa.l  %a2,%a0
        bhi.s   wd_lp
        rts

| ---- record a miscompare: A0 = addr, D1 = expected, D2 = got ----
note_err:
        addq.l  #1,ERRCNT
        move.l  %a0,ERR_A
        move.l  %d1,ERR_E
        move.l  %d2,ERR_G
        rts

| ---- screen/serial status lines (preserves all regs) ----
show_status:
        movem.l %d0-%d7/%a0-%a6,-(%sp)
        lea     BUF,%a1
        lea     s_cyc,%a0
        bsr     cpystr
        move.l  CYCLE,%d0
        bsr     hex32
        lea     s_p,%a0
        bsr     cpystr
        move.b  PASSNO,%d0
        addi.b  #0x30,%d0
        move.b  %d0,(%a1)+
        lea     s_seg,%a0
        bsr     cpystr
        move.l  SEG_S,%d0
        bsr     hex32
        move.b  #0x2D,(%a1)+
        move.l  SEG_E,%d0
        bsr     hex32
        clr.b   (%a1)
        lea     BUF,%a0
        moveq   #L0+3,%d0
        bsr     rom_print                   | screen only; serial gets one combined line

        lea     BUF2,%a1
        tst.l   ERRCNT
        bne.s   ss_bad
        lea     s_noerr,%a0
        bsr     cpystr
        bra.s   ss_pr
ss_bad: lea     s_errs,%a0
        bsr     cpystr
        move.l  ERRCNT,%d0
        bsr     hex32
        lea     s_a,%a0
        bsr     cpystr
        move.l  ERR_A,%d0
        bsr     hex32
        lea     s_e,%a0
        bsr     cpystr
        move.l  ERR_E,%d0
        bsr     hex32
        lea     s_g,%a0
        bsr     cpystr
        move.l  ERR_G,%d0
        bsr     hex32
ss_pr:  clr.b   (%a1)
        lea     BUF2,%a0
        moveq   #L0+4,%d0
        bsr     rom_print
        lea     BUF,%a0                     | serial: single status line
        bsr     ser_str
        moveq   #0x20,%d0
        bsr     ser_putc
        lea     BUF2,%a0
        bsr     say_ser

        bsr     show_key

        moveq   #0,%d1                      | LEDs: pass | heartbeat | error
        move.b  PASSNO,%d1
        eori.b  #0x10,HB
        or.b    HB,%d1
        tst.l   ERRCNT
        beq.s   ss_led
        ori.b   #0x80,%d1
ss_led: bsr     led_set
        movem.l (%sp)+,%d0-%d7/%a0-%a6
        rts

| ---- "LAST KEY" line (preserves all regs) ----
show_key:
        movem.l %d0-%d7/%a0-%a6,-(%sp)
        lea     BUF,%a1
        lea     s_key,%a0
        bsr     cpystr
        move.b  HIL_ST,%d0
        bsr     hex8
        move.b  #0x20,(%a1)+
        move.b  HIL_DT,%d0
        bsr     hex8
        lea     s_kbd,%a0
        bsr     cpystr
        move.l  KBD_ST,%d0
        bsr     hex32
        clr.b   (%a1)
        lea     BUF,%a0
        moveq   #L0+5,%d0
        bsr     rom_print                   | screen only
        lea     BUF2,%a1                    | diagnostics: are the polls running / seeing anything?
        lea     s_dg,%a0
        bsr     cpystr
        move.l  POLLS,%d0
        bsr     hex32
        lea     s_dg2,%a0
        bsr     cpystr
        move.b  LSR_LAST,%d0
        bsr     hex8
        move.b  #0x2F,(%a1)+
        move.b  LSR_SEEN,%d0
        bsr     hex8
        lea     s_dg3,%a0
        bsr     cpystr
        move.b  KST_LAST,%d0
        bsr     hex8
        move.b  #0x2F,(%a1)+
        move.b  KST_SEEN,%d0
        bsr     hex8
        clr.b   (%a1)
        lea     BUF2,%a0
        moveq   #L0+8,%d0
        bsr     rom_print
        movem.l (%sp)+,%d0-%d7/%a0-%a6
        rts

ser_str:                                    | A0 = NUL string, no newline
        movem.l %d0/%a0,-(%sp)
        tst.l   SER_BASE
        beq.s   ss_ret
ss_lp:  move.b  (%a0)+,%d0
        beq.s   ss_ret
        bsr     ser_putc
        bra.s   ss_lp
ss_ret: movem.l (%sp)+,%d0/%a0
        rts

| ---- keyboard registers: use the addresses the ROM itself configured ----
find_kbd:
        movem.l %d0-%d3/%a0-%a1,-(%sp)
        move.l  #HIL_BASE+3,KBD_ST          | default: internal HIL
        move.l  #HIL_BASE+1,KBD_DT
        move.l  ROM_VARS,%d0
        cmp.l   #0xFF800000,%d0
        bcs.s   fk_done
        movea.l %d0,%a1
        move.l  162(%a1),%d2                | ROM: status address
        move.l  166(%a1),%d3                | ROM: data address
        cmp.l   #0x400000,%d2
        bcs.s   fk_done
        cmp.l   #0x1000000,%d2
        bcc.s   fk_done
        cmp.l   #0x400000,%d3
        bcs.s   fk_done
        cmp.l   #0x1000000,%d3
        bcc.s   fk_done
        movea.l %d2,%a0
        bsr     badaddr
        tst.l   %d0
        bne.s   fk_done
        movea.l %d3,%a0
        bsr     badaddr
        tst.l   %d0
        bne.s   fk_done
        move.l  %d2,KBD_ST
        move.l  %d3,KBD_DT
fk_done:
        movem.l (%sp)+,%d0-%d3/%a0-%a1
        rts

dec16:                                      | D0.w unsigned -> decimal at (A1)+
        movem.l %d1-%d2,-(%sp)
        andi.l  #0xFFFF,%d0
        moveq   #0,%d2
d16_l:  divu.w  #10,%d0
        swap    %d0
        move.w  %d0,-(%sp)                  | remainder
        addq.w  #1,%d2
        clr.w   %d0
        swap    %d0                         | quotient
        tst.w   %d0
        bne.s   d16_l
d16_p:  move.w  (%sp)+,%d0
        addi.b  #0x30,%d0
        move.b  %d0,(%a1)+
        subq.w  #1,%d2
        bne.s   d16_p
        movem.l (%sp)+,%d1-%d2
        rts

| ---- print to screen line D0 and to serial ----
say:    bsr     rom_print
say_ser:
        movem.l %d0-%d2/%a0,-(%sp)
        tst.l   SER_BASE
        beq.s   sy_ret
sy_lp:  move.b  (%a0)+,%d0
        beq.s   sy_nl
        bsr     ser_putc
        bra.s   sy_lp
sy_nl:  moveq   #13,%d0
        bsr     ser_putc
        moveq   #10,%d0
        bsr     ser_putc
sy_ret: movem.l (%sp)+,%d0-%d2/%a0
        rts

| ---- ROM console print: D0 = line, A0 = string (saves all regs) ----
rom_print:
        movem.l %d0-%d7/%a0-%a6,-(%sp)
        move.b  #1,PRINT_FLAG
        jsr     ROM_PRINT
        clr.b   PRINT_FLAG
        movem.l (%sp)+,%d0-%d7/%a0-%a6
        rts

| ---- fault-safe byte read: A0 = addr -> D0 = 0 ok / 1 fault, D1.b = value ----
badaddr:
        move.l  %sp,PROBE_SP
        move.b  (%a0),%d1
        clr.l   PROBE_SP
        moveq   #0,%d0
        rts

| ---- find a DCA serial card (select code 9 first, then 0..31) and init it ----
find_serial:
        movem.l %d2-%d3/%a0,-(%sp)
        moveq   #9,%d2
        bsr     try_sc
        beq.s   fs_done
        moveq   #0,%d3
fs_lp:  move.l  %d3,%d2
        bsr     try_sc
        beq.s   fs_done
        addq.w  #1,%d3
        cmpi.w  #32,%d3
        bne.s   fs_lp
fs_done:
        movem.l (%sp)+,%d2-%d3/%a0
        rts

try_sc:                                     | D2 = select code; Z set on success
        move.l  %d2,%d0
        swap    %d0
        clr.w   %d0
        add.l   #DIO_BASE,%d0               | base = 0x600000 + sc*0x10000
        movea.l %d0,%a0
        move.l  %d0,-(%sp)
        lea     1(%a0),%a0
        bsr     badaddr
        move.l  (%sp)+,%d3
        tst.l   %d0
        bne.s   ts_no
        andi.b  #0x3F,%d1                   | ID 0x02/0x42/0x82/0xC2 = 98626/98644
        cmpi.b  #0x02,%d1
        bne.s   ts_no
        movea.l %d3,%a0
        move.l  %d3,SER_BASE
        move.b  #0xFF,1(%a0)                | reset
        move.l  #2000,%d0
ts_dl:  subq.l  #1,%d0
        bne.s   ts_dl
        move.b  #0,3(%a0)                   | no interrupts
        move.b  #0x80,0x17(%a0)             | DLAB
        move.b  #16,0x11(%a0)               | 153600/9600
        move.b  #0,0x13(%a0)
        move.b  #0x03,0x17(%a0)             | 8N1
        move.b  #0x07,0x15(%a0)             | FIFO on, reset, trigger 1
        move.b  #0x03,0x19(%a0)             | DTR|RTS
        moveq   #0,%d0                      | Z set
        rts
ts_no:  moveq   #1,%d0                      | Z clear
        rts

ser_putc:                                   | D0.b = char (preserves regs)
        movem.l %d1-%d2/%a0,-(%sp)
        movea.l SER_BASE,%a0
        move.l  #50000,%d2
sp_w:   btst    #5,0x1B(%a0)                | LSR TXRDY
        bne.s   sp_go
        subq.l  #1,%d2
        bne.s   sp_w
sp_go:  move.b  %d0,0x11(%a0)
        movem.l (%sp)+,%d1-%d2/%a0
        rts

| ---- key polling: SPACE from serial or keyboard -> restart (preserves regs) ----
poll_keys:
        movem.l %d0-%d3/%a0,-(%sp)
        addq.l  #1,POLLS
        move.l  SER_BASE,%d0
        beq.s   pk_kbd
        movea.l %d0,%a0
        move.b  0x1B(%a0),%d2               | LSR
        move.b  %d2,LSR_LAST
        or.b    %d2,LSR_SEEN
        btst    #0,%d2                      | RXRDY
        beq.s   pk_kbd
        move.b  0x11(%a0),%d1
        cmpi.b  #0x20,%d1
        beq.s   do_reboot
pk_kbd:
        moveq   #7,%d3                      | drain up to 8 pending keyboard bytes
pk_nx:  movea.l KBD_ST,%a0
        move.b  (%a0),%d2                   | status (no ready-bit gating on bit 0 alone)
        move.b  %d2,KST_LAST
        or.b    %d2,KST_SEEN
        btst    #0,%d2
        bne.s   pk_rd
        btst    #7,%d2
        beq.s   pk_done
pk_rd:  movea.l KBD_DT,%a0
        move.b  (%a0),%d1                   | data
        move.b  %d2,HIL_ST
        move.b  %d1,HIL_DT
        bsr     show_key                    | update LAST KEY line right away
        andi.b  #0xFE,%d1                   | HIL: bit0 = key up/down
        cmpi.b  #KEY_SPACE,%d1
        beq.s   do_reboot
        dbra    %d3,pk_nx
pk_done:
        movem.l (%sp)+,%d0-%d3/%a0
        rts

do_reboot:                                  | same as a hardware reset: ROM reset vector
        move.w  #0x2700,%sr
        lea     s_rebt,%a0
        moveq   #L0+5,%d0
        bsr     say
        move.l  #0x40000,%d0
rb_dl:  subq.l  #1,%d0
        bne.s   rb_dl
        moveq   #0,%d0
        movec   %d0,%vbr                    | back to ROM vectors
        reset
        suba.l  %a0,%a0
        movea.l (%a0),%sp                   | ROM initial SP
        movea.l 4(%a0),%a0                  | ROM initial PC
        jmp     (%a0)

| ---- helpers ----
cpystr:                                     | copy (A0) -> (A1), A1 left at the NUL
        move.b  (%a0)+,(%a1)+
        bne.s   cpystr
        subq.l  #1,%a1
        rts

hex32:                                      | D0 -> 8 hex chars at (A1)+
        moveq   #7,%d2
hx_lp:  rol.l   #4,%d0
        move.b  %d0,%d1
        andi.b  #15,%d1
        addi.b  #0x30,%d1
        cmpi.b  #0x39,%d1
        bls.s   hx_ok
        addq.b  #7,%d1
hx_ok:  move.b  %d1,(%a1)+
        dbra    %d2,hx_lp
        rts

hex8:                                       | D0.b -> 2 hex chars at (A1)+
        move.b  %d0,%d3
        lsr.b   #4,%d0
        bsr.s   h8n
        move.b  %d3,%d0
h8n:    andi.b  #15,%d0
        addi.b  #0x30,%d0
        cmpi.b  #0x39,%d0
        bls.s   h8o
        addq.b  #7,%d0
h8o:    move.b  %d0,(%a1)+
        rts

led_set:                                    | D1.b = logical value; no-op if LED unusable
        tst.b   LED_OK
        beq.s   ls_ret
        move.l  %d1,-(%sp)
        LEDW    %d1
        move.l  (%sp)+,%d1
ls_ret: rts

probe_led:                                  | fault-safe first LED write (all lit)
        move.l  %sp,PROBE_SP
        moveq   #-1,%d1
        LEDW    %d1
        clr.l   PROBE_SP
        move.b  #1,LED_OK
        rts

delay:
        move.l  #BLINK_CNT,%d2
dl_tick:
        subq.l  #1,%d2
        bne.s   dl_tick
        rts

| ---- exceptions (68010 frame: SR @0, PC @2, fault addr @10 for bus/addr error) ----
exc_bus:
        move.l  PROBE_SP,%d0
        beq.s   eb_real
        movea.l %d0,%sp                     | probe fault: unwind to probe's caller
        clr.l   PROBE_SP
        moveq   #1,%d0
        rts
eb_real:
        lea     s_ebus,%a0
        bra.s   exc_common
exc_addr:
        lea     s_eaddr,%a0
        bra.s   exc_common
exc_ill:
        lea     s_eill,%a0
        bra.s   exc_common
exc_other:
        lea     s_eoth,%a0
exc_common:
        move.l  2(%sp),%d5
        move.l  10(%sp),%d6
        movea.l %a0,%a3
        tst.b   PRINT_FLAG                  | fault inside ROM print: don't recurse
        bne.s   ex_blink
        lea     BUF,%a1
        lea     s_exc,%a0
        bsr     cpystr
        movea.l %a3,%a0
        bsr     cpystr
        lea     s_pc,%a0
        bsr     cpystr
        move.l  %d5,%d0
        bsr     hex32
        lea     s_fa,%a0
        bsr     cpystr
        move.l  %d6,%d0
        bsr     hex32
        clr.b   (%a1)
        lea     BUF,%a0
        moveq   #L0+7,%d0
        bsr     say
ex_blink:
        moveq   #-1,%d1
        bsr     led_set
        bsr     delay
        moveq   #0,%d1
        bsr     led_set
        bsr     delay
        bsr     poll_keys                   | SPACE still reboots
        bra.s   ex_blink

| ---- strings ----
s_banner: .asciz "HP310 Memory Test - press SPACE to reboot"
s_ledbad: .asciz "LED WRITE FAULTED (LED address wrong?)"
s_serok:  .asciz "SERIAL OK 9600 8N1"
s_sernone:.asciz "NO SERIAL CARD FOUND"
s_rebt:  .asciz "SPACE - REBOOTING"
s_dg:    .asciz "POLLS "
s_dg2:   .asciz " SER LSR last/seen "
s_dg3:   .asciz " KBD ST last/seen "
s_mem:    .asciz "MEMORY "
s_kb:     .asciz " KB  BASE="
s_test:   .asciz "  TEST FROM "
s_kbd:    .asciz "  KBD="
s_cyc:    .asciz "CYCLE "
s_p:      .asciz " PASS "
s_seg:    .asciz "/8 SEG "
s_noerr:  .asciz "NO ERRORS"
s_errs:   .asciz "ERRORS "
s_a:      .asciz " A="
s_e:      .asciz " E="
s_g:      .asciz " G="
s_key:    .asciz "LAST KEY (ST DT) "
s_exc:    .asciz "EXC "
s_ebus:   .asciz "BUSERR"
s_eaddr:  .asciz "ADDRERR"
s_eill:   .asciz "ILLEGAL"
s_eoth:   .asciz "OTHER"
s_pc:     .asciz " PC="
s_fa:     .asciz " FA="
        .balign 2
