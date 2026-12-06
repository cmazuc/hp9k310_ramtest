| HP 9000/310 memory test.  Booted over the network by rbootd.  The boot ROM
| loads the image at 0xFFF80000; it is linked to run just below 0xFFFFF000 (the
| Makefile works out where from its size) and copies itself there first, so the
| RAM tested is one range from the lowest free RAM up to the program.
|
| Tests:
|   0  Address test, walking ones      each address bit flipped alone, others checked
|   1  Address test, own address       every long holds its address, then its complement
|   2  Moving inversions, ones&zeros   fill, check+invert upwards, check+restore downwards
|   3  Moving inversions, 8-bit        same with 0x01010101 << 0..7
|   4  Moving inversions, random       same with two random patterns
|   5  Block move, 64 moves            patterned half copied back and forth 64 times
|   6  Random number sequence          random fill, check+complement, check
|   7  Modulo 20, random pattern       every 20th long vs. the rest, all 20 offsets
|   8  Bit fade, 2 patterns            fill, wait FADE_SECS, check; zeros then ones
|   9  Hammer test                     pairs of addresses 32 KB apart read repeatedly
|
| Quick mode (the default) runs tests 0 and 1 only.  F on the keyboard or the
| serial line switches to full mode and restarts from test 0 (errors are kept).
|
| RAM tested: from the lowest free RAM up to the program.  The program (code, then
| variables and stack right after it) and the system area from 0xFFFFF000 are
| not tested; the start-up report shows both ranges.
|
| Output goes to the screen (system print routine at 0x150) and to a 98626/98644
| serial card at 9600 8N1 if there is one.  The keyboard Reset key (a level 7
| NMI) or a space on the serial line reboots through the reset vector.
|
| LEDs, until the first error: progress, (address - lowest tested address) scaled
| to 8 bits.  An address is shown one byte per second: bits 7-0, then 15-8, then
| 23-16 (the 68010 has a 24-bit address bus), then 1 s dark.  When an address
| fails for the first time the test stops while it is shown, then carries on.
| After the first error the LEDs keep showing the failed addresses in turn, in
| the order found (the first MAXFAIL distinct ones), while the test runs.
| Seconds are timed by timer 3 of the 6840 timer chip, which is left counting
| with its interrupt off.

        .text
        .globl  _start

| ---- system locations ----
        .equ    SYS_PRINT,   0x150          | print routine: D0 = line, A0 = string
        .equ    SYS_VARS,    0xFFFFFED4     | pointer to the system variable block
        .equ    LOWRAM_VAR,  0xFFFFFDCE     | lowest free RAM
        .equ    SYSFLAG,     0xFFFFFED2     | b0 80-col (set on an 80-column screen), b3 no kbd, b5 no int HP-IB, b6 hi-res CRT
        .equ    SYSFLAG2,    0xFFFFFEDA     | b2 68000
        .equ    KBD_ST_OFF,  162            | in the variable block: keyboard status address
        .equ    KBD_DT_OFF,  166            | in the variable block: keyboard data address
        .equ    LED_ADDR,    0x0001FFFF
        .equ    LED_INVERT,  1              | set 0 if LEDs look inverted
        .equ    HIL_BASE,    0x00428000     | keyboard: data @+1, status/command @+3
        .equ    KBD_ENABLE,  0x5C           | 8041 cmd: unmask keyboard, knob and Reset
        .equ    KBD_MASKALL, 0x5F           | 8041 cmd: mask all keyboard interrupts
        .equ    KBD_CLRRST,  0xB2           | 8041 cmd: clear Reset (stops its NMI)
        .equ    INT_HPIBST,  0x00478005     | bit 2 = keyboard raised the NMI
        .equ    DIO_BASE,    0x00600000     | select code n at DIO_BASE + n * 0x10000
        .equ    PTM_CR13,    0x005F8001     | 6840 timer: CR3, or CR1 if CR2 bit 0 is set
        .equ    PTM_CR2,     0x005F8003     | CR2 (write), status (read)
        .equ    PTM_T3M,     0x005F800D     | timer 3 count MSB; reading it latches the LSB
        .equ    PTM_T3L,     0x005F800F     | timer 3 count LSB

| ---- memory layout ----
        .equ    RAM_TOP,     0xFFFFF000     | system variables above; the program ends below
        .equ    IMG_BASE,    _start         | where the program runs (link address)
        .equ    STACK_SIZE,  0x400
        .equ    STACK_BOT,   code_end+VARS_SIZE
        .equ    STACK_TOP,   code_end+VARS_SIZE+STACK_SIZE
        .equ    STK_MAGIC,   0x5AC3A53C     | 16 bytes of it at STACK_BOT; checked per test
        .equ    IMG_END,     code_end+VARS_SIZE+STACK_SIZE | code, variables, stack: not tested
        .equ    FALLBACK_LOW,0xFFE00000     | used if the lowest-free-RAM value looks invalid
        .equ    NSEG,        1              | RAM segments: lowest free RAM .. the program

| ---- tuning ----
        .equ    L0,          0              | first screen line used
        .equ    CHUNK,       1024           | loop iterations between input polls
        .equ    ONE_SEC,     555000         | delay loop count for ~1 s at 10 MHz
        .equ    FADE_SECS,   300            | bit fade wait per pattern
        .equ    HAM_DIST,    0x8000         | hammer: distance between the two addresses
        .equ    HAM_COUNT,   10000          | hammer: reads of each pair
        .equ    QUICK_N,     2              | tests run in quick mode
        .equ    KEY_F,       0x73           | keyboard keycode of the F key
        .equ    MAXFAIL,     16             | failed addresses kept for the LEDs
        .equ    NOTM_CALLS,  150            | LED polls per second if there is no timer
        .equ    BAR_EXTRA,   14             | "Cycle [" + "] 100%" + a spare last column
        .equ    NTESTS,      10             | tests in testtab (full mode)
        .equ    FADE_T,      8              | the bit fade test (waits as well)

| ---- variables (inside the image, never tested; code must stay below VARS) ----
        .equ    VARS,        code_end       | right after the code
        .equ    VARS_SIZE,   0x250
        .equ    PROBE_SP,    VARS+0x00      | long: SP to unwind to if a probe faults
        .equ    SEG_S,       VARS+0x04      | long: current segment start
        .equ    SEG_E,       VARS+0x08      | long: current segment end
        .equ    LED_OK,      VARS+0x0C      | byte
        .equ    PRINT_FLAG,  VARS+0x0D      | byte: inside the system print routine
        .equ    TESTNO,      VARS+0x0F      | byte: current test number
        .equ    SEGTAB,      VARS+0x10      | NSEG x (start, end)
        .equ    SER_BASE,    VARS+0x20      | long: serial card (0 = none)
        .equ    CYCLE,       VARS+0x24      | long: completed cycles
        .equ    ERRCNT,      VARS+0x28      | long
        .equ    ERR_A,       VARS+0x2C      | long: last error address
        .equ    ERR_E,       VARS+0x30      | long: expected
        .equ    ERR_G,       VARS+0x34      | long: read
        .equ    KBD_ST,      VARS+0x38      | long: keyboard status register address
        .equ    KBD_DT,      VARS+0x3C      | long: keyboard data register address
        .equ    STAT_L,      VARS+0x40      | byte: first status line
        .equ    NEXTL,       VARS+0x41      | byte: next free line during start-up
        .equ    ERR_T,       VARS+0x43      | byte: test of last error
        .equ    TNAME,       VARS+0x44      | long: current test name
        .equ    STEP,        VARS+0x48      | word: current step of the test
        .equ    STEPS,       VARS+0x4A      | word: steps in the test
        .equ    WAIT_S,      VARS+0x4C      | word: seconds left in a wait (0 = none)
        .equ    SER_LAST,    VARS+0x50      | long: test/step last sent to serial
        .equ    ERR_SHOWN,   VARS+0x54      | long: error count last sent to serial
        .equ    PAT,         VARS+0x58      | long: pattern parameter
        .equ    OFF,         VARS+0x5C      | long: offset parameter
        .equ    SEED,        VARS+0x60      | long: random seed parameter
        .equ    RSTATE,      VARS+0x64      | long: random generator state
        .equ    BODY,        VARS+0x68      | long: routine run by each_seg
        .equ    TPTR,        VARS+0x6C      | long: next test table entry
        .equ    LOOPI,       VARS+0x70      | long: test step loop counter
        .equ    BM_LEN,      VARS+0x74      | long: block move half length
        .equ    FULL,        VARS+0x78      | byte: 1 = full mode
        .equ    LED_SHIFT,   VARS+0x79      | byte: LED value = (address - LED_BASE) >> this
        .equ    LED_BASE,    VARS+0x7C      | long
        .equ    SR_RUN,      VARS+0x80      | word: SR while testing (lets the serial interrupt in)
        .equ    RX_HEAD,     VARS+0x82      | byte: serial receive ring, written by ser_isr
        .equ    RX_TAIL,     VARS+0x83      | byte: read by poll_keys
        .equ    SPURIOUS,    VARS+0x84      | long: interrupts in a row the serial card didn't raise
        .equ    RXBUF,       VARS+0x88      | 16 bytes
        .equ    RXMASK,      15
        .equ    TM_LAST,     VARS+0x98      | word: timer count when CLOCK was last updated
        .equ    FL_PH,       VARS+0x9A      | byte: LED phase 0..2 = address byte, 3 = dark
        .equ    FL_IDX,      VARS+0x9B      | byte: failed address being shown
        .equ    PH_START,    VARS+0x9C      | long: CLOCK when the LED phase started
        .equ    TM_PS,       VARS+0xA0      | long: timer counts per second (0 = no timer)
        .equ    FAILN,       VARS+0xA4      | byte: entries in FAILTAB
        .equ    FAILTAB,     VARS+0xA8      | MAXFAIL longs: distinct failed addresses
        .equ    BUF,         VARS+0x100     | 128-byte text buffer
        .equ    BUF2,        VARS+0x180     | 128-byte text buffer
        .equ    BARBUF,      BUF2           | the bars are drawn in BUF2 (never in use then)
        .equ    CLOCK,       VARS+0x200     | long: timer counts since start-up (polls without a timer)
        .equ    TSTART,      VARS+0x204     | long: CLOCK when the current test started
        .equ    WTAB,        VARS+0x208     | NTESTS longs: CLOCK counts each test took last time
        .equ    TB_ON,       VARS+0x230     | byte: test bar follows CLOCK (else steps)
        .equ    ERR_OFF,     VARS+0x231     | byte: errors line - STAT_L (1 quick, 3 full)
        .equ    BARW,        VARS+0x232     | word: progress bar cells (SCRW - BAR_EXTRA + 1)
        .equ    TB_T,        VARS+0x234     | long: expected CLOCK counts for this test
        .equ    TB_NEXT,     VARS+0x238     | long: CLOCK at the next test bar redraw
        .equ    TB_STEP,     VARS+0x23C     | long: CLOCK counts between redraws
        .equ    SVB,         VARS+0x240     | long: system variable block (0 = pointer not valid)
        .equ    ERR_DIRTY,   VARS+0x244     | byte: errors line out of date
        .equ    SCRW,        VARS+0x246     | word: usable screen columns (width - 1)
        .equ    ERR_T0,      VARS+0x248     | long: CLOCK when the errors were last shown
        .equ    UNIT,        VARS+0x24C     | long: CLOCK counts for a quarter pass over all tested RAM

        .macro  LEDW reg                    | logical value in \reg (1 = lit), destroys \reg
        .if LED_INVERT
        not.b   \reg
        .endif
        move.b  \reg,LED_ADDR
        .endm

| Count D4 down; every CHUNK times show A0 on the LEDs and poll for input.
        .macro  POLL
        subq.w  #1,%d4
        bne.s   9f
        bsr     poll_led
        move.w  #CHUNK,%d4
9:
        .endm

| xorshift32 step: \r = next random value, \t is scratch
        .macro  RND r,t
        move.l  \r,\t
        lsl.l   #8,\t
        lsl.l   #5,\t
        eor.l   \t,\r                       | ^= << 13
        move.l  \r,\t
        clr.w   \t
        swap    \t
        lsr.l   #1,\t
        eor.l   \t,\r                       | ^= >> 17
        move.l  \r,\t
        lsl.l   #5,\t
        eor.l   \t,\r                       | ^= << 5
        .endm

| Compare (A0) with D1; record an error if different.  Uses D2.
        .macro  CHECK
        move.l  (%a0),%d2
        cmp.l   %d1,%d2
        beq.s   8f
        bsr     note_err
8:
        .endm

| Address test offsets: 0 -> 4 -> 8 -> 16 ...
        .macro  NEXTOFF r
        tst.l   \r
        bne.s   7f
        moveq   #2,\r
7:      add.l   \r,\r
        .endm

| The vector table is the start of the image and VBR points at it.  Entries 0
| and 1 (reset SP and PC) are only ever read from address 0 at power-on, so
| entry 0 holds the jump to init.  Only vectors 0-63 exist: the cards here
| interrupt through the autovectors (25-31) and never supply vectors 64-255.
_start:
vectors:
        bra.w   init                        | 0 (4 bytes)
        .long   _start                      | 1
        .long   exc_bus                     | 2
        .long   exc_addr                    | 3
        .long   exc_ill                     | 4
        .rept   26                          | 5..30
        .long   exc_other
        .endr
        .long   exc_nmi                     | 31: level 7 autovector (NMI)
        .rept   32                          | 32..63
        .long   exc_other
        .endr

init:
        move.w  #0x2700,%sr
        | Copy the code from where the ROM loaded it to where it is linked, then
        | continue there.  Until the jump only PC-relative and immediate
        | addresses may be used (the assembler makes most references to our
        | own labels PC-relative).
        lea     _start(%pc),%a0             | where we are
        move.l  #_start,%a1                 | where we belong
        cmpa.l  %a0,%a1
        beq.s   i_home
        move.w  #(code_end-_start)/4-1,%d0
i_cp:   move.l  (%a0)+,(%a1)+
        dbra    %d0,i_cp
        move.l  #i_home,%a0
        jmp     (%a0)
i_home: lea     STACK_TOP,%sp
        lea     VARS,%a0                    | clear variables and buffers
        move.w  #VARS_SIZE/4-1,%d0
i_clr:  clr.l   (%a0)+
        dbra    %d0,i_clr
        moveq   #3,%d0                      | A0 = STACK_BOT: mark the stack's floor
i_stk:  move.l  #STK_MAGIC,(%a0)+
        dbra    %d0,i_stk
        move.b  #L0+12,STAT_L               | until the real layout is known
        move.b  #L0+1,NEXTL
        move.l  #0x2545F491,RSTATE
        move.w  #0x2700,SR_RUN              | polled serial until an interrupt is set up
        move.l  SYS_VARS,%d0                | system variable block, if the pointer is sane
        cmp.l   #0xFF800000,%d0
        bcs.s   sv_bad
        cmp.l   #IMG_BASE,%d0
        bcs.s   sv_ok
sv_bad: moveq   #0,%d0
sv_ok:  move.l  %d0,SVB
        move.w  #49,SCRW                    | screen width - 1 (a spare last column)
        btst    #0,SYSFLAG
        beq.s   sw_ok
        move.w  #79,SCRW
sw_ok:  move.w  SCRW,%d0
        subi.w  #BAR_EXTRA-1,%d0
        move.w  %d0,BARW                    | bars fill the screen width
        moveq   #-1,%d0
        move.l  %d0,SER_LAST
        lea     s_banner,%a0
        moveq   #L0,%d0
        bsr     con_print
        move.l  #vectors,%d0
        movec   %d0,%vbr                    | from here our handlers report faults

        bsr     probe_led
        bsr     tm_init
        bsr     find_serial                 | sets SER_BASE, inits UART
        bsr     find_kbd                    | sets KBD_ST / KBD_DT
        lea     s_bnrser,%a0                | banner to serial too, now it is set up
        bsr     say_ser
        bsr     hw_info

        | ---- RAM segment: lowest free RAM .. the program ----
        move.l  LOWRAM_VAR,%d0
        and.l   #0x00FFFFFF,%d0
        or.l    #0xFF000000,%d0
        addq.l  #3,%d0
        andi.w  #0xFFFC,%d0                 | round up to a long
        cmp.l   #0xFF800000,%d0
        bcs.s   lr_bad                      | below the 8MB RAM window: invalid
        cmp.l   #IMG_BASE,%d0
        bcs.s   lr_ok
lr_bad: move.l  #FALLBACK_LOW,%d0
lr_ok:  lea     SEGTAB,%a0
        move.l  %d0,(%a0)+
        move.l  #IMG_BASE,(%a0)+

        | ---- total memory: the system variable block sits at the bottom of RAM ----
        move.l  SVB,%d0
        bne.s   mm_ok
        move.l  SEGTAB,%d0                  | fallback: the lowest tested address
mm_ok:  move.l  %d0,%d5                     | RAM base
        neg.l   %d0                         | bytes = 0 - base
        moveq   #10,%d1
        lsr.l   %d1,%d0                     | KB
        lea     BUF,%a1
        lea     s_mem,%a0
        bsr     cpystr
        bsr     dec32
        lea     s_kb,%a0
        bsr     cpystr
        move.l  %d5,%d0
        bsr     hex32
        lea     s_test,%a0
        bsr     cpystr
        move.l  SEGTAB,%d0
        bsr     hex32
        move.b  #0x2D,(%a1)+
        move.l  #IMG_BASE-1,%d0
        bsr     hex32
        clr.b   (%a1)
        lea     BUF,%a0
        bsr     sayl
        lea     BUF,%a1                     | the hole for the program itself
        lea     s_prog,%a0
        bsr     cpystr
        move.l  #IMG_BASE,%d0
        bsr     hex32
        move.b  #0x2D,(%a1)+
        move.l  #IMG_END-1,%d0
        bsr     hex32
        lea     s_prog2,%a0
        bsr     cpystr
        move.l  #IMG_END-IMG_BASE,%d0
        bsr     dec32
        lea     s_prog3,%a0
        bsr     cpystr
        clr.b   (%a1)
        lea     BUF,%a0
        bsr     sayl

        | ---- LED scale: smallest power-of-two step that fits the range in 8 bits ----
        move.l  SEGTAB,%d1
        move.l  %d1,LED_BASE
        move.l  #IMG_BASE-1,%d0
        sub.l   %d1,%d0                     | highest offset
        moveq   #0,%d2
ls_lp:  move.l  %d0,%d3
        lsr.l   %d2,%d3
        cmpi.l  #255,%d3
        bls.s   ls_ok
        addq.w  #1,%d2
        bra.s   ls_lp
ls_ok:  move.b  %d2,LED_SHIFT
        move.b  NEXTL,STAT_L                | status lines follow the start-up report

        | ---- UNIT: time two fill passes over the first 64 KB tested, scaled to a
        | quarter pass over all tested RAM (CLOCK counts polls without a timer,
        | which comes out the same way) ----
        bsr     clk_upd
        move.l  CLOCK,%d5
        move.l  SEGTAB,%d0
        move.l  %d0,SEG_S
        add.l   #0x10000,%d0
        move.l  %d0,SEG_E
        clr.l   PAT
        bsr     fill_seg
        bsr     fill_seg
        bsr     clk_upd
        move.l  CLOCK,%d0
        sub.l   %d5,%d0                     | counts for 2 x 64 KB
        lea     SEGTAB,%a0
        move.l  4(%a0),%d1
        sub.l   (%a0),%d1                   | bytes tested
        clr.w   %d1
        swap    %d1                         | in 64 KB
        bsr     mul32
        lsr.l   #3,%d0                      | / 2 passes / 4 quarters
        move.l  %d0,UNIT

| ---- (re)start the test sequence; F jumps here from anywhere ----
restart:
        move.w  #0x2700,%sr
        lea     STACK_TOP,%sp
        clr.b   PRINT_FLAG
        clr.l   CYCLE
        moveq   #-1,%d0
        move.l  %d0,SER_LAST
        move.b  #1,ERR_OFF                  | quick: errors right under the status
        tst.b   FULL
        beq.s   rs_cl
        move.b  #3,ERR_OFF                  | full: under the two bars
rs_cl:  lea     BUF,%a0                     | clear the lines under the status line
        movea.l %a0,%a1
        bsr     pad
        moveq   #4,%d0
rs_cl1: bsr     stat_print
        subq.w  #1,%d0
        bne.s   rs_cl1
        move.w  SR_RUN,%sr                  | from here serial input arrives by interrupt

| ================= main loop: run every test in the table, forever =================
cycle:
        lea     testtab,%a0
        move.l  %a0,TPTR
t_next: movea.l TPTR,%a0
        move.l  %a0,%d0
        sub.l   #testtab,%d0
        lsr.w   #3,%d0                      | test number = entry number
        tst.l   (%a0)
        beq.s   t_done
        tst.b   FULL
        bne.s   t_run
        cmpi.w  #QUICK_N,%d0                | quick mode: first tests only
        bcc.s   t_done
t_run:
        lea     STACK_BOT,%a2               | stack still within its 1 KB?
        moveq   #3,%d1
t_stk:  cmpi.l  #STK_MAGIC,(%a2)+
        bne     stk_bad
        dbra    %d1,t_stk
        move.b  %d0,TESTNO
        move.l  (%a0)+,TNAME
        movea.l (%a0)+,%a1
        move.l  %a0,TPTR
        clr.w   STEP
        clr.w   STEPS
        clr.w   WAIT_S
        move.l  CLOCK,TSTART
        moveq   #0,%d0
        move.b  TESTNO,%d0
        bsr     bar_draw
        bsr     tbar_start
        jsr     (%a1)                       | tests may change any register
        moveq   #0,%d0                      | remember how long it took
        move.b  TESTNO,%d0
        lsl.w   #2,%d0
        lea     WTAB,%a0
        move.l  CLOCK,%d1
        sub.l   TSTART,%d1
        move.l  %d1,0(%a0,%d0.w)
        bra     t_next
t_done: addq.l  #1,CYCLE
        bra     cycle

testtab:
        .long   n_t0, t_addr_walk
        .long   n_t1, t_own_addr
        .long   n_t2, t_mi_ones
        .long   n_t3, t_mi_8bit
        .long   n_t4, t_mi_rand
        .long   n_t5, t_block_move
        .long   n_t6, t_rand_seq
        .long   n_t7, t_mod20
        .long   n_t8, t_fade
        .long   n_t9, t_hammer
        .long   0

| ---- run the routine in A1 once per RAM segment (SEG_S/SEG_E set for it) ----
each_seg:
        move.l  %a1,BODY
        moveq   #0,%d0
es_lp:  move.l  %d0,-(%sp)
        lsl.l   #3,%d0
        lea     SEGTAB,%a0
        move.l  0(%a0,%d0.l),SEG_S
        move.l  4(%a0,%d0.l),SEG_E
        movea.l BODY,%a1
        jsr     (%a1)
        move.l  (%sp)+,%d0
        addq.l  #1,%d0
        cmpi.l  #NSEG,%d0
        bcs.s   es_lp
        rts

| ---- start step D0.w of the current test and show it ----
set_step:
        move.w  %d0,STEP
        bra     show_status

| ---- record a miscompare: A0 = address, D1 = expected, D2 = read (preserves regs) ----
note_err:
        addq.l  #1,ERRCNT
        move.l  %a0,ERR_A
        move.l  %d1,ERR_E
        move.l  %d2,ERR_G
        move.b  TESTNO,ERR_T
        move.b  #1,ERR_DIRTY
        bsr     err_due                     | a failing chip mustn't print for every error
        movem.l %d0/%a1,-(%sp)
        moveq   #0,%d0                      | seen this address before?
        move.b  FAILN,%d0
        lea     FAILTAB,%a1
        bra.s   ne_chk
ne_lp:  cmpa.l  (%a1)+,%a0
        beq.s   ne_old
ne_chk: dbra    %d0,ne_lp
        cmpi.b  #MAXFAIL,FAILN
        bcc.s   ne_old                      | table full: status line only
        move.l  %a0,(%a1)                   | A1 is at the first free entry
        addq.b  #1,FAILN
        movem.l (%sp)+,%d0/%a1
        move.l  CLOCK,ERR_T0                | new address: on screen now, then
        bsr     show_status                 | stop and show it on the LEDs
        bsr     err_flash
        bra     tm_sync                     | the LED clock restarts after the wait
ne_old: movem.l (%sp)+,%d0/%a1
        rts

| ---- show the errors if they changed and the last showing was over a quarter
| second ago; otherwise a later poll does it (preserves regs) ----
err_due:
        tst.b   ERR_DIRTY
        beq.s   ed_ret
        movem.l %d0-%d1,-(%sp)
        move.l  CLOCK,%d0
        sub.l   ERR_T0,%d0
        move.l  TM_PS,%d1
        bne.s   ed_q
        move.l  #NOTM_CALLS,%d1
ed_q:   lsr.l   #2,%d1
        cmp.l   %d1,%d0
        movem.l (%sp)+,%d0-%d1              | (leaves the flags alone)
        bcs.s   ed_ret
        move.l  CLOCK,ERR_T0
        bra     show_status
ed_ret: rts

| ---- failing address A0 on the LEDs: bits 7-0, 15-8, 23-16 for 1 s each,
| then 1 s dark (preserves regs; input is still polled) ----
err_flash:
        movem.l %d0-%d2,-(%sp)
        move.l  %a0,%d2
        moveq   #2,%d0                      | three bytes, lowest first
ef_lp:  move.b  %d2,%d1
        bsr     led_set
        move.l  %d0,-(%sp)
        bsr     one_sec
        move.l  (%sp)+,%d0
        lsr.l   #8,%d2
        dbra    %d0,ef_lp
        moveq   #0,%d1
        bsr     led_set
        bsr     one_sec
        movem.l (%sp)+,%d0-%d2
        rts

| ---- next random number in D0 ----
rand_next:
        move.l  %d1,-(%sp)
        move.l  RSTATE,%d0
        RND     %d0,%d1
        move.l  %d0,RSTATE
        move.l  (%sp)+,%d1
        rts

| ================= segment routines (SEG_S..SEG_E) =================

| fill with PAT
fill_seg:
        movea.l SEG_S,%a0
        movea.l SEG_E,%a2
        move.l  PAT,%d0
        move.w  #CHUNK,%d4
fl_lp:  move.l  %d0,(%a0)+
        POLL
        cmpa.l  %a2,%a0
        bcs.s   fl_lp
        rts

| check every long equals PAT
check_seg:
        movea.l SEG_S,%a0
        movea.l SEG_E,%a2
        move.l  PAT,%d1
        move.w  #CHUNK,%d4
ck_lp:  CHECK
        addq.l  #4,%a0
        POLL
        cmpa.l  %a2,%a0
        bcs.s   ck_lp
        rts

| moving inversions with PAT: fill; upwards check PAT, write ~PAT;
| downwards check ~PAT, write PAT
mi_seg:
        bsr     fill_seg
        movea.l SEG_S,%a0
        movea.l SEG_E,%a2
        move.l  PAT,%d1
        move.l  %d1,%d0
        not.l   %d0
mu_lp:  CHECK
        move.l  %d0,(%a0)+
        POLL
        cmpa.l  %a2,%a0
        bcs.s   mu_lp
        movea.l SEG_E,%a0
        movea.l SEG_S,%a2
        exg     %d0,%d1                     | expect ~PAT, write PAT
md_lp:  subq.l  #4,%a0
        CHECK
        move.l  %d0,(%a0)
        POLL
        cmpa.l  %a2,%a0
        bhi.s   md_lp
        rts

| walking-ones address test.  Positions: base and base + 4 << k inside the
| segment.  All hold P; each in turn is set to ~P and every other position must
| still read P.  Done for P = 0x55555555 and 0xAAAAAAAA.
aw_seg:
        movea.l SEG_S,%a3
        move.l  SEG_E,%d5
        sub.l   %a3,%d5                     | segment size
        move.l  #0x55555555,%d0
        moveq   #1,%d4                      | two patterns
aw_pat: moveq   #0,%d6
aw_f:   move.l  %d0,0(%a3,%d6.l)            | every position = P
        NEXTOFF %d6
        cmp.l   %d5,%d6
        bcs.s   aw_f
        move.l  %d0,%d3
        not.l   %d3                         | ~P
        moveq   #0,%d7                      | position being flipped
aw_o:   move.l  %d3,0(%a3,%d7.l)
        moveq   #0,%d6
aw_i:   cmp.l   %d7,%d6
        beq.s   aw_in
        lea     0(%a3,%d6.l),%a0
        move.l  %d0,%d1
        CHECK
aw_in:  NEXTOFF %d6
        cmp.l   %d5,%d6
        bcs.s   aw_i
        lea     0(%a3,%d7.l),%a0            | the flipped one itself
        move.l  %d3,%d1
        CHECK
        move.l  %d0,(%a0)                   | restore P
        bsr     poll_led
        NEXTOFF %d7
        cmp.l   %d5,%d7
        bcs.s   aw_o
        not.l   %d0
        dbra    %d4,aw_pat
        rts

| own address: every long = its address, check and write the complement, check
oa_seg:
        movea.l SEG_S,%a0
        movea.l SEG_E,%a2
        move.w  #CHUNK,%d4
oa_f:   move.l  %a0,%d0
        move.l  %d0,(%a0)+
        POLL
        cmpa.l  %a2,%a0
        bcs.s   oa_f
        movea.l SEG_S,%a0
oa_c:   move.l  %a0,%d1
        CHECK
        not.l   %d1
        move.l  %d1,(%a0)+
        POLL
        cmpa.l  %a2,%a0
        bcs.s   oa_c
        movea.l SEG_S,%a0
oa_c2:  move.l  %a0,%d1
        not.l   %d1
        CHECK
        addq.l  #4,%a0
        POLL
        cmpa.l  %a2,%a0
        bcs.s   oa_c2
        rts

| random number sequence from SEED: fill; check and write the complement;
| check the complement
rs_seg:
        movea.l SEG_S,%a0
        movea.l SEG_E,%a2
        move.l  SEED,%d5
        move.w  #CHUNK,%d4
rs_f:   RND     %d5,%d3
        move.l  %d5,(%a0)+
        POLL
        cmpa.l  %a2,%a0
        bcs.s   rs_f
        movea.l SEG_S,%a0
        move.l  SEED,%d5
rs_c:   RND     %d5,%d3
        move.l  %d5,%d1
        CHECK
        not.l   %d1
        move.l  %d1,(%a0)+
        POLL
        cmpa.l  %a2,%a0
        bcs.s   rs_c
        movea.l SEG_S,%a0
        move.l  SEED,%d5
rs_c2:  RND     %d5,%d3
        move.l  %d5,%d1
        not.l   %d1
        CHECK
        addq.l  #4,%a0
        POLL
        cmpa.l  %a2,%a0
        bcs.s   rs_c2
        rts

| modulo 20 at offset OFF: write PAT to every 20th long, ~PAT to all the others
| (twice), then check the PAT longs
md_seg:
        movea.l SEG_E,%a2
        move.l  OFF,%d5
        move.l  %d5,%d0
        lsl.l   #2,%d0
        movea.l SEG_S,%a3
        adda.l  %d0,%a3                     | first long at this offset
        move.l  PAT,%d0
        move.w  #CHUNK,%d4
        movea.l %a3,%a0
mw_lp:  cmpa.l  %a2,%a0
        bcc.s   mw_end
        move.l  %d0,(%a0)
        lea     80(%a0),%a0
        POLL
        bra.s   mw_lp
mw_end: not.l   %d0
        moveq   #1,%d7                      | two rounds
mo_it:  movea.l SEG_S,%a0
        moveq   #0,%d6                      | position mod 20
mo_lp:  cmp.l   %d5,%d6
        beq.s   mo_sk
        move.l  %d0,(%a0)
mo_sk:  addq.l  #4,%a0
        addq.l  #1,%d6
        moveq   #20,%d3
        cmp.l   %d3,%d6
        bcs.s   mo_c
        moveq   #0,%d6
mo_c:   POLL
        cmpa.l  %a2,%a0
        bcs.s   mo_lp
        dbra    %d7,mo_it
        movea.l %a3,%a0
        move.l  PAT,%d1
mc_lp:  cmpa.l  %a2,%a0
        bcc.s   mc_end
        CHECK
        lea     80(%a0),%a0
        POLL
        bra.s   mc_lp
mc_end: rts

| block move: the first half A gets shifting patterns inverted every 8 bytes,
| the second half B their complement; A and B are copied over each other 64
| times (32-byte MOVEM blocks), ending with B -> A, then both are checked.
bm_fill:                                    | A0 = start, D7 = 0 or -1 (invert)
        movea.l %a0,%a2
        adda.l  BM_LEN,%a2
        moveq   #1,%d5
bf_lp:  move.l  %d5,%d0
        eor.l   %d7,%d0
        move.l  %d0,(%a0)+
        move.l  %d0,(%a0)+
        not.l   %d0
        move.l  %d0,(%a0)+
        move.l  %d0,(%a0)+
        rol.l   #1,%d5
        POLL
        cmpa.l  %a2,%a0
        bcs.s   bf_lp
        rts

bm_check:                                   | A0 = start
        movea.l %a0,%a2
        adda.l  BM_LEN,%a2
        moveq   #1,%d5
bk_lp:  move.l  %d5,%d1
        CHECK
        addq.l  #4,%a0
        CHECK
        addq.l  #4,%a0
        not.l   %d1
        CHECK
        addq.l  #4,%a0
        CHECK
        addq.l  #4,%a0
        rol.l   #1,%d5
        POLL
        cmpa.l  %a2,%a0
        bcs.s   bk_lp
        rts

bm_seg:
        move.l  SEG_E,%d0
        sub.l   SEG_S,%d0
        lsr.l   #1,%d0
        andi.l  #0xFFFFFFE0,%d0             | half, whole 32-byte blocks
        beq.s   bm_ret
        move.l  %d0,BM_LEN
        movea.l SEG_S,%a3                   | A
        movea.l %a3,%a6
        adda.l  %d0,%a6                     | B
        move.w  #CHUNK,%d4
        movea.l %a3,%a0
        moveq   #0,%d7
        bsr     bm_fill
        movea.l %a6,%a0
        moveq   #-1,%d7
        bsr     bm_fill
        moveq   #0,%d6                      | move number
bm_mv:  movea.l %a3,%a0                     | even: A -> B
        movea.l %a6,%a1
        btst    #0,%d6
        beq.s   bm_go
        exg     %a0,%a1                     | odd: B -> A
bm_go:  movea.l %a0,%a2
        adda.l  BM_LEN,%a2
bc_lp:  movem.l (%a0)+,%d0-%d3/%d5/%d7/%a4-%a5
        movem.l %d0-%d3/%d5/%d7/%a4-%a5,(%a1)
        lea     32(%a1),%a1
        POLL
        cmpa.l  %a2,%a0
        bcs.s   bc_lp
        addq.w  #1,%d6
        cmpi.w  #64,%d6
        bcs.s   bm_mv
        movea.l %a3,%a0
        bsr     bm_check
        movea.l %a6,%a0
        bsr     bm_check
bm_ret: rts

| hammer: fill with PAT, read each pair (a, a + HAM_DIST) HAM_COUNT times for
| a every 2 * HAM_DIST, then check the whole segment
hm_seg:
        bsr     fill_seg
        movea.l SEG_S,%a3
        move.l  SEG_E,%d6
        sub.l   %a3,%d6                     | bytes left from A3; counting down this way
                                            | can't wrap past 0xFFFFFFFF at the top segment
hm_blk: cmpi.l  #HAM_DIST,%d6
        bls.s   hm_chk                      | no room for the second address
        move.l  %a3,%d0
        add.l   #HAM_DIST,%d0
        movea.l %d0,%a1
        move.w  #HAM_COUNT-1,%d3
hm_lp:  tst.l   (%a3)
        tst.l   (%a1)
        dbra    %d3,hm_lp
        movea.l %a3,%a0
        bsr     poll_led
        sub.l   #2*HAM_DIST,%d6
        bls.s   hm_chk
        adda.l  #2*HAM_DIST,%a3
        bra.s   hm_blk
hm_chk: bra     check_seg

| ================= tests =================

t_addr_walk:
        move.w  #1,STEPS
        moveq   #1,%d0
        bsr     set_step
        lea     aw_seg,%a1
        bra     each_seg

t_own_addr:
        move.w  #1,STEPS
        moveq   #1,%d0
        bsr     set_step
        lea     oa_seg,%a1
        bra     each_seg

t_mi_ones:
        move.w  #2,STEPS
        moveq   #1,%d0
        bsr     set_step
        clr.l   PAT
        lea     mi_seg,%a1
        bsr     each_seg
        moveq   #2,%d0
        bsr     set_step
        moveq   #-1,%d0
        move.l  %d0,PAT
        lea     mi_seg,%a1
        bra     each_seg

t_mi_8bit:                                  | 0x01010101 << 0..7 (the inversion covers ~)
        move.w  #8,STEPS
        clr.l   LOOPI
t4_lp:  move.l  LOOPI,%d0
        addq.w  #1,%d0
        bsr     set_step
        move.l  #0x01010101,%d1
        move.l  LOOPI,%d0
        lsl.l   %d0,%d1
        move.l  %d1,PAT
        lea     mi_seg,%a1
        bsr     each_seg
        addq.l  #1,LOOPI
        cmpi.l  #8,LOOPI
        bcs.s   t4_lp
        rts

t_mi_rand:
        move.w  #2,STEPS
        clr.l   LOOPI
t5_lp:  move.l  LOOPI,%d0
        addq.w  #1,%d0
        bsr     set_step
        bsr     rand_next
        move.l  %d0,PAT
        lea     mi_seg,%a1
        bsr     each_seg
        addq.l  #1,LOOPI
        cmpi.l  #2,LOOPI
        bcs.s   t5_lp
        rts

t_block_move:
        move.w  #1,STEPS
        moveq   #1,%d0
        bsr     set_step
        lea     bm_seg,%a1
        bra     each_seg

t_rand_seq:
        move.w  #1,STEPS
        moveq   #1,%d0
        bsr     set_step
        bsr     rand_next                   | never 0, so the sequence never sticks
        move.l  %d0,SEED
        lea     rs_seg,%a1
        bra     each_seg

t_mod20:                                    | steps 1-20: random P, 21-40: ~P
        move.w  #40,STEPS
        bsr     rand_next
        move.l  %d0,SEED
        clr.l   LOOPI
t9_lp:  move.l  LOOPI,%d0
        addq.w  #1,%d0
        bsr     set_step
        move.l  SEED,%d1
        move.l  LOOPI,%d0
        cmpi.l  #20,%d0
        bcs.s   t9_p
        not.l   %d1
        subi.l  #20,%d0
t9_p:   move.l  %d1,PAT
        move.l  %d0,OFF
        lea     md_seg,%a1
        bsr     each_seg
        addq.l  #1,LOOPI
        cmpi.l  #40,LOOPI
        bcs.s   t9_lp
        rts

t_fade:                                     | step 1: zeros, step 2: ones
        move.w  #2,STEPS
        clr.l   LOOPI
tf_lp:  move.l  LOOPI,%d0
        addq.w  #1,%d0
        bsr     set_step
        moveq   #0,%d0
        tst.l   LOOPI
        beq.s   tf_p
        moveq   #-1,%d0
tf_p:   move.l  %d0,PAT
        lea     fill_seg,%a1
        bsr     each_seg
        move.w  #FADE_SECS,WAIT_S
tf_w:   bsr     show_status                 | countdown (screen only)
        bsr     one_sec
        bsr     led_tick
        bsr     tbar_chk
        subq.w  #1,WAIT_S
        bne.s   tf_w
        bsr     show_status
        lea     check_seg,%a1
        bsr     each_seg
        addq.l  #1,LOOPI
        cmpi.l  #2,LOOPI
        bcs.s   tf_lp
        rts

t_hammer:                                   | step 1: zeros, step 2: ones
        move.w  #2,STEPS
        moveq   #1,%d0
        bsr     set_step
        clr.l   PAT
        lea     hm_seg,%a1
        bsr     each_seg
        moveq   #2,%d0
        bsr     set_step
        moveq   #-1,%d0
        move.l  %d0,PAT
        lea     hm_seg,%a1
        bra     each_seg

| ---- about one second, then poll input ----
one_sec:                                    | in 32 slices, keeping CLOCK up to date
        move.l  %d1,-(%sp)
        moveq   #31,%d1
os_sl:  move.l  #ONE_SEC/32,%d0
        bsr     delay
        bsr     clk_upd
        dbra    %d1,os_sl
        move.l  (%sp)+,%d1
        bra     poll_keys

| ================= status display =================
| Line STAT_L:   Cycle N  Test T [name]  step/steps  (wait S s)
| Line STAT_L+1: cycle progress bar (bar_draw)       } full mode only
| Line STAT_L+2: test progress bar (tbar_*)           }
| Line STAT_L+ERR_OFF:   No errors | Errors: N  Last: test T at A expected E got G
| Line STAT_L+ERR_OFF+1: exceptions
| ERR_OFF is 3 in full mode, 1 in quick mode (no bars, no gap).
| Serial gets the first line when the test or step changes, and the second
| line when the error count changes.
show_status:
        movem.l %d0-%d7/%a0-%a6,-(%sp)
        clr.b   ERR_DIRTY                   | both lines are redrawn
        lea     BUF,%a1
        lea     s_quick,%a0
        tst.b   FULL
        beq.s   ss_m
        lea     s_full,%a0
ss_m:   bsr     cpystr
        lea     s_cyc,%a0
        bsr     cpystr
        move.l  CYCLE,%d0
        bsr     dec32
        lea     s_tst,%a0
        bsr     cpystr
        moveq   #0,%d0
        move.b  TESTNO,%d0
        bsr     dec32
        move.b  #0x20,(%a1)+
        move.b  #0x5B,(%a1)+                | [
        movea.l TNAME,%a0
        bsr     cpystr
        move.b  #0x5D,(%a1)+                | ]
        tst.w   STEPS
        beq.s   ss_w
        move.b  #0x20,(%a1)+
        move.b  #0x20,(%a1)+
        moveq   #0,%d0
        move.w  STEP,%d0
        bsr     dec32
        move.b  #0x2F,(%a1)+                | /
        moveq   #0,%d0
        move.w  STEPS,%d0
        bsr     dec32
ss_w:   tst.w   WAIT_S
        beq.s   ss_1
        lea     s_wait,%a0
        bsr     cpystr
        moveq   #0,%d0
        move.w  WAIT_S,%d0
        bsr     dec32
        lea     s_secs,%a0
        bsr     cpystr
ss_1:   clr.b   (%a1)
        moveq   #0,%d0                      | serial: only on a new test or step
        move.b  TESTNO,%d0
        swap    %d0
        move.w  STEP,%d0
        cmp.l   SER_LAST,%d0
        beq.s   ss_1p
        move.l  %d0,SER_LAST
        lea     BUF,%a0
        bsr     say_ser
ss_1p:  lea     BUF,%a0
        moveq   #0,%d0
        bsr     stat_pad

        lea     BUF2,%a1
        tst.l   ERRCNT
        bne.s   ss_bad
        lea     s_noerr,%a0
        bsr     cpystr
        bra.s   ss_pr
ss_bad: lea     s_errs,%a0
        bsr     cpystr
        move.l  ERRCNT,%d0
        bsr     dec32
        lea     s_last,%a0
        bsr     cpystr
        moveq   #0,%d0
        move.b  ERR_T,%d0
        bsr     dec32
        lea     s_at,%a0
        bsr     cpystr
        move.l  ERR_A,%d0
        bsr     hex32
        lea     s_exp,%a0
        bsr     cpystr
        move.l  ERR_E,%d0
        bsr     hex32
        lea     s_got,%a0
        bsr     cpystr
        move.l  ERR_G,%d0
        bsr     hex32
ss_pr:  clr.b   (%a1)
        move.l  ERRCNT,%d0                  | serial: only when the count changes
        cmp.l   ERR_SHOWN,%d0
        beq.s   ss_2p
        move.l  %d0,ERR_SHOWN
        lea     BUF2,%a0
        bsr     say_ser
ss_2p:  lea     BUF2,%a0
        moveq   #0,%d0
        move.b  ERR_OFF,%d0
        bsr     stat_pad
        movem.l (%sp)+,%d0-%d7/%a0-%a6
        rts

| pad the string ending at A1 (buffer A0) with spaces to SCRW, so a shorter line
| fully replaces a longer one on screen; a longer one is cut so it can't wrap
| onto the next line (serial gets the whole line before this)
pad:    move.l  %d0,-(%sp)
        move.w  SCRW,%d0
        lea     0(%a0,%d0.w),%a2
        move.l  (%sp)+,%d0
        cmpa.l  %a2,%a1
        bls.s   pd_lp
        movea.l %a2,%a1
pd_lp:  cmpa.l  %a2,%a1
        bcc.s   pd_e
        move.b  #0x20,(%a1)+
        bra.s   pd_lp
pd_e:   clr.b   (%a1)
        rts

| ================= start-up hardware report =================
hw_info:
        movem.l %d0-%d7/%a0-%a4,-(%sp)

        | CPU
        lea     BUF,%a1
        lea     s_cpu,%a0
        bsr     cpystr
        move.b  #0x31,(%a1)+                | MC6801x...
        btst    #2,SYSFLAG2
        beq.s   hw_c1
        move.b  #0x30,-1(%a1)               | ...or MC68000
hw_c1:  move.b  #0x30,(%a1)+
        clr.b   (%a1)
        lea     BUF,%a0
        bsr     sayl

        | display
        lea     BUF,%a1
        lea     s_disp,%a0
        bsr     cpystr
        lea     s_col50,%a0
        btst    #0,SYSFLAG
        beq.s   hw_v1
        lea     s_col80,%a0
hw_v1:  bsr     cpystr
        btst    #6,SYSFLAG
        beq.s   hw_v2
        lea     s_hires,%a0
        bsr     cpystr
hw_v2:  clr.b   (%a1)
        lea     BUF,%a0
        bsr     sayl

        | I/O: internal HP-IB (7), then every DIO select code that answers
        lea     BUF,%a1
        lea     s_sc,%a0
        bsr     cpystr
        moveq   #0,%d6                      | items so far
        btst    #5,SYSFLAG
        bne.s   hw_scan
        lea     s_ihpib,%a0
        bsr     cpystr
        moveq   #1,%d6
hw_scan:
        moveq   #0,%d7                      | select code
hw_sc:  move.l  %d7,%d0
        swap    %d0
        clr.w   %d0
        add.l   #DIO_BASE+1,%d0             | ID register
        movea.l %d0,%a0
        bsr     badaddr
        moveq   #1,%d4                      | card width in select codes
        tst.l   %d0
        bne.s   hw_nx
        move.b  %d1,%d5
        andi.b  #0x7F,%d5                   | drop the "remote console" bit
        bsr     sc_sep
        move.l  %d7,%d0
        bsr     dec32
        move.b  #0x20,(%a1)+
        move.b  %d5,%d0
        bsr     card_name
        beq.s   hw_unk
        bsr     cpystr
        bra.s   hw_cnt
hw_unk: lea     s_id,%a0
        bsr     cpystr
        move.b  %d5,%d0
        bsr     hex8
hw_cnt: addq.w  #1,%d6
        move.b  %d5,%d0                     | double- and quad-wide cards
        andi.b  #0x1F,%d0
        cmpi.b  #26,%d0
        bne.s   hw_w2
        moveq   #4,%d4
hw_w2:  cmpi.b  #28,%d0
        beq.s   hw_w3
        cmpi.b  #29,%d0
        bne.s   hw_nx
hw_w3:  moveq   #2,%d4
hw_nx:  add.l   %d4,%d7
        cmpi.l  #32,%d7
        bcs.s   hw_sc
        tst.w   %d6
        bne.s   hw_io
        lea     s_none,%a0
        bsr     cpystr
hw_io:  clr.b   (%a1)
        lea     BUF,%a0
        bsr     sayl

        | serial console
        lea     BUF,%a1
        lea     s_ser,%a0
        bsr     cpystr
        lea     s_serfmt,%a0
        tst.l   SER_BASE
        bne.s   hw_s1
        lea     s_none,%a0
hw_s1:  bsr     cpystr
        clr.b   (%a1)
        lea     BUF,%a0
        bsr     sayl

        movem.l (%sp)+,%d0-%d7/%a0-%a4
        rts

| ---- before an I/O item: ", " and wrap to a new line when long ----
sc_sep: tst.w   %d6                         | first item: nothing to do
        beq.s   is_ret
        move.b  #0x2C,(%a1)+                | ','
        move.l  %a1,%d0
        sub.l   #BUF,%d0
        cmp.l   #56,%d0
        bcs.s   is_sp
        clr.b   (%a1)
        lea     BUF,%a0
        bsr     sayl
        lea     BUF,%a1
        lea     s_sccont,%a0
        bsr     cpystr
        rts
is_sp:  move.b  #0x20,(%a1)+
is_ret: rts

| ---- card name: D0.b = ID (remote bit cleared) -> A0 = name, Z set if unknown ----
| Tries the full ID first (98644 is 0x42), then the primary ID (low 5 bits).
card_name:
        movem.l %d1-%d2,-(%sp)
        move.b  %d0,%d2
        bsr.s   cn_find
        bne.s   cn_ret
        andi.b  #0x1F,%d2
        bsr.s   cn_find
cn_ret: movem.l (%sp)+,%d1-%d2              | movem leaves the flags alone
        rts
cn_find:                                    | D2.b = ID; A0 = name, Z clear if found
        lea     cardtab,%a0
cf_nx:  move.b  (%a0)+,%d1
        beq.s   cf_no                       | 0 ends the table
        cmp.b   %d1,%d2
        beq.s   cf_yes
cf_sk:  tst.b   (%a0)+                      | skip this name
        bne.s   cf_sk
        bra.s   cf_nx
cf_yes: moveq   #1,%d1                      | Z clear
        rts
cf_no:  suba.l  %a0,%a0
        moveq   #0,%d1                      | Z set
        rts

| ================= devices =================

| ---- keyboard: register addresses from the system variable block if valid ----
find_kbd:
        movem.l %d0-%d3/%a0-%a1,-(%sp)
        move.l  #HIL_BASE+3,KBD_ST          | default: internal keyboard
        move.l  #HIL_BASE+1,KBD_DT
        move.l  SVB,%d0
        beq.s   fk_done
        movea.l %d0,%a1
        move.l  KBD_ST_OFF(%a1),%d2
        move.l  KBD_DT_OFF(%a1),%d3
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
        | The keyboard controller arrives masked, and then reports nothing,
        | not even the Reset key.  Unmask it.
        movea.l KBD_ST,%a0                  | status and command share an address
        moveq   #KBD_ENABLE,%d1
        bsr     kbd_cmd
        move.l  #100000,%d0
fk_w2:  btst    #1,(%a0)                    | wait until it has taken the command
        beq.s   fk_fl
        subq.l  #1,%d0
        bne.s   fk_w2
fk_fl:  movea.l KBD_DT,%a1                  | drop anything already queued
        moveq   #15,%d1
fk_f1:  btst    #0,(%a0)
        beq.s   fk_ret
        move.b  (%a1),%d0
        dbra    %d1,fk_f1
fk_ret: movem.l (%sp)+,%d0-%d3/%a0-%a1
        rts

| ---- 8041 command: A0 = status/command address, D1.b = command (uses D0) ----
kbd_cmd:
        move.l  #100000,%d0
kc_w:   btst    #1,(%a0)                    | wait for input buffer empty
        beq.s   kc_go
        subq.l  #1,%d0
        bne.s   kc_w
kc_go:  move.b  %d1,(%a0)
        rts

| ---- find a 98626/98644 serial card (select code 9 first, then 0..31), init it ----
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
        movem.l %d1/%d3/%a1,-(%sp)
        move.l  %d2,%d0
        swap    %d0
        clr.w   %d0
        add.l   #DIO_BASE,%d0
        move.l  %d0,%d3                     | card base
        movea.l %d0,%a0
        addq.l  #1,%a0                      | ID register
        bsr     badaddr
        tst.l   %d0
        bne     ts_no
        andi.b  #0x3F,%d1                   | ID 0x02/0x42/0x82/0xC2 = 98626/98644
        cmpi.b  #0x02,%d1
        bne     ts_no
        movea.l %d3,%a0
        move.l  %d3,SER_BASE
        move.b  #0xFF,1(%a0)                | reset
        move.l  #2000,%d0
        bsr     delay
        move.b  #0,3(%a0)                   | card interrupts off
        move.b  #0x80,0x17(%a0)             | LCR: DLAB
        move.b  #16,0x11(%a0)               | divisor 16 = 9600 baud
        move.b  #0,0x13(%a0)
        move.b  #0x03,0x17(%a0)             | 8N1
        move.b  #0x07,0x15(%a0)             | FIFO on and reset (if the UART has one)
        move.b  #0x03,0x19(%a0)             | DTR | RTS
        | Receive by interrupt, so characters are not lost while the test is busy
        | (printing, error display).  Card level = 3 + bits 5:4 of its +3 register.
        tst.b   0x15(%a0)                   | clear anything pending: IIR, LSR, data
        tst.b   0x1B(%a0)
        tst.b   0x11(%a0)
        move.b  #0x01,0x13(%a0)             | IER: received data available
        moveq   #0x30,%d0
        and.b   3(%a0),%d0
        lsr.b   #4,%d0
        addq.b  #3,%d0                      | interrupt level 3..6
        moveq   #24,%d1                     | autovector = 24 + level
        add.l   %d0,%d1
        lsl.l   #2,%d1
        lea     vectors,%a1
        move.l  #ser_isr,0(%a1,%d1.l)
        subq.w  #1,%d0                      | run with mask = level - 1
        lsl.w   #8,%d0
        ori.w   #0x2000,%d0
        move.w  %d0,SR_RUN
        move.b  #0x80,3(%a0)                | card interrupt enable
        movem.l (%sp)+,%d1/%d3/%a1
        moveq   #0,%d0                      | Z set
        rts
ts_no:  movem.l (%sp)+,%d1/%d3/%a1
        moveq   #1,%d0                      | Z clear
        rts

ser_putc:                                   | D0.b = char (preserves regs); no-op without a card
        movem.l %d1-%d2/%a0,-(%sp)
        tst.l   SER_BASE
        beq.s   sp_ret
        movea.l SER_BASE,%a0
        move.l  #50000,%d2
sp_w:   btst    #5,0x1B(%a0)                | LSR: transmitter ready
        bne.s   sp_go
        subq.l  #1,%d2
        bne.s   sp_w
sp_go:  move.b  %d0,0x11(%a0)
sp_ret: movem.l (%sp)+,%d1-%d2/%a0
        rts

| ---- input polling: serial space reboots, F (serial or keyboard) goes to full
| mode; other input is discarded (preserves regs)
| (the keyboard Reset key arrives as an NMI, see exc_nmi) ----
poll_keys:
        movem.l %d0-%d3/%a0-%a1,-(%sp)
        move.l  SER_BASE,%d0
        beq.s   pk_kbd
        cmpi.w  #0x2700,SR_RUN
        beq.s   pk_poll
pk_rx:  moveq   #0,%d0                      | interrupt mode: take from the ring
        move.b  RX_TAIL,%d0
        cmp.b   RX_HEAD,%d0
        beq.s   pk_kbd
        lea     RXBUF,%a0
        move.b  0(%a0,%d0.w),%d1
        addq.b  #1,%d0
        andi.b  #RXMASK,%d0
        move.b  %d0,RX_TAIL
        bsr.s   pk_ch
        bra.s   pk_rx
pk_poll:
        movea.l %d0,%a0                     | polled mode: read the UART
        btst    #0,0x1B(%a0)                | LSR: data ready
        beq.s   pk_kbd
        move.b  0x11(%a0),%d1
        bsr.s   pk_ch
pk_kbd:
        moveq   #7,%d3                      | up to 8 pending keyboard bytes
        movea.l KBD_ST,%a0
        movea.l KBD_DT,%a1
pk_nx:  move.b  (%a0),%d2                   | status
        btst    #0,%d2                      | data ready
        beq.s   pk_done
        move.b  (%a1),%d1
        andi.b  #0xC0,%d2                   | bits 7:6 = 10: a key (not the knob)
        cmpi.b  #0x80,%d2
        bne.s   pk_nk
        cmpi.b  #KEY_F,%d1
        beq.s   go_full
pk_nk:  dbra    %d3,pk_nx
pk_done:
        movem.l (%sp)+,%d0-%d3/%a0-%a1
        rts

pk_ch:                                      | D1.b = serial character
        andi.b  #0x7F,%d1                   | drop a parity bit
        cmpi.b  #0x20,%d1
        beq     do_reboot
        andi.b  #0x5F,%d1                   | 'f' or 'F'
        cmpi.b  #0x46,%d1
        beq.s   go_full
        rts

go_full:                                    | full mode, restart the sequence
        move.b  #1,FULL
        bra     restart

| ---- show the address in A0 on the LEDs, then poll input (preserves regs) ----
poll_led:
        bsr     clk_upd
        bsr     err_due
        bsr     tbar_chk
        tst.b   FAILN                       | after an error the LEDs only show errors
        beq.s   pl_prog
        bsr     led_tick
        bra     poll_keys
pl_prog:
        movem.l %d0-%d1,-(%sp)
        move.l  %a0,%d0
        sub.l   LED_BASE,%d0
        moveq   #0,%d1
        move.b  LED_SHIFT,%d1
        lsr.l   %d1,%d0
        cmpi.l  #255,%d0
        bls.s   pl_ok
        move.l  #255,%d0
pl_ok:  move.b  %d0,%d1
        bsr     led_set
        movem.l (%sp)+,%d0-%d1
        bra     poll_keys

| ---- progress bar (screen line STAT_L+1, full mode only): share of this cycle's run time
| spent before test D0.w, drawn as each test starts (preserves regs).
| Each test is weighted by test_time. ----
bar_draw:
        tst.b   FULL                        | full mode only
        bne.s   bd_go
        rts
bd_go:  movem.l %d0-%d7/%a0-%a2,-(%sp)
        move.w  %d0,%d5                     | tests before this one are done
        moveq   #NTESTS,%d3
        moveq   #0,%d6                      | total
        moveq   #0,%d7                      | done
        moveq   #0,%d4                      | test number
bd_w:   move.w  %d4,%d0
        bsr     test_time
        add.l   %d0,%d6
        cmp.w   %d5,%d4
        bcc.s   bd_nd
        add.l   %d0,%d7
bd_nd:  addq.w  #1,%d4
        cmp.w   %d3,%d4
        bcs.s   bd_w
bd_sc:  cmpi.l  #0x8000,%d6                 | scale into 16 bits for divu
        bcs.s   bd_dv
        lsr.l   #1,%d6
        lsr.l   #1,%d7
        bra.s   bd_sc
bd_dv:  move.l  %d7,%d0
        mulu.w  #100,%d0
        divu.w  %d6,%d0
        andi.l  #0xFFFF,%d0                 | percent
        moveq   #1,%d1
        lea     s_bcyc,%a0
        bsr     bar_line
        movem.l (%sp)+,%d0-%d7/%a0-%a2
        rts

| ---- draw "label [###---] P%" for D0.l = P on line STAT_L + D1, A0 = label
| (changes D0-D2/A0-A2) ----
bar_line:
        move.w  %d1,-(%sp)
        lea     BARBUF,%a1
        bsr     cpystr
        move.b  #0x5B,(%a1)+                | [
        move.w  %d0,%d2
        mulu.w  BARW,%d2
        divu.w  #100,%d2                    | filled cells
        move.w  BARW,%d1
        subq.w  #1,%d1
bd_lp:  move.b  #0x2D,(%a1)                 | -
        tst.w   %d2
        beq.s   bd_nx
        move.b  #0x23,(%a1)                 | #
        subq.w  #1,%d2
bd_nx:  addq.l  #1,%a1
        dbra    %d1,bd_lp
        move.b  #0x5D,(%a1)+                | ]
        move.b  #0x20,(%a1)+
        bsr     dec32
        move.b  #0x25,(%a1)+                | %
        lea     BARBUF,%a0
        moveq   #0,%d0
        move.w  (%sp)+,%d0
        bra     stat_pad

| ---- test progress bar (line STAT_L+2, full mode only): CLOCK since the test
| started against test_time, redrawn at most every BARW-th of that time and
| never more than twice a second, so the memory loops only pay a compare ----
tbar_start:                                 | as a test starts (preserves regs)
        clr.b   TB_ON
        tst.b   FULL
        bne.s   tb_go
        rts
tb_go:  movem.l %d0-%d2/%a0-%a2,-(%sp)
        moveq   #0,%d0
        move.b  TESTNO,%d0
        bsr     test_time
        move.l  %d0,TB_T
        move.w  BARW,%d1
        bsr     div32                       | redraw every cell ...
        move.l  TM_PS,%d1
        bne.s   tb_h
        move.l  #NOTM_CALLS,%d1
tb_h:   lsr.l   #1,%d1                      | ... but not more than twice a second
        cmp.l   %d1,%d0
        bcc.s   tb_s
        move.l  %d1,%d0
tb_s:   move.l  %d0,TB_STEP
        add.l   CLOCK,%d0
        move.l  %d0,TB_NEXT
        move.b  #1,TB_ON
        moveq   #0,%d0
        moveq   #2,%d1
        lea     s_btst,%a0
        bsr     bar_line
        movem.l (%sp)+,%d0-%d2/%a0-%a2
        rts

tbar_chk:                                   | from the polls: redraw if due (preserves regs)
        tst.b   TB_ON
        beq.s   tc_ret
        move.l  %d0,-(%sp)
        move.l  CLOCK,%d0
        sub.l   TB_NEXT,%d0
        movem.l (%sp)+,%d0                  | (leaves the flags alone)
        bpl.s   tbar_time
tc_ret: rts

tbar_time:                                  | CLOCK - TSTART against TB_T
        movem.l %d0-%d2/%a0-%a2,-(%sp)
        move.l  TB_STEP,%d0
        add.l   CLOCK,%d0
        move.l  %d0,TB_NEXT
        move.l  CLOCK,%d0
        sub.l   TSTART,%d0                  | elapsed
        move.l  TB_T,%d1
        cmp.l   %d1,%d0
        bls.s   tt_sc
        move.l  %d1,%d0                     | taking longer than expected
tt_sc:  cmpi.l  #0x8000,%d1                 | scale into 16 bits for divu
        bcs.s   tt_dv
        lsr.l   #1,%d0
        lsr.l   #1,%d1
        bra.s   tt_sc
tt_dv:  tst.w   %d1
        beq.s   tt_ret
        mulu.w  #100,%d0
        divu.w  %d1,%d0
        andi.l  #0xFFFF,%d0
        cmpi.w  #99,%d0                     | full only when the next test starts
        bls.s   tt_dr
        moveq   #99,%d0
tt_dr:  moveq   #2,%d1
        lea     s_btst,%a0
        bsr     bar_line
tt_ret: movem.l (%sp)+,%d0-%d2/%a0-%a2
        rts

| ---- D0.l = D0.l / D1.w (unsigned) ----
div32:  movem.l %d2-%d3,-(%sp)
        move.l  %d0,%d2
        clr.w   %d2
        swap    %d2
        divu.w  %d1,%d2                     | rem_hi : q_hi
        move.l  %d2,%d3
        move.w  %d0,%d2                     | rem_hi : low word
        divu.w  %d1,%d2                     | rem : q_lo
        swap    %d3
        move.w  %d2,%d3                     | q_hi : q_lo
        move.l  %d3,%d0
        movem.l (%sp)+,%d2-%d3
        rts

| ---- D0.l = D0.l x D1.w (low 32 bits) ----
mul32:  move.l  %d2,-(%sp)
        move.l  %d0,%d2
        swap    %d2
        mulu.w  %d1,%d2
        swap    %d2
        clr.w   %d2
        mulu.w  %d1,%d0
        add.l   %d2,%d0
        move.l  (%sp)+,%d2
        rts

| ---- D0.w = test number -> D0.l = its expected run time in CLOCK counts: what
| it took last time, or else its estimate (never 0; preserves other regs) ----
test_time:
        movem.l %d1-%d2/%a0,-(%sp)
        move.w  %d0,%d2
        lsl.w   #2,%d0
        lea     WTAB,%a0
        move.l  0(%a0,%d0.w),%d0            | measured
        bne.s   tm_ret
        move.w  %d2,%d1
        add.w   %d1,%d1
        lea     test_est,%a0
        move.w  0(%a0,%d1.w),%d1            | quarter passes
        move.l  UNIT,%d0
        bsr     mul32
        cmpi.w  #FADE_T,%d2
        bne.s   tm_ret
        move.l  %d0,-(%sp)                  | plus the two bit fade waits
        move.l  TM_PS,%d0
        bne.s   tm_f
        moveq   #32,%d0                     | no timer: one_sec adds 32
tm_f:   move.w  #2*FADE_SECS,%d1
        bsr     mul32
        add.l   (%sp)+,%d0
tm_ret: tst.l   %d0
        bne.s   tm_ok
        moveq   #1,%d0
tm_ok:  movem.l (%sp)+,%d1-%d2/%a0
        rts

| rough run time of each test in quarter passes over all tested RAM, used until
| the test has been timed; UNIT (measured at start-up) turns them into time
test_est:
        .word   1, 12, 24, 96, 24, 160, 24, 336, 16, 26

| ---- after errors: the failed addresses on the LEDs in turn, a phase a second:
| bits 7-0, 15-8, 23-16, dark (preserves regs; no-op before the first error) ----
led_tick:
        tst.b   FAILN
        beq     lt_ret
        movem.l %d0-%d1/%a0,-(%sp)
        move.l  CLOCK,%d0
        sub.l   PH_START,%d0                | time in this phase
        move.l  TM_PS,%d1
        bne.s   lt_cmp
        move.l  #NOTM_CALLS,%d1
lt_cmp: cmp.l   %d0,%d1
        bhi.s   lt_show                     | phase not over yet
        move.l  CLOCK,PH_START
        addq.b  #1,FL_PH
        cmpi.b  #4,FL_PH
        bcs.s   lt_show
        clr.b   FL_PH                       | next address
        addq.b  #1,FL_IDX
        move.b  FL_IDX,%d0
        cmp.b   FAILN,%d0
        bcs.s   lt_show
        clr.b   FL_IDX
lt_show:
        moveq   #0,%d0
        move.b  FL_IDX,%d0
        lsl.w   #2,%d0
        lea     FAILTAB,%a0
        move.l  0(%a0,%d0.w),%d0
        moveq   #0,%d1
        move.b  FL_PH,%d1
        cmpi.b  #3,%d1
        beq.s   lt_dark
        lsl.b   #3,%d1
        lsr.l   %d1,%d0
        move.b  %d0,%d1
        bra.s   lt_set
lt_dark:
        moveq   #0,%d1
lt_set: bsr     led_set
        movem.l (%sp)+,%d0-%d1/%a0
lt_ret: rts

| ---- D0 = timer counts since the last call (1 per call without a timer) ----
tm_delta:
        tst.l   TM_PS
        bne.s   td_tm
        moveq   #1,%d0
        rts
td_tm:  move.l  %d1,-(%sp)
        bsr.s   tm_read
        move.w  TM_LAST,%d1
        move.w  %d0,TM_LAST
        sub.w   %d0,%d1                     | it counts down; mod 65536
        moveq   #0,%d0
        move.w  %d1,%d0
        move.l  (%sp)+,%d1
        rts

| ---- D0.w = timer 3 count ----
tm_read:
        moveq   #0,%d0
        move.b  PTM_T3M,%d0
        lsl.w   #8,%d0
        move.b  PTM_T3L,%d0
        rts

| ---- start a fresh LED phase from now (preserves regs) ----
tm_sync:
        move.l  CLOCK,PH_START
        rts

| ---- add the time since the last call to CLOCK (preserves regs) ----
clk_upd:
        move.l  %d0,-(%sp)
        bsr     tm_delta
        add.l   %d0,CLOCK
        move.l  (%sp)+,%d0
        rts

| ---- timer 3 free-running at clock / 8, no interrupt; TM_PS = counts per
| second, measured against the delay loop; left 0 if the timer is missing or
| doesn't count ----
tm_init:
        movem.l %d0-%d2/%a0,-(%sp)
        lea     PTM_CR2,%a0
        bsr     badaddr
        tst.l   %d0
        bne.s   ti_ret
        clr.b   PTM_CR2                     | CR2: select CR3; timer 2 idle
        move.b  #0x03,PTM_CR13              | CR3: internal clock / 8, 16-bit, continuous, no IRQ
        move.b  #0x01,PTM_CR2               | CR2: select CR1
        clr.b   PTM_CR13                    | CR1: timers out of preset; timer 1 idle
        move.b  #0xFF,PTM_T3M               | latch 0xFFFF, which also starts timer 3
        move.b  #0xFF,PTM_T3L
        bsr.s   tm_read
        move.w  %d0,%d2
        move.l  #ONE_SEC/32,%d0             | 1/32 s, the same loop as one_sec
        bsr     delay
        bsr.s   tm_read
        sub.w   %d0,%d2
        cmpi.w  #4,%d2
        bcs.s   ti_ret                      | not counting: LED phases by poll count
        moveq   #0,%d0
        move.w  %d2,%d0
        lsl.l   #5,%d0
        move.l  %d0,TM_PS
        bsr     tm_read
        move.w  %d0,TM_LAST                 | CLOCK counts from here
ti_ret: movem.l (%sp)+,%d0-%d2/%a0
        rts

do_reboot:                                  | restart through the reset vector, like power-on
        move.w  #0x2700,%sr
        tst.l   SER_BASE                    | serial: start a fresh line
        beq.s   rb_scr
        moveq   #13,%d0
        bsr     ser_putc
        moveq   #10,%d0
        bsr     ser_putc
rb_scr: lea     s_rebt,%a0
        tst.b   PRINT_FLAG                  | stopped inside the print routine:
        beq.s   rb_say                      | don't re-enter it, serial only
        bsr     say_ser
        bra.s   rb_wt
rb_say: bsr     say_ser
        lea     BUF,%a1                     | screen: over the progress bar
        bsr     cpystr
        lea     BUF,%a0
        moveq   #1,%d0
        bsr     stat_pad
rb_wt:  move.l  #0x40000,%d0
        bsr     delay
        moveq   #0,%d0
        movec   %d0,%vbr                    | back to the vectors at address 0
        reset
        suba.l  %a0,%a0
        movea.l (%a0),%sp                   | initial SP
        movea.l 4(%a0),%a0                  | initial PC
        jmp     (%a0)

| ================= output helpers =================

| print A0 on the next start-up line (screen + serial), preserves regs
sayl:
        move.l  %d0,-(%sp)
        moveq   #0,%d0
        move.b  NEXTL,%d0
        bsr     say
        addq.b  #1,NEXTL
        move.l  (%sp)+,%d0
        rts

| print to screen line D0 and to serial
say:    bsr     con_print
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

| ---- pad the line built from A0 to A1, then stat_print it (pad changes A1/A2) ----
stat_pad:
        bsr     pad
| ---- A0 on screen line STAT_L + D0.w (preserves regs) ----
stat_print:
        movem.l %d0-%d1,-(%sp)
        moveq   #0,%d1
        move.b  STAT_L,%d1
        add.w   %d1,%d0
        bsr.s   con_print
        movem.l (%sp)+,%d0-%d1
        rts

| screen print: D0 = line, A0 = string (saves all regs)
con_print:
        movem.l %d0-%d7/%a0-%a6,-(%sp)
        move.b  #1,PRINT_FLAG
        jsr     SYS_PRINT
        clr.b   PRINT_FLAG
        movem.l (%sp)+,%d0-%d7/%a0-%a6
        rts

delay:                                      | busy loop, D0 = count (~1.8 us each)
        subq.l  #1,%d0
        bne.s   delay
        rts

cpystr:                                     | copy (A0) -> (A1), A1 left at the NUL
        move.b  (%a0)+,(%a1)+
        bne.s   cpystr
        subq.l  #1,%a1
        rts

| D0 unsigned -> decimal at (A1)+ (uses D0)
dec32:
        movem.l %d1-%d3,-(%sp)
        moveq   #0,%d3                      | digits pushed
d32_l:  move.l  %d0,%d1                     | divide D0 by 10 in two 16-bit steps
        clr.w   %d1
        swap    %d1                         | high word
        divu.w  #10,%d1                     | D1 = rem_hi : q_hi
        move.l  %d1,%d2
        move.w  %d0,%d1                     | rem_hi : low word
        divu.w  #10,%d1                     | D1 = digit : q_lo
        swap    %d2                         | D2 = q_hi : rem_hi
        move.w  %d1,%d2                     | D2 = q_hi : q_lo
        swap    %d1
        move.w  %d1,-(%sp)                  | digit
        addq.w  #1,%d3
        move.l  %d2,%d0
        bne.s   d32_l
d32_p:  move.w  (%sp)+,%d0
        addi.b  #0x30,%d0
        move.b  %d0,(%a1)+
        subq.w  #1,%d3
        bne.s   d32_p
        movem.l (%sp)+,%d1-%d3
        rts

hex32:                                      | D0 -> 8 hex chars at (A1)+ (uses D1/D2)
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

hex8:                                       | D0.b -> 2 hex chars at (A1)+ (uses D1/D2)
        ror.l   #8,%d0                      | the byte to the top
        moveq   #1,%d2
        bra.s   hx_lp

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

| ---- fault-safe reads: A0 = address -> D0 = 0 ok / 1 fault ----
badaddr:                                    | byte; value in D1.b
        move.l  %sp,PROBE_SP
        move.b  (%a0),%d1
        clr.l   PROBE_SP
        moveq   #0,%d0
        rts

| ================= exceptions =================
| 68010 frame: SR @0, PC @2, fault address @10 for bus/address errors

| level 7 NMI: the keyboard Reset key reboots; the controller's handshake
| timer and anything else is acknowledged and ignored
exc_nmi:
        movem.l %d0-%d1/%a0,-(%sp)
        btst    #3,SYSFLAG                  | no keyboard: not ours
        bne.s   nm_ret
        btst    #2,INT_HPIBST               | did the keyboard raise it?
        beq.s   nm_ret
        movea.l KBD_ST,%a0
        btst    #2,(%a0)                    | set = handshake timer, not Reset
        bne.s   nm_fhs
        moveq   #KBD_MASKALL,%d1
        bsr     kbd_cmd
        move.l  #KBD_CLRRST,%d1             | clear Reset, twice to be sure
        bsr     kbd_cmd
        bsr     kbd_cmd
        bra     do_reboot
nm_fhs: move.b  #KBD_CLRRST,(%a0)
        move.l  #100000,%d0
nm_w:   btst    #2,INT_HPIBST               | wait for the NMI to go away
        beq.s   nm_ret
        subq.l  #1,%d0
        bne.s   nm_w
nm_ret: movem.l (%sp)+,%d0-%d1/%a0
        rte

| serial receive interrupt: move every waiting character into the ring
ser_isr:
        movem.l %d0-%d1/%a0-%a1,-(%sp)
        movea.l SER_BASE,%a0
        btst    #0,0x1B(%a0)                | LSR: data ready?
        bne.s   si_dat
        addq.l  #1,SPURIOUS                 | someone else at this level: if it keeps
        cmpi.l  #10000,SPURIOUS             | on, give up and poll instead
        bcs.s   si_ret
        clr.b   3(%a0)                      | card interrupts off
        move.w  #0x2700,SR_RUN
        ori.w   #0x0700,16(%sp)             | return with interrupts masked
        bra.s   si_ret
si_dat: clr.l   SPURIOUS                    | only a run of strays counts
si_lp:  move.b  0x11(%a0),%d1
        moveq   #0,%d0
        move.b  RX_HEAD,%d0
        lea     RXBUF,%a1
        move.b  %d1,0(%a1,%d0.w)
        addq.b  #1,%d0
        andi.b  #RXMASK,%d0
        cmp.b   RX_TAIL,%d0
        beq.s   si_nx                       | ring full: drop it
        move.b  %d0,RX_HEAD
si_nx:  btst    #0,0x1B(%a0)
        bne.s   si_lp
si_ret: movem.l (%sp)+,%d0-%d1/%a0-%a1
        rte

exc_bus:
        move.l  PROBE_SP,%d0
        beq.s   eb_real
        movea.l %d0,%sp                     | probe fault: unwind to probe's caller
        clr.l   PROBE_SP
        moveq   #1,%d0
        rts
eb_real:
        lea     s_ebus,%a0
        bra.s   exc_fa
exc_addr:
        lea     s_eaddr,%a0
exc_fa: move.l  10(%sp),%d6                 | only these two have a fault address
        moveq   #1,%d7
        bra.s   exc_pc
stk_bad:
        lea     s_estk,%a0
        moveq   #-1,%d7
        bra.s   exc_msg
exc_ill:
        lea     s_eill,%a0
        bra.s   exc_common
exc_other:
        lea     s_eoth,%a0
exc_common:
        moveq   #0,%d7                      | D7: 1 = fault address, -1 = no PC either
exc_pc: move.l  2(%sp),%d5
exc_msg:                                    | A0 = name, D5 = PC, D6 = address, D7 as above
        movea.l %a0,%a3
        tst.b   PRINT_FLAG                  | fault inside the print routine: don't recurse
        bne.s   ex_blink
        lea     BUF,%a1
        lea     s_exc,%a0
        bsr     cpystr
        movea.l %a3,%a0
        bsr     cpystr
        tst.b   %d7
        bmi.s   ex_end
        lea     s_pc,%a0
        bsr     cpystr
        move.l  %d5,%d0
        bsr     hex32
        tst.b   %d7
        beq.s   ex_end
        lea     s_fa,%a0
        bsr     cpystr
        move.l  %d6,%d0
        bsr     hex32
ex_end: clr.b   (%a1)
        lea     BUF,%a0
        moveq   #0,%d0
        move.b  ERR_OFF,%d0
        addq.w  #1,%d0                      | exception line: under the errors
        bsr     stat_print
        bsr     say_ser
ex_blink:
        moveq   #-1,%d1
        bsr     led_set
        move.l  #0x30000,%d0
        bsr     delay
        moveq   #0,%d1
        bsr     led_set
        move.l  #0x30000,%d0
        bsr     delay
        bsr     poll_keys                   | serial space still reboots
        bra.s   ex_blink

| ================= strings =================
s_estk:   .asciz "stack overflow"
s_banner: .asciz "HP 9000/310 Memory Test - F: full test, Reset: reboot"
s_bnrser: .asciz "HP 9000/310 Memory Test - F: full test, Space: reboot"
s_cpu:    .asciz "CPU: MC680"
s_none:   .asciz "none"
s_disp:   .asciz "Display: "
s_col80:  .asciz "80 columns"
s_col50:  .asciz "50 columns"
s_hires:  .asciz ", high-resolution CRT"
s_sc:     .asciz "I/O: "
s_sccont: .asciz "     "
s_ihpib:  .asciz "7 HP-IB"
s_id:     .asciz "ID "
s_ser:    .asciz "Serial: "
s_serfmt: .asciz "9600 8N1"
s_mem:    .asciz "Memory: "
s_kb:     .asciz " KB at "
s_test:   .asciz ", testing "
s_prog:   .asciz "Program: "
s_prog2:  .asciz " ("
s_prog3:  .asciz " bytes)"
s_bcyc:   .asciz "Cycle "
s_btst:   .asciz "Test  "
s_quick:  .asciz "Quick test  "
s_full:   .asciz "Full test  "
s_cyc:    .asciz "Cycle "
s_tst:    .asciz "  Test "
s_wait:   .asciz "  wait "
s_secs:   .asciz " s"
s_noerr:  .asciz "No errors"
s_errs:   .asciz "Errors: "
s_last:   .asciz "  Last: test "
s_at:     .asciz " at "
s_exp:    .asciz " expected "
s_got:    .asciz " got "
s_rebt:   .asciz "Rebooting"
s_exc:    .asciz "Exception: "
s_ebus:   .asciz "bus error"
s_eaddr:  .asciz "address error"
s_eill:   .asciz "illegal instruction"
s_eoth:   .asciz "other"
s_pc:     .asciz "  PC "
s_fa:     .asciz "  address "

n_t0:     .asciz "Address test, walking ones"
n_t1:     .asciz "Address test, own address"
n_t2:     .asciz "Moving inversions, ones & zeros"
n_t3:     .asciz "Moving inversions, 8-bit pattern"
n_t4:     .asciz "Moving inversions, random pattern"
n_t5:     .asciz "Block move, 64 moves"
n_t6:     .asciz "Random number sequence"
n_t7:     .asciz "Modulo 20, random pattern"
n_t8:     .asciz "Bit fade test, 2 patterns"
n_t9:     .asciz "Hammer test"

| DIO card IDs and names (ID byte, name; 0 ends the table)
cardtab:
        .byte   1
        .asciz  "HP98624"                   | HP-IB
        .byte   2
        .asciz  "HP98626"                   | serial
        .byte   0x42
        .asciz  "HP98644"                   | low-cost serial
        .byte   3
        .asciz  "HP98622"                   | GPIO
        .byte   4
        .asciz  "HP98623"                   | BCD
        .byte   5
        .asciz  "HP98642"                   | MUX
        .byte   8
        .asciz  "HP98625"                   | disc HP-IB
        .byte   18
        .asciz  "HP98640"                   | ADC
        .byte   20
        .asciz  "HP98628"                   | datacom
        .byte   0x15
        .asciz  "HP98643"                   | LAN
        .byte   22
        .asciz  "HP98695"                   | 3270 emulator
        .byte   27
        .asciz  "HP98253"                   | EPROM programmer
        .byte   28
        .asciz  "HP98627"                   | color graphics
        .byte   29
        .asciz  "HP98633"                   | multiprogrammer
        .byte   30
        .asciz  "HP98259"                   | bubble memory
        .byte   0
        .balign 2

| variables and stack follow the code (see VARS); nothing is loaded there
        .balign 16
code_end:
