| HP 9000/310 memory test.  Booted over the network by rbootd.  The boot ROM
| loads the image at 0xFFF80000; it is linked to run just below 0xFFFFF000 (the
| Makefile works out where from its size) and copies itself there first, so the
| RAM tested is one range from the lowest free RAM up to the program.
|
| Tests:
|   1  Address test, walking ones      each address bit flipped alone, others checked
|   2  Address test, own address       every long holds its address, then its complement
|   3  Moving inversions, ones&zeros   fill, check+invert upwards, check+restore downwards
|   4  Moving inversions, 8-bit        same with 0x01010101 << 0..7
|   5  Moving inversions, random       same with two random patterns
|   6  Block move, 64 moves            patterned half copied back and forth 64 times
|   7  Random number sequence          random fill, check+complement, check
|   8  Hammer test                     pairs of addresses 32 KB apart read repeatedly
|
| Quick mode (the default) runs tests 1 and 2 only.  F on the keyboard or the
| serial line switches to full mode: the test running carries on, and the
| cycle then goes on to the other tests.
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
        .equ    F_HEIGHT,    0x52           | in the variable block: display lines (word)
        .equ    KBD_ST_OFF,  162            | in the variable block: keyboard status address
        .equ    KBD_DT_OFF,  166            | in the variable block: keyboard data address
        .equ    LED_ADDR,    0x0001FFFF
        .equ    HIL_BASE,    0x00428000     | keyboard: data @+1, status/command @+3
        .equ    KBD_ENABLE,  0x5C           | 8041 cmd: unmask keyboard, knob and Reset
        .equ    KBD_MASKALL, 0x5F           | 8041 cmd: mask all keyboard interrupts
        .equ    KBD_CLRRST,  0xB2           | 8041 cmd: clear Reset (stops its NMI)
        .equ    INT_HPIBST,  0x00478005     | bit 2 = keyboard raised the NMI
        .equ    DIO_BASE,    0x00600000     | select code n at DIO_BASE + n * 0x10000
        .equ    RTC_BASE,    0x00420000     | clock's 8042: data +1, status/command +3
        .equ    RTC_WAIT,    30000          | 8042 polls before giving up (~100 ms)
        .equ    PTM_CR13,    0x005F8001     | 6840 timer: CR3, or CR1 if CR2 bit 0 is set
        .equ    PTM_CR2,     0x005F8003     | CR2 (write), status (read)
        .equ    PTM_T3M,     0x005F800D     | timer 3 count MSB; reading it latches the LSB
        .equ    PTM_T3L,     0x005F800F     | timer 3 count LSB

| ---- memory layout ----
| (the Makefile links the program to end just below RAMTOP, 0xFFFFF000: system variables above)
        .equ    IMG_BASE,    _start         | where the program runs (link address)
        .equ    STACK_SIZE,  0x200
        .equ    STACK_BOT,   code_end+VARS_SIZE
        .equ    STACK_TOP,   code_end+VARS_SIZE+STACK_SIZE
        .equ    STK_WARN,    STACK_SIZE*3/4 | stack use that gets a warning
        .equ    STK_MAGIC,   0x5AC3A53C     | fills the stack; the 16 bytes at STACK_BOT are checked per test
        .equ    IMG_END,     code_end+VARS_SIZE+STACK_SIZE | code, variables, stack: not tested
        .equ    FALLBACK_LOW,0xFFE00000     | used if the lowest-free-RAM value looks invalid

| ---- tuning ----
        .equ    L0,          0              | first screen line used
        .equ    CHUNK,       1024           | loop iterations between input polls
        .equ    ONE_SEC,     555000         | delay loop count for ~1 s at 10 MHz
        .equ    HAM_DIST,    0x8000         | hammer: distance between the two addresses
        .equ    HAM_COUNT,   10000          | hammer: reads of each pair
        .equ    QUICK_N,     2              | tests run in quick mode
        .equ    KEY_F,       0x73           | keyboard keycode of the F key
        .equ    MAXFAIL,     16             | failed addresses kept for the LEDs
        .equ    NOTM_CALLS,  150            | LED polls per second if there is no timer
        .equ    ELOG_N,      16             | errors kept for the screen (a power of 2)
        .equ    BB_SHIFT,    20             | bad-bit blocks of 1 MB (2^20): one RAM module
        .equ    BB_N,        8              | blocks: 8 MB
        .equ    RAM_MIN,     0xFF880000     | lowest RAM address (7.5 MB below the top)
        .equ    RAM_STEP,    0x40000        | smallest RAM card: 256 KB
        .equ    PAR_REG,     0x005B0001     | RAM parity control: 1 checks, 0 stops and clears;
                                            | reads bus-error unless a parity error is pending

| ---- variables (inside the image, never tested; code must stay below VARS) ----
        .equ    VARS,        code_end       | right after the code
        .equ    VARS_SIZE,   0x248+ELOG_N*12
        .equ    PROBE_SP,    VARS+0x00      | long: SP to unwind to if a probe faults
        .equ    SEG_S,       VARS+0x04      | long: start of the range being tested
        .equ    SEG_E,       VARS+0x08      | long: its end
        .equ    LED_OK,      VARS+0x0C      | byte
        .equ    PRINT_FLAG,  VARS+0x0D      | byte: inside the system print routine
        .equ    FULL,        VARS+0x0E      | byte: 1 = full mode
        .equ    TESTNO,      VARS+0x0F      | byte: current test number
        .equ    SER_BASE,    VARS+0x10      | long: serial card (0 = none)
        .equ    CYCLE,       VARS+0x14      | long: completed cycles
        .equ    ERRCNT,      VARS+0x18      | long
        .equ    RPTR,        VARS+0x1C      | long: next entry in RANGES
        .equ    CRC_BAD,     VARS+0x20      | long: the last CRC mismatch reported
        .equ    PAR_OK,      VARS+0x24      | byte: parity is being checked
        .equ    EL_LINE,     VARS+0x25      | byte: first error line when last drawn; -1 redraw
        .equ    CLK_MSG,     VARS+0x26      | word: why there's no clock (a string, sign-extended)
        .equ    KBD_ST,      VARS+0x28      | long: keyboard status register address
        .equ    KBD_DT,      VARS+0x2C      | long: keyboard data register address
        .equ    STAT_L,      VARS+0x30      | byte: first status line
        .equ    NEXTL,       VARS+0x31      | byte: next free line during start-up
        .equ    RANGE,       VARS+0x32      | byte: range being tested, 0 or 1
        .equ    LED_SHIFT,   VARS+0x33      | byte: LED value = (address - LED_BASE) >> this
        .equ    TNAME,       VARS+0x34      | long: current test name
        .equ    STEP,        VARS+0x38      | word: current step of the test
        .equ    STEPS,       VARS+0x3A      | word: steps in the test
        .equ    SER_LAST,    VARS+0x3C      | long: test/step last sent to serial
        .equ    ERR_SHOWN,   VARS+0x40      | long: error count last sent to serial
        .equ    PAT,         VARS+0x44      | long: pattern parameter
        .equ    SEED,        VARS+0x48      | long: random seed parameter
        .equ    RSTATE,      VARS+0x4C      | long: random generator state
        .equ    TPTR,        VARS+0x50      | long: next test table entry
        .equ    LOOPI,       VARS+0x54      | long: test step loop counter
        .equ    BM_LEN,      VARS+0x58      | long: block move half length
        .equ    LED_BASE,    VARS+0x5C      | long
        .equ    SR_RUN,      VARS+0x60      | word: SR while testing (lets the serial interrupt in)
        .equ    RX_HEAD,     VARS+0x62      | byte: serial receive ring, written by ser_isr
        .equ    RX_TAIL,     VARS+0x63      | byte: read by poll_keys
        .equ    SPURIOUS,    VARS+0x64      | long: interrupts in a row the serial card didn't raise
        .equ    RXBUF,       VARS+0x68      | 16 bytes
        .equ    RXMASK,      15
        .equ    TM_LAST,     VARS+0x78      | word: timer count when CLOCK was last updated
        .equ    FL_PH,       VARS+0x7A      | byte: LED phase 0..2 = address byte, 3 = dark
        .equ    FL_IDX,      VARS+0x7B      | byte: failed address being shown
        .equ    PH_START,    VARS+0x7C      | long: CLOCK when the LED phase started
        .equ    TM_PS,       VARS+0x80      | long: CLOCK counts per second (NOTM_CALLS = no timer)
        .equ    FAILN,       VARS+0x84      | byte: entries in FAILTAB
        .equ    ERR_DIRTY,   VARS+0x85      | byte: errors line out of date
        .equ    BB_DIRTY,    VARS+0x86      | byte: BBTAB gained bits since serial last got it
        .equ    CLK_OK,      VARS+0x87      | byte: CLK_TM holds a valid time
        .equ    SCRW,        VARS+0x88      | word: usable screen columns (width - 1)
        .equ    CLK_ST,      VARS+0x8A      | byte: clock answered, keep reading it
        .equ    CLK_L,       VARS+0x8B      | byte: screen line of the clock (the last)
        .equ    SVB,         VARS+0x8C      | long: system variable block (0 = pointer not valid)
        .equ    CLOCK,       VARS+0x90      | long: timer counts since start-up (polls without a timer)
        .equ    ERR_T0,      VARS+0x94      | long: CLOCK when the errors were last shown
        .equ    BB_BASE,     VARS+0x98      | long: first block of BBTAB (lowest tested, 1 MB aligned)
        .equ    FAILTAB,     VARS+0x9C      | MAXFAIL longs: distinct failed addresses
        .equ    BBTAB,       VARS+0xDC      | BB_N longs: failing bits ever seen, per 1 MB module
        .equ    BUF,         VARS+0x0FC     | 128-byte text buffer
        .equ    BUF2,        VARS+0x17C     | 128-byte text buffer
        .equ    CLK_T0,      VARS+0x1FC     | long: CLOCK when the clock line was last drawn
        .equ    CLK_TM,      VARS+0x200     | 19 bytes: "YYYY-MM-DD HH:MM:SS" for serial lines
        .equ    RANGES,      VARS+0x214     | ranges tested, start and end longs:
        .equ    LO_S,        VARS+0x214     | below the ROM's variables, which it moves
        .equ    LO_E,        VARS+0x218     | above RAM that fails its test (empty if none)
        .equ    HI_S,        VARS+0x21C     | lowest free RAM ..
        .equ    HI_E,        VARS+0x220     | .. the program
        .equ    PBTAB,       VARS+0x224     | BB_N bytes: nonzero once a board has had a parity error
        .equ    EL_DRAWN,    VARS+0x22C     | long: ERRCNT when the error lines were drawn
        .equ    EL_T0,       VARS+0x230     | long: CLOCK then
        .equ    BB_NEXT,     VARS+0x234     | byte: line after the board lines as last drawn
        .equ    PROG_L,      VARS+0x235     | byte: screen line of the Program line
        .equ    STOPPED,     VARS+0x236     | byte: stopped by an exception (F ignored)
        .equ    STK_WARNED,  VARS+0x237     | byte: the stack warning went to serial
        .equ    RUN_CRC,     VARS+0x238     | long: CRC of boot_end..img_crc after start-up
        .equ    TEST_SP,     VARS+0x23C     | long: SP while a test runs (0 = none)
        .equ    TS_VAL,      VARS+0x240     | long: serial "t NNNN": the number so far
        .equ    TS_ST,       VARS+0x244     | byte: its state: 0 none, 1 after t, 2 after
                                            | the space, 3 in the digits
        .equ    ELOG,        VARS+0x248     | ELOG_N x (address, expected, read): the latest
                                            | errors, error n in entry (n-1) mod ELOG_N

        .macro  LEDW reg                    | logical value in \reg (1 = lit), destroys \reg
        not.b   \reg                        | the LED register is active low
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
        .macro  CHECK r=note_err
        move.l  (%a0),%d2
        cmp.l   %d1,%d2
        beq.s   8f
        bsr     \r
8:
        .endm

| Address test offsets: 0 -> 4 -> 8 -> 16 ...
        .macro  NEXTOFF r
        tst.l   \r
        bne.s   7f
        moveq   #2,\r
7:      add.l   \r,\r
        .endm

| ==== start-up: everything from here to boot_end runs once.  The ROM jumps to
| the start of the image (init); after start-up the tests cover this code too,
| so nothing here may be used once restart is reached ====
_start:
init:
        move.w  #0x2700,%sr
        | Copy the code from where the ROM loaded it to where it is linked, then
        | continue there.  Until the jump only PC-relative and immediate
        | addresses may be used (the assembler makes most references to our
        | own labels PC-relative).
        lea     _start(%pc),%a0             | where we are
        movea.w #_start,%a1                 | where we belong
        cmpa.l  %a0,%a1
        beq.s   i_home
        move.w  #(code_end-_start)/4-1,%d0
i_cp:   move.l  (%a0)+,(%a1)+
        dbra    %d0,i_cp
        movea.w #i_home,%a0
        jmp     (%a0)
i_home: lea     STACK_TOP,%sp
        lea     VARS,%a0                    | clear variables and buffers
        move.w  #VARS_SIZE/4-1,%d0
i_clr:  clr.l   (%a0)+
        dbra    %d0,i_clr
        move.w  #STACK_SIZE/4-1,%d0         | A0 = STACK_BOT: fill the stack, so
i_stk:  move.l  #STK_MAGIC,(%a0)+           | the floor shows an overflow and the
                                            | rest how deep it has been
        dbra    %d0,i_stk
        lea     (_start).w,%a0              | read back our own copy: its CRC
        move.l  #img_crc-_start,%d1         | against the one the Makefile put
        bsr     crc32                       | at img_crc (before anything here
        move.l  %d0,(crc_got).w             | is patched)
        move.b  #L0+12,(STAT_L).w           | until the real layout is known
        move.b  #L0+1,(NEXTL).w
        move.l  #0x2545F491,(RSTATE).w
        move.w  #0x2700,(SR_RUN).w          | polled serial until an interrupt is set up
        move.l  SYS_VARS,%d0                | system variable block, if the pointer is sane
        cmp.l   #0xFF800000,%d0
        bcs.s   sv_bad
        cmp.l   #IMG_BASE,%d0
        bcs.s   sv_ok
sv_bad: moveq   #0,%d0
sv_ok:  move.l  %d0,(SVB).w
        moveq   #24,%d1                     | clock on the last line: the ROM's
        tst.l   %d0                         | display height, if it looks sane
        beq.s   cl_set
        movea.l %d0,%a0
        move.w  F_HEIGHT(%a0),%d0
        cmpi.w  #12,%d0
        bcs.s   cl_set
        cmpi.w  #64,%d0
        bhi.s   cl_set
        move.w  %d0,%d1
cl_set: subq.b  #1,%d1
        move.b  %d1,(CLK_L).w
        move.w  #49,(SCRW).w                | screen width - 1 (a spare last column)
        btst    #0,SYSFLAG
        beq.s   sw_ok
        move.w  #79,(SCRW).w
sw_ok:  moveq   #-1,%d0
        move.l  %d0,(SER_LAST).w
        lea     BUF,%a1                     | banner, and the commit flush right
        lea     s_banner,%a0                | if a space between them fits
        bsr     cpystr
        lea     (BUF+1-(s_vend-s_ver)).w,%a2
        adda.w  SCRW,%a2
        cmpa.l  %a2,%a1
        bcc.s   bn_pr
bn_sp:  move.b  #0x20,(%a1)+
        cmpa.l  %a2,%a1
        bcs.s   bn_sp
        lea     s_ver,%a0
        bsr     cpystr
bn_pr:
        lea     BUF,%a0
        bsr     cut                         | (50 columns: the banner is longer)
        moveq   #L0,%d0
        bsr     con_print
        move.l  #vectors,%d0
        movec   %d0,%vbr                    | from here our handlers report faults

        bsr     probe_led
        bsr     tm_init
        bsr     find_serial                 | sets SER_BASE, inits UART
        bsr     find_kbd                    | sets KBD_ST / KBD_DT
        st      (CLK_ST).w
        bsr     clk_show                    | clock line, and the time for serial
        tst.b   (CLK_ST).w                  | answers but isn't set: start it
        beq.s   i_clk                       | at 1970-01-01 00:00:00
        tst.b   (CLK_OK).w
        bne.s   i_clk
        lea     ck_epoch,%a0
        bsr     rtc_write
        bsr     clk_show
i_clk:
        lea     s_bkey,%a0                  | banner to serial too, now it is set up;
        move.l  #0x53706163,(%a0)+          | there a space reboots: "Reset" -> "Space"
        move.b  #0x65,(%a0)                 | (the strings are in RAM, like the code)
        lea     s_banner,%a0
        bsr     say_ser
        lea     s_ver,%a0                   | the commit on its own line
        bsr     say_ser
        bsr     hw_info

        | ---- RAM tested: lowest free RAM .. the program ----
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
lr_ok:  move.l  %d0,(HI_S).w
        move.l  #boot_end,(HI_E).w          | start-up code is tested too

        | ---- the ROM's variables sit at the bottom of the RAM it accepted; if its
        | RAM test failed, it moved them above the failure, leaving the RAM below
        | out.  Find the real bottom: probe down in RAM_STEP blocks ----
        move.l  SVB,%d2
        bne.s   lo_sv
        move.l  %d0,(LO_S).w                | pointer not valid: no lower range
        move.l  %d0,(LO_E).w                | (where the ROM's variables are is
        bra.s   lo_end                      | unknown)
lo_sv:  andi.w  #0xFFFC,%d2                 | a whole number of longs below them
        move.l  %d2,(LO_S).w
        move.l  %d2,(LO_E).w
        andi.l  #-RAM_STEP,%d2
lo_dn:  cmp.l   #RAM_MIN,%d2
        bcs.s   lo_end
        movea.l %d2,%a0
        bsr     badaddr                     | (reads into D1)
        tst.l   %d0
        bne.s   lo_end                      | bus error: no RAM here
        move.l  %d2,(LO_S).w
        sub.l   #RAM_STEP,%d2
        bra.s   lo_dn
lo_end: move.l  LO_S,%d0
        andi.l  #-1<<BB_SHIFT,%d0
        move.l  %d0,(BB_BASE).w

        | ---- parity: clear what the ROM left pending, then check.  After the
        | probes: RAM nothing has written since power-on may have bad parity ----
        lea     PAR_REG,%a0
        moveq   #0,%d1
        bsr     badwrite
        tst.l   %d0
        bne.s   pa_no                       | no parity control
        moveq   #1,%d1
        bsr     badwrite
        st      (PAR_OK).w
pa_no:

        | ---- total memory: from the real bottom ----
        move.l  LO_S,%d0
        move.l  %d0,%d5                     | RAM base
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
        move.l  LO_S,%d0                    | "LO_S-(LO_E-1), " if any
        cmp.l   LO_E,%d0
        beq.s   mm_hi
        bsr     hex32
        move.b  #0x2D,(%a1)+
        move.l  LO_E,%d0
        subq.l  #1,%d0
        bsr     hex32
        move.b  #0x2C,(%a1)+
        move.b  #0x20,(%a1)+
mm_hi:  move.l  HI_S,%d0
        bsr     hex32
        move.b  #0x2D,(%a1)+
        move.l  #boot_end-1,%d0
        bsr     hex32
        clr.b   (%a1)
        lea     BUF,%a0
        bsr     sayl
        move.l  LO_S,%d0                    | say why there are two ranges
        cmp.l   LO_E,%d0
        beq.s   mm_end
        lea     BUF,%a1
        lea     s_rom1,%a0
        bsr     cpystr
        bsr     hex32
        move.b  #0x2D,(%a1)+
        move.l  LO_E,%d0
        subq.l  #1,%d0
        bsr     hex32
        lea     s_rom2,%a0
        bsr     cpystr
        lea     BUF,%a0
        bsr     sayl
mm_end:
        | ---- parity: in each megabyte tested, one word written with bad parity
        | forced (PAR_REG = 2) must raise the NMI when read back with checking on
        | again; the handler then marks A0's board in PBTAB.  No NMI: that
        | megabyte has no parity, or its checking doesn't work ----
        tst.b   (PAR_OK).w
        beq.w   pt_end
        moveq   #0,%d5                      | megabytes with no NMI, a bit each
        moveq   #0,%d6                      | megabytes tried
        moveq   #0,%d7                      | block
pt_blk: move.l  %d7,%d3
        moveq   #BB_SHIFT,%d0
        lsl.l   %d0,%d3
        add.l   BB_BASE,%d3                 | its start
        lea     RANGES,%a3
pt_rng: move.l  (%a3)+,%d0
        move.l  (%a3)+,%d1
        cmp.l   %d3,%d0
        bcc.s   pt_in
        move.l  %d3,%d0                     | the lowest tested address in it
pt_in:  cmp.l   %d1,%d0
        bcc.s   pt_rn                       | none in this range
        move.l  %d0,%d2
        sub.l   %d3,%d2
        cmpi.l  #1<<BB_SHIFT,%d2
        bcs.s   pt_try
pt_rn:  cmpa.w  #RANGES+16,%a3
        bcs.s   pt_rng
        bra.s   pt_nx                       | not tested: skip it
pt_try: movea.l %d0,%a0
        lea     PAR_REG,%a2
        move.w  (%a0),%d4                   | (put back afterwards)
        move.b  #2,(%a2)                    | writes get bad parity
        move.w  %d4,(%a0)
        move.b  #1,(%a2)                    | checking again
        tst.w   (%a0)                       | the NMI comes here
        nop
        move.w  %d4,(%a0)                   | good parity back
        addq.w  #1,%d6
        lea     PBTAB,%a2
        tst.b   0(%a2,%d7.w)
        bne.s   pt_nx
        bset    %d7,%d5
pt_nx:  addq.w  #1,%d7
        cmpi.w  #BB_N,%d7
        bcs.s   pt_blk
        clr.l   (PBTAB).w                   | not errors: forget them
        clr.l   (PBTAB+4).w
        clr.b   (BB_DIRTY).w
        clr.b   (ERR_DIRTY).w
        lea     BUF,%a1
        lea     s_par,%a0
        bsr     cpystr
        tst.l   %d5
        bne.s   pt_bad
        lea     s_parok,%a0                 | "checked on all N MB"
        bsr     cpystr
        move.l  %d6,%d0
        bsr     dec32
        lea     s_parmb,%a0
        bsr     cpystr
        bra.s   pt_say
pt_bad: lea     s_parno,%a0                 | "not checked on" and the megabytes,
        bsr     cpystr                      | by top address
        moveq   #0,%d7
pt_l:   btst    %d7,%d5
        beq.s   pt_ln
        move.b  #0x20,(%a1)+
        move.l  %d7,%d0
        moveq   #BB_SHIFT,%d1
        lsl.l   %d1,%d0
        add.l   BB_BASE,%d0
        ori.l   #(1<<BB_SHIFT)-1,%d0
        bsr     hex32
pt_ln:  addq.w  #1,%d7
        cmpi.w  #BB_N,%d7
        bcs.s   pt_l
pt_say: clr.b   (%a1)
        lea     BUF,%a0
        bsr     sayl
pt_end:
        move.b  (NEXTL).w,(PROG_L).w        | (crc_chk may rewrite it)
        lea     BUF,%a1                     | the hole for the program itself,
        lea     s_prog,%a0                  | without the start-up code
        bsr     cpystr
        move.l  #boot_end,%d0
        bsr     hex32
        move.b  #0x2D,(%a1)+
        move.l  #IMG_END-1,%d0
        bsr     hex32
        lea     s_prog2,%a0
        bsr     cpystr
        move.l  #IMG_END-boot_end,%d0
        bsr     dec32
        lea     s_prog3,%a0
        bsr     cpystr
        lea     s_crcok,%a0                 | ", CRC OK" or ", CRC BAD: read X
        move.l  crc_got,%d0                 | expected Y"
        cmp.l   img_crc,%d0
        beq.s   pc_ok
        lea     s_crcbad,%a0
        bsr     cpystr
        bsr     hex32
        lea     s_exp,%a0
        bsr     cpystr
        move.l  img_crc,%d0
        bsr     hex32
        bra.s   pc_end
pc_ok:  bsr     cpystr
pc_end: clr.b   (%a1)
        lea     BUF,%a0
        bsr     sayl

        | ---- LED scale: smallest power-of-two step that fits the range in 8 bits ----
        move.l  LO_S,%d1
        move.l  %d1,(LED_BASE).w
        move.l  #boot_end-1,%d0
        sub.l   %d1,%d0                     | highest offset
        moveq   #0,%d2
ls_lp:  move.l  %d0,%d3
        lsr.l   %d2,%d3
        cmpi.l  #255,%d3
        bls.s   ls_ok
        addq.w  #1,%d2
        bra.s   ls_lp
ls_ok:  move.b  %d2,(LED_SHIFT).w
        move.b  (NEXTL).w,(STAT_L).w        | status lines follow the start-up report
        lea     boot_end,%a0                | what stays of the program, as it is
        move.l  #img_crc-boot_end,%d1       | now (the serial vector is patched):
        bsr     crc32                       | crc_chk compares with it each cycle
        move.l  %d0,(RUN_CRC).w
        bra     restart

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
        move.l  %a0,-(%sp)
        lea     s_hp98,%a0                  | every name starts HP98
        bsr     cpystr
        movea.l (%sp)+,%a0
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
        tst.l   (SER_BASE).w
        bne.s   hw_s1
        lea     s_none,%a0
hw_s1:  bsr     cpystr
        clr.b   (%a1)
        lea     BUF,%a0
        bsr     sayl

        movem.l (%sp)+,%d0-%d7/%a0-%a4
        rts

| ---- set the clock: the 13 register digits at (A0), seconds first
| (preserves regs; BUF2 is overwritten) ----
rtc_write:
        movem.l %d0-%d5/%a0-%a2,-(%sp)
        lea     BUF2,%a2
        movea.l %a2,%a1
        moveq   #12,%d4
rw_cp:  move.b  (%a0)+,(%a1)+
        dbra    %d4,rw_cp
        lea     RTC_BASE,%a0
        moveq   #-1,%d5                     | write
        bsr     ck_all
        movem.l (%sp)+,%d0-%d5/%a0-%a2
        rts

| 1970-01-01 00:00:00, a Thursday (day of week 4, if 0 is Sunday), 24-hour
ck_epoch:
        .byte   0, 0, 0, 0, 0, 8, 4, 1, 0, 1, 0, 0, 7
        .balign 2                           | 13 bytes: code follows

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
        move.l  #HIL_BASE+3,(KBD_ST).w      | default: internal keyboard
        move.l  #HIL_BASE+1,(KBD_DT).w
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
        move.l  %d2,(KBD_ST).w
        move.l  %d3,(KBD_DT).w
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
        move.l  %d3,(SER_BASE).w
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
        move.w  %d0,(SR_RUN).w
        move.b  #0x80,3(%a0)                | card interrupt enable
        movem.l (%sp)+,%d1/%d3/%a1
        moveq   #0,%d0                      | Z set
        rts
ts_no:  movem.l (%sp)+,%d1/%d3/%a1
        moveq   #1,%d0                      | Z clear
        rts

| ---- timer 3 free-running at clock / 8, no interrupt; TM_PS = counts per
| second, measured against the delay loop; NOTM_CALLS if the timer is missing
| or doesn't count, when CLOCK counts polls instead ----
tm_init:
        movem.l %d0-%d2/%a0,-(%sp)
        move.l  #NOTM_CALLS,(TM_PS).w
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
        bsr     tm_read
        move.w  %d0,%d2
        move.l  #ONE_SEC/32,%d0             | 1/32 s of the delay loop
        bsr     delay
        bsr     tm_read
        sub.w   %d0,%d2
        cmpi.w  #4,%d2
        bcs.s   ti_ret                      | not counting: LED phases by poll count
        moveq   #0,%d0
        move.w  %d2,%d0
        lsl.l   #5,%d0
        move.l  %d0,(TM_PS).w
        bsr     tm_read
        move.w  %d0,(TM_LAST).w             | CLOCK counts from here
ti_ret: movem.l (%sp)+,%d0-%d2/%a0
        rts

hex8:                                       | D0.b -> 2 hex chars at (A1)+ (uses D1/D2)
        ror.l   #8,%d0                      | the byte to the top
        moveq   #1,%d2
        bra     hx_lp

probe_led:                                  | fault-safe first LED write (all lit)
        move.l  %sp,(PROBE_SP).w
        moveq   #-1,%d1
        LEDW    %d1
        clr.l   (PROBE_SP).w
        move.b  #1,(LED_OK).w
        rts

s_banner: .ascii "HP 9000/310 Memory Test - F: full test, "

s_bkey:   .asciz "Reset: reboot"

s_ver:    .ascii "Version: "
        .include "version.inc"              | git commit, "+" if changed since

s_vend:   .byte   0

s_cpu:    .asciz "CPU: MC680"

s_none:   .asciz "none"

s_rom1:   .asciz "Boot ROM marked "

s_rom2:   .asciz " as bad"

s_disp:   .asciz "Display: "

s_col80:  .asciz "80 columns"

s_col50:  .asciz "50 columns"

s_hires:  .asciz ", high-resolution CRT"

s_sc:     .asciz "I/O: "

s_sccont: .asciz "     "

s_ihpib:  .asciz "7 HP-IB"

s_id:     .asciz "ID "

s_hp98:   .asciz "HP98"

s_ser:    .asciz "Serial: "

s_serfmt: .asciz "9600 8N1"

s_mem:    .asciz "Memory: "

s_kb:     .asciz " KB at "

s_test:   .asciz ", testing "

s_prog:   .asciz "Program: "

s_prog2:  .asciz " ("

s_prog3:  .asciz " bytes)"
s_crcok:  .asciz ", CRC OK"
s_crcbad: .asciz ", CRC BAD: read "
s_par:    .asciz "Parity: "
s_parok:  .asciz "checked on all "
s_parmb:  .asciz " MB"
s_parno:  .asciz "not checked on"

| DIO card IDs and names after "HP98" (ID byte, name; 0 ends the table)
cardtab:
        .byte   1
        .asciz  "624"                      | HP-IB
        .byte   2
        .asciz  "626"                      | serial
        .byte   0x42
        .asciz  "644"                      | low-cost serial
        .byte   3
        .asciz  "622"                      | GPIO
        .byte   4
        .asciz  "623"                      | BCD
        .byte   5
        .asciz  "642"                      | MUX
        .byte   8
        .asciz  "625"                      | disc HP-IB
        .byte   18
        .asciz  "640"                      | ADC
        .byte   20
        .asciz  "628"                      | datacom
        .byte   0x15
        .asciz  "643"                      | LAN
        .byte   22
        .asciz  "695"                      | 3270 emulator
        .byte   27
        .asciz  "253"                      | EPROM programmer
        .byte   28
        .asciz  "627"                      | color graphics
        .byte   29
        .asciz  "633"                      | multiprogrammer
        .byte   30
        .asciz  "259"                      | bubble memory
        .byte   0
        .balign 2

        .balign 4
crc_got: .long  0                           | the CRC read back at start-up

        .balign 4
boot_end:                                   | the code above runs once: after start-up it is tested

| The vector table; VBR points at it.  Entries 0 and 1 (reset SP and PC) are
| only ever read from address 0 at power-on.  Only vectors 0-63 exist: the
| cards here interrupt through the autovectors (25-31) and never supply
| vectors 64-255.
vectors:
        .long   0, 0                        | 0, 1
        .long   exc_bus                     | 2
        .long   exc_addr                    | 3
        .long   exc_ill                     | 4
        .rept   20                          | 5..24
        .long   exc_other
        .endr
        .rept   6                           | 25..30: interrupt levels 1-6 (the
        .long   irq_oth                     | serial card's is set to ser_isr)
        .endr
        .long   exc_nmi                     | 31: level 7 autovector (NMI)
        .rept   32                          | 32..63
        .long   exc_other
        .endr

| ---- start the test sequence (from the end of start-up) ----
restart:
        move.w  #0x2700,%sr
        lea     STACK_TOP,%sp
        clr.b   (PRINT_FLAG).w
        clr.l   (CYCLE).w
        moveq   #-1,%d0
        move.l  %d0,(SER_LAST).w
        lea     BUF,%a0                     | clear the lines under the status line
        movea.l %a0,%a1
        bsr     pad
        bsr     msg_line                    | down to the exception line
rs_cl1: bsr     stat_print
        subq.w  #1,%d0
        bne.s   rs_cl1
        st      (EL_LINE).w                 | the error lines again
        move.w  SR_RUN,%sr                  | from here serial input arrives by interrupt

| ================= main loop: run every test in the table, forever =================
cycle:
        move.l  ERRCNT,%d0                  | the boards with errors to serial
        or.l    PBTAB,%d0                   | again at the start of each cycle
        or.l    PBTAB+4,%d0
        beq.s   cy_nb
        bsr     bb_ser
cy_nb:  lea     testtab,%a0
        move.l  %a0,(TPTR).w
t_next: movea.l TPTR,%a0
        move.l  %a0,%d0
        sub.l   #testtab,%d0
        lsr.w   #3,%d0                      | test number = entry number
        tst.l   (%a0)
        beq     t_done
        tst.b   (FULL).w
        bne.s   t_run
        cmpi.w  #QUICK_N,%d0                | quick mode: first tests only
        bcc     t_done
t_run:
        lea     STACK_BOT,%a2               | stack still within its 512 bytes?
        moveq   #3,%d1
t_stk:  cmpi.l  #STK_MAGIC,(%a2)+
        bne     stk_bad
        dbra    %d1,t_stk
        move.b  %d0,(TESTNO).w
        move.l  (%a0)+,(TNAME).w
        addq.l  #4,%a0                      | (the routine: -4(TPTR))
        move.l  %a0,(TPTR).w
        clr.b   (RANGE).w
        lea     RANGES,%a2                  | run it over each range
t_rng:  move.l  (%a2)+,(SEG_S).w
        move.l  (%a2)+,(SEG_E).w
        move.l  %a2,(RPTR).w
        move.l  SEG_S,%d0
        cmp.l   SEG_E,%d0
        beq.s   t_rnx                       | empty
        clr.w   (STEP).w
        clr.w   (STEPS).w
        movea.l TPTR,%a1
        movea.l -4(%a1),%a1
        move.l  %sp,(TEST_SP).w             | a bus error in the range comes back
        jsr     (%a1)                       | to t_rnx (tests may change any register)
t_rnx:  clr.l   (TEST_SP).w
        addq.b  #1,(RANGE).w
        movea.l RPTR,%a2
        cmpa.w  #RANGES+16,%a2
        bcs.s   t_rng
        bra     t_next
t_done: bsr     crc_chk
        addq.l  #1,(CYCLE).w
        bra     cycle

testtab:
        .long   n_t0, t_addr_walk
        .long   n_t1, t_own_addr
        .long   n_t2, t_mi_ones
        .long   n_t3, t_mi_8bit
        .long   n_t4, t_mi_rand
        .long   n_t5, t_block_move
        .long   n_t6, t_rand_seq
        .long   n_t7, t_hammer
        .equ    NTESTS,      (.-testtab)/8  | tests in full mode
        .long   0

| ---- start step D0.w of the current test and show it ----
set_step:
        move.w  %d0,(STEP).w
        bra     show_status

| ---- record a miscompare: A0 = address, D1 = expected, D2 = read (preserves regs) ----
note_err:
        addq.l  #1,(ERRCNT).w
        movem.l %d0/%a1,-(%sp)              | into the log for the screen
        move.l  ERRCNT,%d0
        subq.l  #1,%d0
        andi.w  #ELOG_N-1,%d0
        mulu    #12,%d0
        lea     ELOG,%a1
        adda.w  %d0,%a1
        move.l  %a0,(%a1)+
        move.l  %d1,(%a1)+
        move.l  %d2,(%a1)
        movem.l (%sp)+,%d0/%a1
        movem.l %d0/%d3/%a1,-(%sp)          | add the failing bits to the address's block
        move.l  %a0,%d0
        sub.l   BB_BASE,%d0
        moveq   #BB_SHIFT,%d3
        lsr.l   %d3,%d0
        cmpi.l  #BB_N,%d0
        bcc.s   ne_bb
        lsl.w   #2,%d0
        lea     BBTAB,%a1
        adda.w  %d0,%a1
        move.l  %d1,%d3
        eor.l   %d2,%d3                     | expected ^ read
        move.l  (%a1),%d0
        or.l    %d0,%d3
        cmp.l   %d0,%d3
        beq.s   ne_bb
        move.l  %d3,(%a1)
        addq.b  #1,(BB_DIRTY).w             | (counted: see bb_show)
ne_bb:  movem.l (%sp)+,%d0/%d3/%a1
        move.b  #1,(ERR_DIRTY).w
        bsr     err_due                     | a failing chip mustn't print for every error
        movem.l %d0/%a1,-(%sp)
        moveq   #0,%d0                      | seen this address before?
        move.b  FAILN,%d0
        lea     FAILTAB,%a1
        bra.s   ne_chk
ne_lp:  cmpa.l  (%a1)+,%a0
        beq.s   ne_old
ne_chk: dbra    %d0,ne_lp
        cmpi.b  #MAXFAIL,(FAILN).w
        bcc.s   ne_old                      | table full: status line only
        move.l  %a0,(%a1)                   | A1 is at the first free entry:
        addq.b  #1,(FAILN).w                | the LEDs cycle through it too
ne_old: movem.l (%sp)+,%d0/%a1
        rts

| ---- show the errors if they changed and the last showing was over a quarter
| second ago; otherwise a later poll does it (preserves regs) ----
err_due:
        tst.b   (ERR_DIRTY).w
        beq.s   ed_ret
        movem.l %d0-%d1,-(%sp)
        move.l  CLOCK,%d0
        sub.l   ERR_T0,%d0
        move.l  TM_PS,%d1
        lsr.l   #2,%d1
        cmp.l   %d1,%d0
        movem.l (%sp)+,%d0-%d1              | (leaves the flags alone)
        bcs.s   ed_ret
        move.l  (CLOCK).w,(ERR_T0).w
        bra     show_status
ed_ret: rts

| ---- next random number in D0 ----
rand_next:
        move.l  %d1,-(%sp)
        move.l  RSTATE,%d0
        RND     %d0,%d1
        move.l  %d0,(RSTATE).w
        move.l  (%sp)+,%d1
        rts

| ================= test routines over the tested RAM (SEG_S..SEG_E) =================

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

| walking-ones address test.  Positions: a base aligned to 2^K and base + 4 << k
| up to 2^(K-1), the largest K that fits in the tested RAM, so each position
| differs from the base in one address line.  All hold P; each in turn is set
| to ~P and every other position must still read P.  Done for P = 0x5555AAAA
| and 0xAAAA5555: the two words of a long differ, so A1 counts too.
aw_seg:
        move.l  #0x800000,%d5               | 2^K: from the 8 MB RAM window down
aw_k:   move.l  %d5,%d0
        subq.l  #1,%d0
        move.l  SEG_S,%d3
        add.l   %d0,%d3
        bcs.s   aw_kn                       | past the top of memory
        not.l   %d0
        and.l   %d0,%d3                     | base: SEG_S rounded up to 2^K
        move.l  %d5,%d0
        lsr.l   #1,%d0
        addq.l  #4,%d0
        add.l   %d3,%d0                     | the last position's end
        bcs.s   aw_kn
        cmp.l   SEG_E,%d0
        bls.s   aw_go
aw_kn:  lsr.l   #1,%d5
        cmpi.l  #8,%d5                      | base and base + 4 at least
        bcc.s   aw_k
        rts
aw_go:  movea.l %d3,%a3
        move.l  #0x5555AAAA,%d0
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

| own address: every long = its address, check and write the complement, check.
| The complement goes in a byte at a time, bytes 0, 1, 3, 2: a byte strobe
| (UDS, LDS) stuck active spoils the byte written before its twin, unless the
| two hold the same value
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
        swap    %d1                         | high word: even byte, then odd
        rol.w   #8,%d1
        move.b  %d1,(%a0)
        rol.w   #8,%d1
        move.b  %d1,1(%a0)
        swap    %d1                         | low word: odd byte, then even
        move.b  %d1,3(%a0)
        rol.w   #8,%d1
        move.b  %d1,2(%a0)
        addq.l  #4,%a0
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

| block move: the first half A gets shifting patterns inverted every 8 bytes,
| the second half B their complement; A and B are copied over each other 64
| times (32-byte MOVEM blocks), ending with B -> A, then both are checked;
| bm_err keeps a copied error from counting against a good board.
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
        CHECK bm_err
        addq.l  #4,%a0
        CHECK bm_err
        addq.l  #4,%a0
        not.l   %d1
        CHECK bm_err
        addq.l  #4,%a0
        CHECK bm_err
        addq.l  #4,%a0
        rol.l   #1,%d5
        POLL
        cmpa.l  %a2,%a0
        bcs.s   bk_lp
        rts

| ---- a miscompare in the block move check.  The copies carry a bad cell's
| value to the same offset in the other half (the twin), so:
|   twin right: this cell's own error, counted;
|   twin wrong too: this cell is written again and read back; still wrong:
|     counted, with the bits it gets wrong on its own;
|   else the twin likewise; still wrong: the twin's own check counts it;
|   else neither fails on a single write: a fault that needs the copying,
|     counted here, as read.
| A0 = address, D1 = expected, D2 = read (preserves the others) ----
bm_err: move.l  %a1,-(%sp)
        movea.l %a0,%a1                     | the twin
        suba.l  BM_LEN,%a1
        cmpa.l  %a6,%a0
        bcc.s   be_tw
        adda.l  BM_LEN,%a1
        adda.l  BM_LEN,%a1
be_tw:  exg     %a0,%a1                     | A0 on the twin while it is read: a
        cmp.l   (%a0),%d1                   | parity NMI goes by A0's board (exg
        exg     %a0,%a1                     | leaves the flags alone)
        beq.s   be_bad
        move.l  %d1,(%a0)
        cmp.l   (%a0),%d1
        beq.s   be_cp
        move.l  (%a0),%d2
        bra.s   be_bad
be_cp:  exg     %a0,%a1
        move.l  %d1,(%a0)
        cmp.l   (%a0),%d1
        exg     %a0,%a1
        bne.s   be_ret
be_bad: bsr     note_err
be_ret: movea.l (%sp)+,%a1
        rts

bm_seg:
        move.l  SEG_E,%d0
        sub.l   SEG_S,%d0
        lsr.l   #1,%d0
        andi.l  #0xFFFFFFE0,%d0             | half, whole 32-byte blocks
        beq.s   bm_ret
        move.l  %d0,(BM_LEN).w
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
| a every 2 * HAM_DIST, then check it all
hm_seg:
        bsr     fill_seg
        movea.l SEG_S,%a3
        move.l  SEG_E,%d6
        sub.l   %a3,%d6                     | bytes left from A3; counting down this way
                                            | can't wrap past 0xFFFFFFFF at the top of RAM
hm_blk: cmpi.l  #HAM_DIST,%d6
        bls.s   hm_chk                      | no room for the second address
        move.l  %a3,%d0
        add.l   #HAM_DIST,%d0
        movea.l %d0,%a1
        movea.l %a3,%a0                     | (a parity NMI goes by A0's board)
        move.w  #HAM_COUNT-1,%d3
hm_lp:  tst.l   (%a3)
        tst.l   (%a1)
        dbra    %d3,hm_lp
        bsr     poll_led
        sub.l   #2*HAM_DIST,%d6
        bls.s   hm_chk
        adda.l  #2*HAM_DIST,%a3
        bra.s   hm_blk
hm_chk: bra     check_seg

| ================= tests =================

t_addr_walk:
        bsr     one_step
        bra     aw_seg

t_own_addr:
        bsr     one_step
        bra     oa_seg

t_mi_ones:
        lea     mi_seg,%a1
        bra     two_pats

t_mi_8bit:                                  | 0x01010101 << 0..7, high byte of each word
                                            | inverted (the inversion pass covers ~)
        move.w  #8,(STEPS).w
        clr.l   (LOOPI).w
t4_lp:  move.l  LOOPI,%d0
        addq.w  #1,%d0
        bsr     set_step
        move.l  #0x01010101,%d1
        move.l  LOOPI,%d0
        lsl.l   %d0,%d1
        eori.l  #0xFF00FF00,%d1             | D(n) and D(n+8) differ on the 16-bit bus
        move.l  %d1,(PAT).w
        bsr     mi_seg
        addq.l  #1,(LOOPI).w
        cmpi.l  #8,(LOOPI).w
        bcs.s   t4_lp
        rts

t_mi_rand:
        move.w  #2,(STEPS).w
        clr.l   (LOOPI).w
t5_lp:  move.l  LOOPI,%d0
        addq.w  #1,%d0
        bsr     set_step
        bsr     rand_next
        move.l  %d0,(PAT).w
        bsr     mi_seg
        addq.l  #1,(LOOPI).w
        cmpi.l  #2,(LOOPI).w
        bcs.s   t5_lp
        rts

t_block_move:
        bsr     one_step
        bra     bm_seg

t_rand_seq:
        bsr     one_step
        bsr     rand_next                   | never 0, so the sequence never sticks
        move.l  %d0,(SEED).w
        bra     rs_seg

t_hammer:
        lea     hm_seg,%a1

| ---- run A1 with PAT = 0 as step 1, then PAT = all ones as step 2 ----
two_pats:
        move.w  #2,(STEPS).w
        moveq   #1,%d0
        bsr     set_step
        clr.l   (PAT).w
        move.l  %a1,-(%sp)
        jsr     (%a1)
        movea.l (%sp)+,%a1
        moveq   #2,%d0
        bsr     set_step
        moveq   #-1,%d0
        move.l  %d0,(PAT).w
        jmp     (%a1)

| ---- a test of one step: show step 1/1 ----
one_step:
        move.w  #1,(STEPS).w
        moveq   #1,%d0
        bra     set_step

| ================= status display =================
| Line STAT_L:         Cycle N  Test T/N [name]  step S/N
| Lines after it:      Board ... (bb_show), once there are errors
| Then down to the line above the clock: No errors | Error N at A expected E
|                      got G, scrolling (err_show); exceptions and Rebooting
|                      take the last line
| Serial gets the status line when the test or step changes, the latest
| error when the count changes, and the board lines when they gain findings
| and at the start of each cycle.
show_status:
        movem.l %d0-%d7/%a0-%a6,-(%sp)
        clr.b   (ERR_DIRTY).w               | both lines are redrawn
        lea     BUF,%a1
        lea     s_cyc,%a0
        bsr     cpystr
        move.l  CYCLE,%d0
        bsr     dec32
        lea     s_tst,%a0
        bsr     cpystr
        moveq   #1,%d0                      | shown from 1: "Test 1/8"
        add.b   TESTNO,%d0
        bsr     dec32
        move.b  #0x2F,(%a1)+                | /
        moveq   #QUICK_N,%d0
        tst.b   (FULL).w
        beq.s   ss_n
        moveq   #NTESTS,%d0
ss_n:   bsr     dec32
        move.b  #0x20,(%a1)+
        move.b  #0x5B,(%a1)+                | [
        movea.l TNAME,%a2                   | first byte 1 or 2: a shared prefix
        cmpi.b  #2,(%a2)
        bhi.s   ss_nm
        addq.l  #1,%a2                      | (leaves the flags alone)
        lea     s_tpa,%a0
        bne.s   ss_pf
        lea     s_tpm,%a0
ss_pf:  bsr     cpystr
ss_nm:  movea.l %a2,%a0
        bsr     cpystr
        move.b  #0x5D,(%a1)+                | ]
        tst.w   (STEPS).w
        beq.s   ss_1
        lea     s_step,%a0
        bsr     cpystr
        moveq   #0,%d0
        move.w  STEP,%d0
        bsr     dec32
        move.b  #0x2F,(%a1)+                | /
        moveq   #0,%d0
        move.w  STEPS,%d0
        bsr     dec32
ss_1:   move.l  LO_S,%d0                    | two ranges: "  segment 1/2"
        cmp.l   LO_E,%d0
        beq.s   ss_st
        lea     s_rng,%a0
        bsr     cpystr
        moveq   #1,%d0
        add.b   RANGE,%d0
        bsr     dec32
        lea     s_of2,%a0
        bsr     cpystr
ss_st:  clr.b   (%a1)
        move.b  RANGE,%d0                   | serial: only on a new test, range
        lsl.w   #8,%d0                      | or step
        move.b  TESTNO,%d0
        swap    %d0
        move.w  STEP,%d0
        cmp.l   SER_LAST,%d0                | screen and serial: only when it
        beq.s   ss_2p                       | changes (restart sets SER_LAST -1)
        move.l  %d0,(SER_LAST).w
        lea     BUF,%a0
        bsr     say_ser
        moveq   #0,%d0
        bsr     stat_pad
ss_2p:  moveq   #1,%d7                      | boards under the status line,
        bsr     msg_line                    | if there is room for one and 2
        cmpi.w  #3,%d0                      | error lines,
        blt.s   ss_el
        move.l  ERRCNT,%d0                  | once there are errors: redrawn
        or.l    PBTAB,%d0                   | when they gain bits, or after
        or.l    PBTAB+4,%d0                 | restart cleared them
        beq.s   ss_el
        tst.b   (BB_DIRTY).w
        bne.s   ss_bb
        cmpi.b  #-1,(EL_LINE).w
        beq.s   ss_bb
        move.b  BB_NEXT,%d7
        bra.s   ss_el
ss_bb:  bsr     bb_show                     | (D7 = the line after them)
        move.b  %d7,(BB_NEXT).w
ss_el:  bsr     err_show
        movem.l (%sp)+,%d0-%d7/%a0-%a6
        rts

| ---- the latest errors, one a line, from line D7 down to the exception line:
| they fill it from the top, then scroll, the newest at the bottom.  Redrawn
| when the lines moved, or for new errors at most once a second (the ROM
| draws text slowly); then the latest goes to serial too.  With the lines
| where they were, a line only ever gets a longer one, so it needs no
| padding, and blank lines stay blank (preserves regs) ----
err_show:
        movem.l %d0-%d7/%a0-%a1,-(%sp)
        move.l  ERRCNT,%d5
        moveq   #-1,%d2                     | the lines moved: everything, padded
        cmp.b   EL_LINE,%d7
        bne.s   es_go
        moveq   #0,%d2
        cmp.l   EL_DRAWN,%d5
        beq     es_ret
        move.l  CLOCK,%d0
        sub.l   EL_T0,%d0
        cmp.l   TM_PS,%d0
        bcc.s   es_go
        move.b  #1,(ERR_DIRTY).w            | too soon: a later poll does it
        bra     es_ret
es_go:  move.l  (CLOCK).w,(EL_T0).w
        move.b  %d7,(EL_LINE).w
        move.l  %d5,(EL_DRAWN).w
        tst.l   %d5                         | serial: the latest
        beq.s   es_ns
        cmp.l   ERR_SHOWN,%d5
        beq.s   es_ns
        move.l  %d5,(ERR_SHOWN).w
        lea     BUF2,%a1
        move.l  %d5,%d0
        bsr     err_fmt
        lea     BUF2,%a0
        bsr     say_ser
es_ns:
        bsr     msg_line
        move.w  %d0,%d6                     | the last line
        cmp.w   %d6,%d7
        bhi.s   es_ret                      | no room
        sub.w   %d7,%d0
        addq.w  #1,%d0                      | lines
        moveq   #ELOG_N,%d1                 | errors to show: as many as are
        cmp.l   %d1,%d5                     | kept, and fit
        bcc.s   es_n
        move.w  %d5,%d1
es_n:   cmp.w   %d0,%d1
        bls.s   es_f
        move.w  %d0,%d1
es_f:   move.l  %d5,%d4                     | the first: ERRCNT - shown + 1
        sub.l   %d1,%d4
        addq.l  #1,%d4
        move.w  %d7,%d3
es_lp:  lea     BUF2,%a1
        tst.w   %d1
        beq.s   es_bl
        move.l  %d4,%d0
        bsr     err_fmt
        addq.l  #1,%d4
        subq.w  #1,%d1
        bra.s   es_pr
es_bl:  tst.w   %d2                         | blank: only if the lines moved
        beq.s   es_nx
        tst.l   %d5                         | none yet: "No errors" first
        bne.s   es_pr
        cmp.w   %d3,%d7
        bne.s   es_pr
        lea     s_noerr,%a0
        bsr     cpystr
es_pr:  clr.b   (%a1)
        lea     BUF2,%a0
        move.w  %d7,%d0
        tst.w   %d2
        beq.s   es_np
        bsr     stat_pad
        bra.s   es_nx
es_np:  bsr     cut
        bsr     stat_print
es_nx:  addq.w  #1,%d7
        cmp.w   %d6,%d7
        bls.s   es_lp
es_ret: movem.l (%sp)+,%d0-%d7/%a0-%a1
        rts

| ---- D0 = CRC-32 of D1 bytes at A0, as zlib's crc32 (uses D1-D3/A0) ----
crc32:  moveq   #-1,%d0
        move.l  #0xEDB88320,%d3
cr_by:  moveq   #0,%d2
        move.b  (%a0)+,%d2
        eor.l   %d2,%d0
        moveq   #7,%d2
cr_bt:  lsr.l   #1,%d0
        bcc.s   cr_nx
        eor.l   %d3,%d0
cr_nx:  dbra    %d2,cr_bt
        subq.l  #1,%d1
        bne.s   cr_by
        not.l   %d0
        rts

| ---- after each cycle: the program's CRC from boot_end to img_crc against
| the one taken at the end of start-up.  A new mismatch replaces the Program
| line, and goes to serial ----
crc_chk:
        lea     boot_end,%a0
        move.l  #img_crc-boot_end,%d1
        bsr     crc32
        cmp.l   RUN_CRC,%d0
        beq.s   cc_ret
        cmp.l   CRC_BAD,%d0
        beq.s   cc_ret
        move.l  %d0,(CRC_BAD).w
        lea     BUF,%a1                     | "Program CRC BAD in cycle N: read X
        lea     s_crcc,%a0                  | expected Y"
        bsr     cpystr
        moveq   #1,%d0                      | (cycles shown from 1, as finished)
        add.l   CYCLE,%d0
        bsr     dec32
        lea     s_crcr,%a0
        bsr     cpystr
        move.l  CRC_BAD,%d0
        bsr     hex32
        lea     s_exp,%a0
        bsr     cpystr
        move.l  RUN_CRC,%d0
        bsr     hex32
        clr.b   (%a1)
        lea     BUF,%a0
        bsr     say_ser
        moveq   #0,%d0
        move.b  PROG_L,%d0
        cmp.b   STAT_L,%d0                  | (left off a short screen)
        bcc.s   cc_ret
        bsr     pad
        bsr     con_print
cc_ret: rts

| ---- "Error N at A expected E got G" for error D0 (from 1; one of the
| last ELOG_N), at (A1)+ (uses D0/A0) ----
err_fmt:
        movem.l %d1-%d2/%a2-%a3,-(%sp)
        move.l  %d0,%d1
        subq.l  #1,%d1
        andi.w  #ELOG_N-1,%d1
        mulu    #12,%d1
        lea     ELOG,%a2
        adda.w  %d1,%a2
        lea     s_err1,%a0                  | 50 columns: "Err N at A exp E got G"
        lea     s_exp,%a3
        cmpi.w  #49,(SCRW).w
        bhi.s   ef_l
        lea     s_err1s,%a0
        lea     s_exps,%a3
ef_l:   bsr     cpystr
        bsr     dec32
        lea     s_at,%a0
        bsr     cpystr
        move.l  (%a2)+,%d0
        bclr    #0,%d0                      | bit 0: a bus error there
        beq.s   ef_a
        lea     s_bus,%a3
ef_a:   bsr     hex32
        movea.l %a3,%a0
        bsr     cpystr
        cmpa.w  #s_bus,%a3
        beq.s   ef_e
        move.l  (%a2)+,%d0
        bsr     hex32
        lea     s_got,%a0
        bsr     cpystr
        move.l  (%a2),%d0
        bsr     hex32
ef_e:   clr.b   (%a1)
        movem.l (%sp)+,%d1-%d2/%a2-%a3
        rts

| ---- "Board FFDFFFFF w0:D3,D7 w2:all" for each 1 MB with errors, on
| lines from D7 down (D7 returns the next), leaving 2 for the errors,
| named by its top address as HP's troubleshooting guide names RAM boards.
| w0 is the word at a long's address (bits 31-16 of the values shown),
| w2 the word 2 above (bits 15-0); Dn is the data bit within that word, "all"
| all 16.  Each board starts a line; a full line continues on the next,
| indented; only when every line is used is the rest cut off with " ...".
| Serial gets them all when there are new findings, and from bb_ser at the
| start of each cycle (preserves regs). ----
bb_show:
        movem.l %d0-%d6/%a0-%a4,-(%sp)
        moveq   #0,%d0                      | redrawn: BB_DIRTY taken off rather
        move.b  BB_DIRTY,%d0                | than cleared, so a parity NMI
        sub.b   %d0,(BB_DIRTY).w            | meanwhile still counts next time
        tst.b   %d0
        sne     %d0                         | A4 bit 1: screen; bit 0: serial too,
        andi.w  #1,%d0                      | if there were new findings
        addq.w  #2,%d0
        movea.w %d0,%a4
        bra.s   bf_st
| ---- the same lines to serial only, with no line limit: at the start of
| each cycle ----
bb_ser:
        movem.l %d0-%d6/%a0-%a4,-(%sp)
        movea.w #1,%a4
bf_st:  lea     BUF2,%a1
        movea.l %a1,%a2                     | line start, for the length limit
        lea     BBTAB,%a3
        moveq   #0,%d5                      | board
bf_blk: move.l  (%a3)+,%d6                  | bad bits or parity errors?
        bne.s   bf_go
        lea     PBTAB,%a0
        tst.b   0(%a0,%d5.w)
        beq.w   bf_nx
bf_go:
        cmpa.l  %a2,%a1                     | each board on a line of its own
        beq.s   bf_hd                       | (the header fits any SCRW >= 45)
        bsr     bf_nl
        bcs.w   bf_more
        movea.l %a2,%a1                     | not indented
bf_hd:  lea     s_bb,%a0
        bsr     cpystr
        moveq   #0,%d0                      | top address: start + 1 MB - 1
        move.w  %d5,%d0
        moveq   #BB_SHIFT,%d1
        lsl.l   %d1,%d0
        add.l   BB_BASE,%d0
        addi.l  #(1<<BB_SHIFT)-1,%d0
        bsr     hex32
bf_w0:  moveq   #0x30,%d3                   | w0: bits 31-16
        move.l  %d6,%d4
        swap    %d4
bf_w:   tst.w   %d4
        beq.s   bf_wn
        moveq   #11,%d0                     | room for " w0:D15 ..."?
        bsr     bf_room
        bcs.s   bf_more
        bsr     bf_wh
        cmpi.w  #-1,%d4                     | every bit: "all"
        bne.s   bf_b0
        lea     s_all,%a0
        bsr     cpystr
        bra.s   bf_wn
bf_b0:  moveq   #0,%d1                      | data bit
bf_b:   btst    %d1,%d4
        beq.s   bf_bn
        moveq   #8,%d0                      | room for ",D15 ..."?
        bsr     bf_room
        bcs.s   bf_more
        beq.s   bf_c
        bsr.w   bf_wh                       | on a new line: the word again
bf_c:   cmpi.b  #0x3A,-1(%a1)               | not first in the word: comma
        beq.s   bf_nc
        move.b  #0x2C,(%a1)+
bf_nc:  move.b  #0x44,(%a1)+                | D
        moveq   #0,%d0
        move.w  %d1,%d0
        bsr     dec32
bf_bn:  addq.w  #1,%d1
        cmpi.w  #16,%d1
        bcs.s   bf_b
bf_wn:  cmpi.b  #0x32,%d3
        beq.s   bf_nx
        moveq   #0x32,%d3                   | w2: bits 15-0
        move.w  %d6,%d4
        bra.s   bf_w
bf_nx:  addq.w  #1,%d5
        cmpi.w  #BB_N,%d5
        bcs.w   bf_blk
        bra.s   bf_end
bf_more:
        lea     s_more,%a0
        bsr     cpystr
bf_end: bsr.w   bf_out
        movem.l (%sp)+,%d0-%d6/%a0-%a4
        rts

bf_wh:  move.b  #0x20,(%a1)+                | " w0:" / " w2:", D3 = '0' / '2'
        move.b  #0x77,(%a1)+                | w
        move.b  %d3,(%a1)+
        move.b  #0x3A,(%a1)+                | :
        rts

| Room for D0 more characters on line D7?  If not, print it and start the
| next, indented; bf_nl does that regardless.  Carry set: no lines left; else Z clear
| if a new line was started.  Uses D0.
bf_room:
        add.l   %a1,%d0
        sub.l   %a2,%d0
        cmp.w   SCRW,%d0
        bls.s   br_ok
bf_nl:  cmpa.w  #1,%a4                      | (serial only: no limit)
        beq.s   bn_go
        bsr     msg_line                    | leave at least 2 lines for the
        subq.w  #2,%d0                      | errors
        cmp.w   %d7,%d0
        bls.s   br_full
bn_go:  bsr.s   bf_out
        moveq   #1,%d0                      | indent 2
br_sp:  move.b  #0x20,(%a1)+
        dbra    %d0,br_sp
        moveq   #1,%d0                      | Z and carry clear
        rts
br_ok:  moveq   #0,%d0                      | Z set, carry clear
        rts
br_full:
        ori.b   #1,%ccr
        rts

| print the line in BUF2 (ending at A1) to serial (A4 bit 0) and on line D7
| (A4 bit 1); then A1 = A2 = BUF2 and D7 = the next line
bf_out: clr.b   (%a1)
        movem.l %d0/%a0,-(%sp)
        lea     BUF2,%a0
        move.w  %a4,%d0
        btst    #0,%d0
        beq.s   bo_scr
        bsr     say_ser
bo_scr: btst    #1,%d0
        beq.s   bo_nx
        move.w  %d7,%d0
        bsr     stat_pad
bo_nx:  movem.l (%sp)+,%d0/%a0
        lea     BUF2,%a1
        movea.l %a1,%a2
        addq.w  #1,%d7
        rts

| D0.w = the exception line, from STAT_L: the line above the clock (at least
| the line under the status line) (preserves other regs)
msg_line:
        move.l  %d1,-(%sp)
        moveq   #-1,%d0
        moveq   #0,%d1
        move.b  CLK_L,%d1
        add.w   %d1,%d0
        move.b  STAT_L,%d1
        sub.w   %d1,%d0
        moveq   #1,%d1
        cmp.w   %d1,%d0
        bge.s   ml_ok
        move.w  %d1,%d0
ml_ok:  move.l  (%sp)+,%d1
        rts

| pad the string ending at A1 (buffer A0) with spaces to SCRW, so a shorter line
| fully replaces a longer one on screen; a longer one is cut so it can't wrap
| onto the next line (serial gets the whole line before this)
pad:    bsr.s   cut
pd_lp:  cmpa.l  %a2,%a1
        bcc.s   pd_e
        move.b  #0x20,(%a1)+
        bra.s   pd_lp
pd_e:   clr.b   (%a1)
        rts

| cut the string ending at A1 (buffer A0) at SCRW; A2 = A0 + SCRW
cut:    move.l  %d0,-(%sp)
        move.w  SCRW,%d0
        lea     0(%a0,%d0.w),%a2
        move.l  (%sp)+,%d0
        cmpa.l  %a2,%a1
        bls.s   cu_e
        movea.l %a2,%a1
cu_e:   clr.b   (%a1)
        rts

| ---- every half second (see led_tick), redraw the clock line (preserves regs) ----
clk_tick:
        movem.l %d0-%d1,-(%sp)
        move.l  CLOCK,%d0
        sub.l   CLK_T0,%d0
        move.l  TM_PS,%d1
        lsr.l   #1,%d1
        cmp.l   %d1,%d0
        movem.l (%sp)+,%d0-%d1              | movem leaves the flags alone
        bcs.w   ct_ret
| ---- the clock line, CLK_L, twice a second: the time on the left (or why
| there is none: then the clock isn't read again).  Once the stack has used
| STK_WARN, a warning on the right, flush with the last column, sent to
| serial once.  Text at BUF2+32: the clock registers are at BUF2 (preserves regs) ----
clk_show:
        movem.l %d0-%d2/%a0-%a2,-(%sp)
        move.l  (CLOCK).w,(CLK_T0).w
        lea     BUF2+32,%a1
        movea.w CLK_MSG,%a0
        tst.b   (CLK_ST).w
        beq.s   cs_msg
        bsr     rtc_read
        lea     s_clknc,%a0
        subq.w  #1,%d0
        beq.s   cs_no
        lea     s_clknr,%a0
        subq.w  #1,%d0
        beq.s   cs_no
        bsr     rtc_fmt
        bra.s   cs_stk
cs_no:  clr.b   (CLK_ST).w
        clr.b   (CLK_OK).w
        move.w  %a0,(CLK_MSG).w             | (the strings are at FFFFxxxx)
cs_msg: bsr     cpystr
cs_stk: movea.l %a1,%a2                     | a stack warning, if due, starts here
        bsr     stk_used
        move.l  %d0,%d2
        cmpi.w  #STK_WARN,%d2
        bcs.s   cs_cut
        lea     s_stkw,%a0
        bsr     cpystr
        move.l  %d2,%d0
        bsr     dec32
        move.b  #0x2F,(%a1)+                | /512
        move.l  #STACK_SIZE,%d0
        bsr     dec32
        clr.b   (%a1)
        tst.b   (STK_WARNED).w              | the first to serial too
        bne.s   cs_r
        st      (STK_WARNED).w
        lea     2(%a2),%a0
        bsr     say_ser
cs_r:   lea     BUF2+32+1,%a0               | move it flush right
        adda.w  SCRW,%a0
        cmpa.l  %a0,%a1
        bcc.s   cs_cut
        clr.b   (%a0)
cs_mv:  move.b  -(%a1),-(%a0)
        cmpa.l  %a2,%a1
        bhi.s   cs_mv
cs_sp:  move.b  #0x20,-(%a0)
        cmpa.l  %a2,%a0
        bhi.s   cs_sp
        bra.s   cs_pr
cs_cut: lea     BUF2+32,%a0                 | too long: cut at SCRW
        bsr     pad
cs_pr:  lea     BUF2+32,%a0
        moveq   #0,%d0
        move.b  CLK_L,%d0
        bsr     con_print
        movem.l (%sp)+,%d0-%d2/%a0-%a2
ct_ret: rts

| ---- D0 = the most stack used since start-up, in bytes: from the top down to
| the lowest long that isn't STK_MAGIC any more (preserves other regs) ----
stk_used:
        move.l  %a0,-(%sp)
        lea     STACK_BOT,%a0
su_lp:  cmpi.l  #STK_MAGIC,(%a0)+
        beq.s   su_lp
        move.l  #STACK_TOP+4,%d0
        sub.l   %a0,%d0
        movea.l (%sp)+,%a0
        rts

| ---- clock: an MSM58321 behind its own 8042 at RTC_BASE, read as NetBSD's
| hp300 rtc.c does: command 0xE0 then the register number as a data byte
| selects, command 0xC3 reads; the answer is the first byte whose status
| (high nibble) is 4.  13 registers of one BCD digit each: seconds, tens of
| seconds, minutes, ..., years.  Read twice (BUF2, BUF2+13) until the passes
| agree, at most 3 times.  -> D0.w 0 ok, 1 none, 2 no response ----
rtc_read:
        movem.l %d1-%d5/%a0/%a2,-(%sp)
        lea     RTC_BASE+1,%a0
        bsr     badaddr
        tst.l   %d0
        bne.s   ck_none
        subq.l  #1,%a0
        moveq   #31,%d2                     | drop anything already waiting
ck_dr:  btst    #0,3(%a0)
        beq.s   ck_go
        move.b  1(%a0),%d0
        dbra    %d2,ck_dr
ck_go:  moveq   #2,%d5                      | tries
ck_try: lea     BUF2,%a2
        bsr.s   ck_all
        bne.s   ck_nr
        bsr.s   ck_all                      | second pass right after the first
        bne.s   ck_nr
        lea     BUF2,%a2
        moveq   #12,%d4
ck_cmp: move.b  (%a2)+,%d0
        cmp.b   12(%a2),%d0
        dbne    %d4,ck_cmp
        dbeq    %d5,ck_try                  | differ: read again
        moveq   #0,%d0
        bra.s   ck_ret
ck_none:
        moveq   #1,%d0
        bra.s   ck_ret
ck_nr:  moveq   #2,%d0
ck_ret: movem.l (%sp)+,%d1-%d5/%a0/%a2
        rts

| registers 0-12 -> (A2)+; Z clear on timeout.  D5 negative: write them from
| (A2) first, as NetBSD's rtc_writereg does: select with the digit in the
| data byte's high nibble, then command 0xC2; the answer read back is stored
ck_all: moveq   #0,%d4
ck_al:  moveq   #-0x20,%d0                  | 0xE0: select register
        bsr.s   ck_cmd
        bne.s   ck_ar
        bsr.s   ck_wb
        bne.s   ck_ar
        move.b  %d4,%d0                     | ... number as data
        tst.w   %d5
        bpl.s   ck_sel
        move.b  (%a2),%d0                   | writing: the digit on top
        lsl.b   #4,%d0
        or.b    %d4,%d0
ck_sel: move.b  %d0,1(%a0)
        tst.w   %d5
        bpl.s   ck_rd
        moveq   #-0x3E,%d0                  | 0xC2: write it
        bsr.s   ck_cmd
        bne.s   ck_ar
ck_rd:  moveq   #-0x3D,%d0                  | 0xC3: read it
        bsr.s   ck_cmd
        bne.s   ck_ar
        moveq   #15,%d2                     | bytes to look through
ck_rx:  bsr.s   ck_wrdy
        bne.s   ck_ar
        move.b  3(%a0),%d1
        move.b  1(%a0),%d0
        lsr.b   #4,%d1
        subq.b  #4,%d1
        dbeq    %d2,ck_rx
        bne.s   ck_ar
        andi.b  #15,%d0
        move.b  %d0,(%a2)+
        addq.w  #1,%d4
        cmpi.w  #13,%d4
        bcs.s   ck_al
        moveq   #0,%d3
ck_ar:  rts

ck_cmd: bsr.s   ck_wb                       | D0.b -> command register when not busy
        bne.s   ck_cr
        move.b  %d0,3(%a0)
        moveq   #0,%d3
ck_cr:  rts

ck_wb:  move.l  #RTC_WAIT,%d3               | wait until not busy; Z clear on timeout
ck_wb1: btst    #1,3(%a0)
        beq.s   ck_ok
        subq.l  #1,%d3
        bne.s   ck_wb1
        moveq   #-1,%d3
        rts

ck_wrdy:                                    | wait for a byte; Z clear on timeout
        move.l  #RTC_WAIT,%d3
ck_wr:  btst    #0,3(%a0)
        bne.s   ck_ok
        subq.l  #1,%d3
        bne.s   ck_wr
        moveq   #-1,%d3
        rts
ck_ok:  moveq   #0,%d3
        rts

| ---- clock registers at BUF2 -> "YYYY-MM-DD HH:MM:SS" at (A1)+, or the raw
| digits (years first) if any is out of range ----
rtc_fmt:
        movem.l %d0-%d4/%a0/%a2-%a3,-(%sp)
        movea.l %a1,%a2
        lea     BUF2,%a0
        move.b  #0x31,(%a1)+                | 19xx from 70, else 20xx
        move.b  #0x39,(%a1)+
        cmpi.b  #7,12(%a0)
        bcc.s   cf_c
        move.b  #0x32,-2(%a1)
        move.b  #0x30,-1(%a1)
cf_c:   lea     cf_tab,%a3
        moveq   #5,%d4
cf_f:   moveq   #0,%d0                      | tens
        move.b  (%a3)+,%d0
        move.b  0(%a0,%d0.w),%d0
        and.b   (%a3)+,%d0
        moveq   #0,%d1                      | ones
        move.b  (%a3)+,%d1
        move.b  0(%a0,%d1.w),%d1
        cmpi.b  #9,%d1
        bhi.s   cf_bad
        moveq   #0x30,%d2
        add.b   %d0,%d2
        move.b  %d2,(%a1)+
        moveq   #0x30,%d2
        add.b   %d1,%d2
        move.b  %d2,(%a1)+
        mulu.w  #10,%d0
        add.b   %d1,%d0
        move.b  (%a3)+,%d2                  | separator
        beq.s   cf_ns
        move.b  %d2,(%a1)+
cf_ns:  cmp.b   (%a3)+,%d0
        bcs.s   cf_bad                      | below the minimum
        cmp.b   (%a3)+,%d0
        bhi.s   cf_bad                      | above the maximum
        dbra    %d4,cf_f
        movea.l %a2,%a0                     | date and time -> CLK_TM for serial lines
        lea     CLK_TM,%a3
        moveq   #18,%d4
cf_tm:  move.b  (%a0)+,(%a3)+
        dbra    %d4,cf_tm
        st      (CLK_OK).w
        bra.s   cf_ret
cf_bad: clr.b   (CLK_OK).w
        movea.l %a2,%a1
        lea     s_clkbad,%a0
        bsr     cpystr
        lea     BUF2+13,%a0
        moveq   #12,%d4
cf_raw: move.b  -(%a0),%d0
        addi.b  #0x30,%d0
        cmpi.b  #0x39,%d0
        bls.s   cf_rd
        addq.b  #7,%d0
cf_rd:  move.b  %d0,(%a1)+
        dbra    %d4,cf_raw
        move.b  #0x29,(%a1)+                | )
cf_ret: movem.l (%sp)+,%d0-%d4/%a0/%a2-%a3
        rts

| tens register, its mask, ones register, separator, minimum, maximum
cf_tab: .byte   12, 15, 11, 0x2D, 0, 99     | year
        .byte   10,  1,  9, 0x2D, 1, 12     | month
        .byte    8,  3,  7, 0x20, 1, 31     | day (tens bits 2-3: leap year)
        .byte    5,  3,  4, 0x3A, 0, 23     | hour (tens bit 2 PM, bit 3 24-hour)
        .byte    3,  7,  2, 0x3A, 0, 59     | minute
        .byte    1,  7,  0, 0,    0, 59     | second

| ---- 8041 command: A0 = status/command address, D1.b = command (uses D0) ----
kbd_cmd:
        move.l  #100000,%d0
kc_w:   btst    #1,(%a0)                    | wait for input buffer empty
        beq.s   kc_go
        subq.l  #1,%d0
        bne.s   kc_w
kc_go:  move.b  %d1,(%a0)
        rts

ser_putc:                                   | D0.b = char (preserves regs); no-op without a card
        movem.l %d1-%d2/%a0,-(%sp)
        tst.l   (SER_BASE).w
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
pk_rx:  moveq   #0,%d0                      | what the interrupt took, first
        move.b  RX_TAIL,%d0
        cmp.b   RX_HEAD,%d0
        beq.s   pk_poll
        lea     RXBUF,%a0
        move.b  0(%a0,%d0.w),%d1
        addq.b  #1,%d0
        andi.b  #RXMASK,%d0
        move.b  %d0,(RX_TAIL).w
        bsr.s   pk_ch
        bra.s   pk_rx
pk_poll:
        movea.l SER_BASE,%a0                | then the UART itself, in case the
        move.w  %sr,-(%sp)                  | interrupt didn't come (masked, lost,
        ori.w   #0x0700,%sr                 | or polled mode); the interrupt kept
        btst    #0,0x1B(%a0)                | out meanwhile
        sne     %d0
        beq.s   pk_pn
        move.b  0x11(%a0),%d1
pk_pn:  move.w  (%sp)+,%sr
        tst.b   %d0
        beq.s   pk_kbd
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
        bne.s   pk_nk
        tst.b   (STOPPED).w                 | stopped by an exception: only a
        bne.s   pk_nk                       | reboot
        bsr.w   go_full
pk_nk:  dbra    %d3,pk_nx
pk_done:
        movem.l (%sp)+,%d0-%d3/%a0-%a1
        rts

| D1.b = serial character (uses D0, D2-D3, A0).  "t NNNN" and CR or LF sets
| the clock to Unix time NNNN; a character that doesn't fit drops the command
| and is taken as usual
pk_ch:
        andi.b  #0x7F,%d1                   | drop a parity bit
        lea     TS_ST,%a0
        move.b  (%a0),%d0
        clr.b   (%a0)
        subq.b  #1,%d0
        bcs.s   pc_key                      | 0: no command
        bne.s   pc_num                      | 1: after the t, a space
        cmpi.b  #0x20,%d1
        bne.s   pc_key
        clr.l   (TS_VAL).w
        move.b  #2,(%a0)
        rts
pc_num: cmpi.b  #0x0D,%d1                   | 2, 3: digits, then the line end
        beq.s   pc_eol
        cmpi.b  #0x0A,%d1
        beq.s   pc_eol
        moveq   #0,%d2
        move.b  %d1,%d2
        subi.b  #0x30,%d2
        cmpi.b  #9,%d2
        bhi.s   pc_key
        move.l  TS_VAL,%d0                  | TS_VAL * 10 + digit, unless it
        add.l   %d0,%d0                     | overflows 32 bits
        bcs.s   pc_key
        move.l  %d0,%d3
        add.l   %d0,%d0
        bcs.s   pc_key
        add.l   %d0,%d0
        bcs.s   pc_key
        add.l   %d3,%d0
        bcs.s   pc_key
        add.l   %d2,%d0
        bcs.s   pc_key
        move.l  %d0,(TS_VAL).w
        move.b  #3,(%a0)
        rts
pc_eol: subq.b  #2,%d0                      | no digits yet: not a command
        beq.s   ts_set
pc_key: cmpi.b  #0x20,%d1
        beq     do_reboot
        andi.b  #0x5F,%d1                   | upper case
        cmpi.b  #0x54,%d1                   | T: a clock command may follow
        bne.s   pc_f
        move.b  #1,(%a0)
        rts
pc_f:   cmpi.b  #0x46,%d1                   | F
        bne.s   gf_r
        tst.b   (STOPPED).w                 | stopped by an exception: only a
        bne.s   gf_r                        | reboot
go_full:                                    | full mode: the test running carries on,
        tst.b   (FULL).w                    | and the cycle goes on past the quick
        bne.s   gf_r                        | tests; the status line shows /8
        move.b  #1,(FULL).w
        move.l  #-1,(SER_LAST).w
        bsr     show_status
gf_r:   rts



| D0.l / D1.w -> D0.l quotient, D2.w remainder
ts_div: moveq   #0,%d2
        swap    %d0
        move.w  %d0,%d2
        divu.w  %d1,%d2                     | D2 = rem_hi : q_hi
        move.w  %d2,%d0
        swap    %d0                         | D0 = q_hi : low word
        move.w  %d0,%d2
        divu.w  %d1,%d2                     | D2 = rem : q_lo
        move.w  %d2,%d0
        swap    %d2
        rts

| ---- set the clock to the Unix time in TS_VAL, then show it and tell serial
| (uses D0-D3; BUF2 is overwritten).  The years run 1970-2069 on the clock's
| two digits, every fourth a leap year ----
ts_set: tst.b   (CLK_ST).w                  | the clock answers (and exists:
        beq.s   gf_r                        | without one, ck_all bus-errors)
        movem.l %d4-%d5/%a1-%a2,-(%sp)
        move.l  TS_VAL,%d0
        lea     BUF2,%a1                    | registers 0-12, seconds first
        moveq   #60,%d1
        bsr.s   ts_div
        bsr.s   ts_2                        | seconds
        bsr.s   ts_div
        bsr.s   ts_2                        | minutes
        moveq   #24,%d1
        bsr.s   ts_div
        bsr.s   ts_2                        | hours,
        addq.b  #8,-1(%a1)                  | 24-hour
        bra.s   ts_dw
| D2.w (0-99) -> ones, tens at (A1)+
ts_2:   andi.l  #0xFFFF,%d2
        divu.w  #10,%d2
        swap    %d2
        move.b  %d2,(%a1)+
        swap    %d2
        move.b  %d2,(%a1)+
        rts
ts_dw:  move.l  %d0,%d2                     | days since 1970-01-01, a Thursday:
        addq.l  #4,%d2                      | day of week, 0 = Sunday
        divu.w  #7,%d2
        swap    %d2
        move.b  %d2,(%a1)+
        move.w  #1970,%d3
ts_yr:  move.w  #365,%d4
        moveq   #3,%d5
        and.w   %d3,%d5                     | D5 = year mod 4
        bne.s   ts_y1
        addq.w  #1,%d4
ts_y1:  cmp.w   %d4,%d0
        bcs.s   ts_ym
        sub.w   %d4,%d0
        addq.w  #1,%d3
        bra.s   ts_yr
ts_ym:  lea     ts_mon,%a2
        moveq   #1,%d4                      | month
ts_mo:  moveq   #0,%d2
        move.b  (%a2)+,%d2
        cmpi.b  #2,%d4
        bne.s   ts_m1
        tst.w   %d5
        bne.s   ts_m1
        addq.w  #1,%d2                      | February in a leap year
ts_m1:  cmp.w   %d2,%d0
        bcs.s   ts_md
        sub.w   %d2,%d0
        addq.w  #1,%d4
        bra.s   ts_mo
ts_md:  move.w  %d0,%d2
        addq.w  #1,%d2
        bsr.s   ts_2                        | day (leap-year bits 0)
        move.w  %d4,%d2
        bsr.s   ts_2                        | month
        moveq   #0,%d2
        move.w  %d3,%d2
        divu.w  #100,%d2
        swap    %d2
        bsr.s   ts_2                        | year
        lea     BUF2,%a2
        lea     RTC_BASE,%a0
        moveq   #-1,%d5                     | write
        bsr     ck_all
        bsr     clk_show
        lea     s_clkset,%a0
        bsr     say_ser
        movem.l (%sp)+,%d4-%d5/%a1-%a2
        rts

ts_mon: .byte   31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31

| ---- show the address in A0 on the LEDs, then poll input (preserves regs) ----
poll_led:
        bsr     clk_upd
        bsr     clk_tick
        bsr     err_due
        tst.b   (FAILN).w                   | after an error the LEDs only show errors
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

| ---- after errors: the failed addresses on the LEDs in turn, a phase a second:
| bits 7-0, 15-8, 23-16, dark (preserves regs; only once FAILN > 0) ----
led_tick:
        movem.l %d0-%d1/%a0,-(%sp)
        move.l  CLOCK,%d0
        sub.l   PH_START,%d0                | time in this phase
        move.l  TM_PS,%d1
        cmp.l   %d0,%d1
        bhi.s   lt_show                     | phase not over yet
        move.l  (CLOCK).w,(PH_START).w
        addq.b  #1,(FL_PH).w
        cmpi.b  #4,(FL_PH).w
        bcs.s   lt_show
        clr.b   (FL_PH).w                   | next address
        addq.b  #1,(FL_IDX).w
        move.b  FL_IDX,%d0
        cmp.b   FAILN,%d0
        bcs.s   lt_show
        clr.b   (FL_IDX).w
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
        rts

| ---- D0 = timer counts since the last call (1 per call without a timer) ----
tm_delta:
        cmpi.l  #NOTM_CALLS,(TM_PS).w       | (a measured rate is a multiple
        bne.s   td_tm                       | of 32, never NOTM_CALLS)
        moveq   #1,%d0
        rts
td_tm:  move.l  %d1,-(%sp)
        bsr.s   tm_read
        move.w  TM_LAST,%d1
        move.w  %d0,(TM_LAST).w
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

| ---- add the time since the last call to CLOCK (preserves regs) ----
clk_upd:
        move.l  %d0,-(%sp)
        bsr     tm_delta
        add.l   %d0,(CLOCK).w
        move.l  (%sp)+,%d0
        rts

do_reboot:                                  | restart through the reset vector, like power-on
        move.w  #0x2700,%sr
        tst.l   (SER_BASE).w                | serial: start a fresh line
        beq.s   rb_scr
        moveq   #13,%d0
        bsr     ser_putc
        moveq   #10,%d0
        bsr     ser_putc
rb_scr: lea     s_rebt,%a0
        bsr     say_ser
        tst.b   (PRINT_FLAG).w              | stopped inside the print routine:
        bne.s   rb_wt                       | don't re-enter it, serial only
        lea     BUF,%a1                     | screen: on the exception line
        bsr     cpystr
        lea     BUF,%a0
        bsr     msg_line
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

| print A0 on the next start-up line: serial whole, the screen cut at SCRW,
| and only while that leaves a status line and an error line above the clock
| (preserves regs; the string is cut in place) ----
sayl:
        bsr.s   say_ser
        movem.l %d0-%d1/%a1-%a2,-(%sp)
        moveq   #0,%d0
        move.b  NEXTL,%d0
        moveq   #0,%d1
        move.b  CLK_L,%d1
        subq.w  #2,%d1
        cmp.w   %d1,%d0
        bge.s   sl_ret
        movea.l %a0,%a1
sl_e:   tst.b   (%a1)+
        bne.s   sl_e
        subq.l  #1,%a1
        bsr     cut
        bsr     con_print
        addq.b  #1,(NEXTL).w
sl_ret: movem.l (%sp)+,%d0-%d1/%a1-%a2
        rts

| print A0 to serial (with the time, if known) ----
say_ser:
        movem.l %d0-%d2/%a0-%a1,-(%sp)
        tst.l   (SER_BASE).w
        beq.s   sy_ret
        tst.b   (CLK_OK).w                  | "YYYY-MM-DD HH:MM:SS " first, if the
        beq.s   sy_lp                       | clock works
        lea     CLK_TM,%a1
        moveq   #18,%d1
sy_tm:  move.b  (%a1)+,%d0
        bsr     ser_putc
        dbra    %d1,sy_tm
        moveq   #0x20,%d0
        bsr     ser_putc
sy_lp:  move.b  (%a0)+,%d0
        beq.s   sy_nl
        bsr     ser_putc
        bra.s   sy_lp
sy_nl:  moveq   #13,%d0
        bsr     ser_putc
        moveq   #10,%d0
        bsr     ser_putc
sy_ret: movem.l (%sp)+,%d0-%d2/%a0-%a1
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
        move.w  %sr,-(%sp)                  | our interrupt mask back afterwards,
        movem.l %d0-%d7/%a0-%a6,-(%sp)      | whatever the ROM leaves
        move.b  #1,(PRINT_FLAG).w
        jsr     SYS_PRINT
        clr.b   (PRINT_FLAG).w
        movem.l (%sp)+,%d0-%d7/%a0-%a6
        move.w  (%sp)+,%sr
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

led_set:                                    | D1.b = logical value; no-op if LED unusable
        tst.b   (LED_OK).w
        beq.s   ls_ret
        move.l  %d1,-(%sp)
        LEDW    %d1
        move.l  (%sp)+,%d1
ls_ret: rts

| ---- fault-safe reads: A0 = address -> D0 = 0 ok / 1 fault ----
badaddr:                                    | byte; value in D1.b
        move.l  %sp,(PROBE_SP).w
        move.b  (%a0),%d1
        clr.l   (PROBE_SP).w
        moveq   #0,%d0
        rts
badwrite:                                   | byte D1.b -> (A0)
        move.l  %sp,(PROBE_SP).w
        move.b  %d1,(%a0)
        clr.l   (PROBE_SP).w
        moveq   #0,%d0
        rts

| ================= exceptions =================
| 68010 frame: SR @0, PC @2, fault address @10 for bus/address errors

| level 7 NMI: the keyboard Reset key reboots; the controller's handshake
| timer and anything else is acknowledged and ignored
exc_nmi:
        movem.l %d0-%d1/%a0,-(%sp)
        tst.b   (PAR_OK).w
        beq.s   nm_kbd
        move.l  PROBE_SP,-(%sp)             | (it may come in the middle of a probe)
        lea     PAR_REG,%a0                 | parity error: the register reads
        bsr     badaddr                     | without a bus error
        move.l  (%sp)+,(PROBE_SP).w
        tst.l   %d0
        bne.s   nm_kbd
        clr.b   (%a0)                       | 0 clears it; 1 checks again
        move.b  #1,(%a0)
        move.b  #1,(ERR_DIRTY).w            | redraw (the map may change)
        move.l  8(%sp),%d0                  | the A0 it interrupted: about where
        bsr     pb_mark                     | the test was reading
nm_kbd: btst    #3,SYSFLAG                  | the keyboard too (the NMI is taken on
        bne.s   nm_ret                      | an edge, so a source left pending
                                            | blocks it); no keyboard: not ours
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
        addq.l  #1,(SPURIOUS).w             | someone else at this level: if it keeps
        cmpi.l  #10000,(SPURIOUS).w         | on, give up and poll instead
        bcs.s   si_ret
        clr.b   3(%a0)                      | card interrupts off
        move.w  #0x2700,(SR_RUN).w
        ori.w   #0x0700,16(%sp)             | return with interrupts masked
        bra.s   si_ret
si_dat: clr.l   (SPURIOUS).w                | only a run of strays counts
si_lp:  move.b  0x11(%a0),%d1
        moveq   #0,%d0
        move.b  RX_HEAD,%d0
        lea     RXBUF,%a1
        move.b  %d1,0(%a1,%d0.w)
        addq.b  #1,%d0
        andi.b  #RXMASK,%d0
        cmp.b   RX_TAIL,%d0
        beq.s   si_nx                       | ring full: drop it
        move.b  %d0,(RX_HEAD).w
si_nx:  btst    #0,0x1B(%a0)
        bne.s   si_lp
si_ret: movem.l (%sp)+,%d0-%d1/%a0-%a1
        rte

| any other card interrupting (levels 1-6): mask its level from now on, in
| the SR it returns to and in SR_RUN, rather than stop (serial input then
| comes by polling if the serial card's level is masked too)
irq_oth:
        movem.l %d0-%d1,-(%sp)
        move.w  14(%sp),%d0                 | format/offset word: vector * 4
        andi.w  #0x0FFF,%d0
        lsr.w   #2,%d0
        subi.w  #24,%d0                     | the level
        lsl.w   #8,%d0
        andi.w  #0xF8FF,8(%sp)
        or.w    %d0,8(%sp)
        move.w  SR_RUN,%d1
        andi.w  #0x0700,%d1
        cmp.w   %d1,%d0
        bls.s   io_ret
        andi.w  #0xF8FF,(SR_RUN).w
        or.w    %d0,(SR_RUN).w
io_ret: movem.l (%sp)+,%d0-%d1
        rte

| ---- a board's first error with no bits to show (a parity error or a bus
| error): flag it, so it gets a board line, and its lines go to serial.
| D0 = address (uses D0-D1/A0) ----
pb_mark:
        sub.l   BB_BASE,%d0
        moveq   #BB_SHIFT,%d1
        lsr.l   %d1,%d0
        cmpi.l  #BB_N,%d0
        bcc.s   pm_ret
        lea     PBTAB,%a0
        adda.w  %d0,%a0
        tst.b   (%a0)
        bne.s   pm_ret
        st      (%a0)
        addq.b  #1,(BB_DIRTY).w
pm_ret: rts

exc_bus:
        move.l  PROBE_SP,%d0
        beq.s   eb_real
        movea.l %d0,%sp                     | probe fault: unwind to probe's caller
        clr.l   (PROBE_SP).w
        moveq   #1,%d0
        rts
eb_real:                                    | in the range a test is on: the RAM
        tst.l   (TEST_SP).w                 | didn't answer.  A memory error: count
        beq.s   eb_stop                     | it, and go on with the next range
        move.l  10(%sp),%d0                 | (the rest of this pass is skipped)
        andi.w  #0xFFFC,%d0                 | the long (the second word may fail)
        cmp.l   SEG_S,%d0
        bcs.s   eb_stop
        cmp.l   SEG_E,%d0
        bcc.s   eb_stop
        movea.l %d0,%a0
        addq.l  #1,%a0                      | logged with bit 0 of the address
        moveq   #0,%d1                      | set: "bus error", no bits
        moveq   #0,%d2
        bsr     note_err
        bsr     pb_mark
        movea.l TEST_SP,%sp
        bra     t_rnx
eb_stop:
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
        st      (STOPPED).w                 | from here F does nothing
        movea.l %a0,%a3
        tst.b   (PRINT_FLAG).w              | fault inside the print routine: don't recurse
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
        bsr     say_ser
        bsr     msg_line                    | exception line: above the clock
        bsr     stat_pad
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
        .balign 2
s_estk:   .asciz "stack overflow"
s_clknc:  .asciz "No clock"
s_clknr:  .asciz "Clock not responding"
s_clkbad: .asciz "Clock not set (raw "
s_clkset: .asciz "Clock set"
s_at:     .asciz " at "
s_cyc:    .asciz "Cycle "
s_tst:    .asciz "  Test "
s_step:   .asciz "  step "
s_stkw:   .asciz "  WARNING: stack "
s_rng:    .asciz "  segment "
s_of2:    .asciz "/2"

s_noerr:  .asciz "No errors"
s_bb:     .asciz "Board "
s_more:   .asciz " ..."
s_all:    .asciz "all"
s_err1:   .asciz "Error "
s_err1s:  .asciz "Err "
s_exps:   .asciz " exp "
s_crcc:   .asciz "Program CRC BAD in cycle "
s_crcr:   .asciz ": read "
s_exp:    .asciz " expected "
s_got:    .asciz " got "
s_rebt:   .asciz "Rebooting"
s_exc:    .asciz "Exc: "
s_bus:    .ascii " "
s_ebus:   .asciz "bus error"
s_eaddr:  .asciz "address error"
s_eill:   .asciz "illegal instr"
s_eoth:   .asciz "other"
s_pc:     .asciz "  PC "
s_fa:     .asciz "  address "

| test names; a first byte of 1 stands for s_tpa, 2 for s_tpm
s_tpa:    .asciz "Address test, "
s_tpm:    .asciz "Moving inversions, "
n_t0:     .asciz "\001walking ones"
n_t1:     .asciz "\001own address"
n_t2:     .asciz "\002ones & zeros"
n_t3:     .asciz "\0028-bit pattern"
n_t4:     .asciz "\002random pattern"
n_t5:     .asciz "Block move, 64 moves"
n_t6:     .asciz "Random number sequence"
n_t7:     .asciz "Hammer test"


| CRC-32 of the image from _start to here, written in by the Makefile
        .balign 4
img_crc: .long  0

| variables and stack follow the code (see VARS); nothing is loaded there
        .balign 16
code_end:
