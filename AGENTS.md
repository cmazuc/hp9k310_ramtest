# Notes for coding agents

This project is a bare-metal RAM test for an HP 9000/310 (MC68010, 10 MHz), booted over the network by `rbootd`. See README.md for what the program does. This file covers how to work on it.

## Workflow

- **Testing:** the owner tests every build on the real 310. Don't run MAME or any other emulator.
  - Don't add notes that a change "hasn't been tested on hardware".
  - Do mention specific hardware uncertainties, such as a register meaning taken from a single source.
- **Building and installing:**
  - `make` builds the boot image `SYS_RTEST`. The owner runs `make install` (it uses sudo) themselves.
  - Check a build statically: the Makefile's "runs at" line, symbol addresses from `nm`, and `objdump -d -m68010`.
- **Keep the program small.** The program's own RAM can't be tested, so every byte of code, variables and stack is a byte of RAM left untested.
  - Remove dead code and unused variables when you find them.
  - Reuse buffers rather than adding new ones.
  - Report the new start address after each build.
  - The image is padded to 16 bytes. A saving only shows up once it moves the start address down to the next 16-byte step. To measure smaller changes, assemble a copy with the final `.balign 16` removed and read the `code_end` address.
- **Don't commit** unless asked.

## Memory layout

- **Loading:** the boot ROM loads the image at `0xFFF80000`. The code at `init` copies the program to its link address and jumps there.
- **Placement:** the Makefile links twice. The first pass measures the size up to `STACK_TOP`. The second links the program so it ends just below `RAMTOP` (`0xFFFFF000`), 16-byte aligned. The Makefile stops with an error if the placement check fails.
- **Copy stub:** code that runs before the jump must use only PC-relative or immediate addressing. gas makes references to labels in the same section PC-relative.
- **Self-check:** `crc_patch.py` (run by the Makefile after objcopy) writes the CRC-32 of the image from `_start` up to `img_crc` into `img_crc`. Right after the copy and the stack fill, `init` computes the same CRC (`crc32`, bitwise, zlib's polynomial; about 0.2 s) into `crc_got`, before anything in the image is patched (the serial vector, `s_bkey`); the Program line reports it. Anything written into the image before that point breaks the check. At the end of start-up `init` also takes the CRC of `boot_end`..`img_crc` (after the serial vector is patched) into `RUN_CRC`; `crc_chk` recomputes it after every cycle (about 0.15 s) and, on a new mismatch, rewrites the Program line (`PROG_L`) and tells serial. So nothing after start-up may write into the code from `boot_end` up.
- **Program image:** start-up code (`init` and everything only it uses, from `_start` to `boot_end`), then the vector table and the rest of the code, then the variables (`VARS` = `code_end`, size `VARS_SIZE`), then a 512-byte stack.
  - The start-up block is tested once start-up is over: `HI_E` is `boot_end`. Nothing after `restart` may call or read anything in it. Put a routine or string there only if `init` is its only user, and check that no label in it is referenced from after `boot_end`.
  - The whole stack is filled with `STK_MAGIC` at start-up. The bottom 16 bytes are checked before each test, and `clk_show` checks twice a second with `stk_used`: the most bytes ever used, found by scanning up from `STACK_BOT` for the first long that changed. From `STK_WARN` (3/4) the clock line ends, flush right, with `WARNING: stack N/512`, and the first one goes to serial (`STK_WARNED`); below that nothing is shown.
  - The stack was 1 KB until the owner measured a peak of 292 bytes with a failing card (errors, parity NMIs and ROM prints included); it is now 512. The exception path also calls the ROM's print routine, from wherever the fault happened, so keep a margin above the measured peak.
- **Ranges tested:** `RANGES` holds two, set once at startup; the test loop runs each test over each non-empty one, copying it to `SEG_S`/`SEG_E`, and `RANGE` says which.
  - `LO_S`–`LO_E`: from the real bottom of RAM up to the ROM's variable block (`SVB`). Empty unless the ROM's RAM test failed: it then moves its variables, and the bottom of memory, to the next 64 KB boundary above the failure (`lram_init` in the ROM listing). The real bottom is found by `badaddr` reads in 256 KB steps (`RAM_STEP`) down to `RAM_MIN`, before parity checking is on.
  - `HI_S`–`HI_E`: from the lowest free RAM to `boot_end`, through the start-up code.
  - Not tested:
    - the ROM's variable block, from `SVB` to the lowest free RAM (about 188 bytes);
    - the program from `boot_end` up;
    - the ROM's system area from `0xFFFFF000` up.
- **Addresses:** the 68010 has a 24-bit address bus, so `FFxxxxxx` reaches RAM at `0x800000`–`0xFFFFFF`, the 8 MB RAM window. A 2 MB board fills `FFE00000`–`FFFFFFFF`.
- **Short absolute addresses:** the whole program sits above `0xFFFF8000`, so operands that name its own labels and variables are written `(NAME).w`: a sign-extended 16-bit absolute, 2 bytes shorter than the 4-byte form gas picks for a relocatable symbol (it uses PC-relative only for source operands). Likewise `movea.w`/`cmpa.w #label,%aN`. `ld` truncates these without a warning, so the Makefile stops if `_start` falls below `SHORTMIN`. Write new references the same way; the copy stub before the jump still uses only PC-relative and immediate addressing.
- **RAM modules:** the 310 uses 1 MB modules, so the bad-bits table has one entry per megabyte (`BB_SHIFT` 20, `BB_N` 8), and a board line names the megabyte by its top address. Card switch settings and the CPU board's megabyte are not shown: the CPU board's RAM auto-locates below the cards or into a gap between them (98561-90030), and telling it apart by read timing (400 ns on board vs about 620 ns for DIO cards, per the processor board doc) proved unreliable on hardware. A bit-mapped RAM map was also tried and removed at the owner's request; the internal display is a Topcat (IDs `0x39`/`0x02`, frame buffer `0x200000`, plain CPU pixel writes work).
- **Exception vectors:** a 64-entry table at `boot_end`, used through the vector base register. Entries 0 and 1 are never used. Only vectors 0–63 exist. The autovectors for levels 1–6 (25–30) go to `irq_oth`, which masks that level from then on (in the stacked SR and in `SR_RUN`) instead of stopping; `try_sc` then points the serial card's level at `ser_isr`. The NMI handler checks the keyboard after a parity error as well, since level 7 is taken on an edge and a source left pending would block every later NMI. The ROM starts the image at its first byte, which is `init`.
- **Version:** the banner ends with the git commit from `git describe --always --dirty=+`, which the Makefile writes to `version.inc` (ignored by git). A `+` means the tree had uncommitted changes. On screen the commit sits flush right on line 0, in the last column too, and is left out when it doesn't fit after the banner with a space between, as on 50 columns. On serial it gets its own line after the banner.
- **Strings:** they sit in RAM with the code, so the code can patch them in place. The serial banner swaps "Reset" for "Space" this way, which needs `s_bkey` at an even address.

## Hardware facts we rely on

| What | Where | Notes |
|---|---|---|
| LEDs | write `0x1FFFF` | Active low; the `LEDW` macro inverts the value. |
| 6840 timer | `0x5F8001/03/0D/0F` | Timer 3 free-runs at the clock ÷ 8 with no interrupt, and is calibrated against the delay loop. MAME says it's clocked at 250 kHz, on IRQ 6. |
| Keyboard controller (8041/8042) | `0x428000`, data +1, status/command +3 | Must be unmasked with command `0x5C`. Keyboard Reset arrives as a level 7 NMI; bit 2 of `0x478005` says the keyboard raised it. |
| DIO cards | `0x600000 + sc × 0x10000`, ID register at +1 | 98626/98644 serial ID is `0x02`/`0x42`, possibly with the remote bit set. |
| Lowest free RAM | `0xFFFFFDCE` | The ROM's scratch area lies below it. |
| `SYSFLAG` | `0xFFFFFED2` | b0 set = 80 columns (confirmed on hardware), b3 no keyboard, b5 no internal HP-IB, b6 high-res CRT. |
| `SYSFLAG2` | `0xFFFFFEDA` | b2 = 68000 |
| RAM parity control | `0x5B0001` | From the 310 processor board doc only. Write 1 to check parity on all RAM that has it, 0 to stop and clear a pending error. A parity error holds NMI (level 7) until cleared; reading the register bus-errors unless one is pending. Writing `2` forces bad parity on writes; start-up uses it (after `mm_end`) to check one word per tested megabyte: write it with `2`, write `1`, read it, and the NMI handler's `pb_mark` must have marked that board in `PBTAB`, which is then cleared. Confirmed on hardware: all 4 MB of the owner's 310 raised the NMI. Unconfirmed: whether `2` also turns checking off, and whether it forces both bytes of a word. |
| System variable pointer | `0xFFFFFED4` | F_AREA; display height is the word at +`0x52`. |

**Clock:** an MSM58321 behind its own 8042 at `0x420000`, using the same data/command offsets as the keyboard controller. The protocol comes from NetBSD's `sys/arch/hp300/dev/rtc.c` only:
- send command `0xE0` followed by the register number as a data byte;
- send command `0xC3`, then take the first byte whose status high nibble is 4;
- there are 13 single-digit registers, seconds first.
- to write a register: command `0xE0` with the data byte `(digit << 4) | register`, then command `0xC2`, then read back as above (`rtc_writereg`). `ck_all` does this when D5 is negative; `rtc_write` writes 13 digits.
- at start-up, a clock that answers but holds no valid time is set to `ck_epoch`, 1970-01-01 00:00:00 with the 24-hour bit (`0x8` in register 5). Unconfirmed: whether day of week 0 is Sunday (1970-01-01 is set as 4, Thursday), what the leap-year bits (2-3 of register 8) mean (set to 0), and whether the chip needs stopping before a write.

An earlier probe sent `0xE0 + reg` as one command and read `8080…`. The boot ROM's battery routines are for the Series 200 battery card at `0x458000`, not this clock.

**MAME's 310 map** (`src/mame/hp/hp9k_3xx.cpp`) matches the addresses above. It doesn't emulate the clock or HIL directly; HIL is a DIO card in slot 0.

## Boot ROM routines

The jump table is at `0x120`–`0x1C8`. Documentation is in `../bootrom_asm/revC1/guide.txt` and the full listing in `../bootrom_asm/pr/BOOTROM1.UX`.

**In use:**
- `0x150` CRTMSG: D0 = screen line, A0 = string. It needs the ROM's system area intact.

**Available but unused:**
- `0x1A8` BIN_TO_DEC: signed, destroys D0–D6.
- `0x1AC` PNT8HEX: 8 hex digits, destroys D0–D2.
- `0x148` CRTCLEAR and `0x14C` CRTBLANK.
- `0x1A4` REQ_REBOOT.
- `0x1C8` BEEP (the start beep was removed): D2 = tone << 8 | duration, and it destroys D0–D2.
  - Duration counts up to 256 in 10 ms ticks, so `0xF6` is 0.1 s.
  - Tone × about 81.38 Hz. That step size comes from HP BASIC and is unconfirmed on this machine.
  - The ROM waits on the keyboard with no timeout, so skip the call when `SYSFLAG` bit 3 is set.

**Don't use:** the keyboard, floppy, file and battery entries. The guide says they're unsupported on the 300 series or not recommended.

## Screen and output conventions

- **Line numbering:** the banner is on line 0 and the start-up report starts on line 1. The clock is on the last line, `CLK_L`, which is the ROM's display height (word at F_AREA+`0x52`) minus 1, or 23 if that looks wrong. CRTMSG counts lines from 0. `clk_tick` redraws the clock line every half second from `poll_led` and `one_sec`, a stack warning at its right if due; with no clock it still runs and shows why (`CLK_MSG`). `STAT_L` is the first line after the report. Then:
  - `+1` and down: failing boards (`bb_show`, from D7, returning the next line in D7, kept in `BB_NEXT`), one per 1 MB, each named by top address, then its bad bits; they stop 2 lines short of `msg_line`, and are redrawn only when they gain bits (`BB_DIRTY`) or after `restart`; they are left out when `msg_line` is under 3. `BB_DIRTY` is a count: `note_err` and the NMI add to it, and `bb_show` subtracts what it saw on entry, so a parity NMI during its slow prints isn't lost;
  - from there down to `msg_line` (the line above the clock, `CLK_L` - 1): the latest errors, one a line, scrolling (`err_show`, from the `ELOG` ring of the last `ELOG_N`, 12 bytes each). Redrawn, padded, when the first line moves (`EL_LINE`; `restart` sets it to -1 after clearing), and for new errors at most once a second (`EL_DRAWN`, `EL_T0`), unpadded and skipping blank lines, since a line then only gets a longer one. The latest error goes to serial at the same time;
  - a bus error whose fault address is in `SEG_S`..`SEG_E` while a test runs (`TEST_SP` nonzero, the SP at the test's `jsr`) is a memory error: `exc_bus` calls `note_err` with bit 0 of the address set and no bits, which `err_fmt` shows as `bus error`; `pb_mark` flags its board, as for a parity error; then SP goes back to `TEST_SP` and the loop goes on at `t_rnx`.
  - exceptions and "Rebooting" overwrite `msg_line`, the last error line, and the program stops there. After an exception (`STOPPED`) F does nothing; only a reboot gets out.
  - `msg_line` is never below the line above the clock. `sayl` stops putting start-up lines on screen (serial still gets them) once only 2 lines are left above the clock, so `STAT_L` is at most `CLK_L` - 2.
- **Redraw cost:** the ROM's CRTMSG draws text slowly, so `show_status` draws only what changed: the status line when its test, range or step changes (the same check as serial, `SER_LAST`), board lines as above, error lines at most once a second.
- **Line width:** `SCRW` is 79 or 49. Lines are padded and cut to that width by `pad`, or only cut by `cut`; serial gets them whole. On 50 columns error lines use the short form `Err N at A exp E got G` (on serial too), which fits up to 7-digit error numbers.
- **Serial input:** `ser_isr` fills `RXBUF` by interrupt; `poll_keys` takes from it, then also reads the UART directly (with interrupts masked for the read), so a key still gets through if the interrupt never came. `con_print` restores SR after the ROM's print routine, which masks interrupts per character. `pk_ch` also takes `t NNNN` and CR or LF (state in `TS_ST`, the number in `TS_VAL`, overflow drops it); `ts_set` turns the Unix time into the 13 clock digits in `BUF2` (years 1970-2069, every fourth a leap year, leap-year bits 0 as for `ck_epoch`, day of week 0 = Sunday), writes them with `ck_all`, then calls `clk_show` and says `Clock set`. It does nothing unless `CLK_ST` is set, because `ck_all` bus-errors with no clock fitted.
- **Serial:** 9600 8N1. Each line starts with `YYYY-MM-DD HH:MM:SS ` from the last clock read, when the clock gives a valid time. Serial gets a line only when it changes: a new test, range or step, the latest error when the count has changed (from `err_show`, so at most once a second; sending every error at 9600 baud was too slow), and the board lines: all of them from `bb_show` when `BB_DIRTY` was set (A4 bit 0 serial, bit 1 screen), and from `bb_ser` at the start of each cycle (serial only, no line limit).
- **Test numbers:** shown from 1, as "Test n/N", where N is 2 in quick mode and `NTESTS` in full. `NTESTS` is counted from `testtab` at assembly time.
- **Tests and the bus:** the 68010's data bus is 16 bits wide, so a long is two word cycles (`a`, then `a+2`) and bytes are picked by UDS/LDS, not A0. Patterns therefore give the two words of a long different values where it matters (the walk's `0x5555AAAA`, test 4's inverted high byte), own address writes its complement a byte at a time (0, 1, 3, 2) to catch a stuck byte strobe, and the walk's base is aligned to a power of two so each position flips one address line.
- **Test names:** a first byte of `\001` stands for "Address test, " and `\002` for "Moving inversions, ".
- **Card names:** names in `cardtab` leave out "HP98", which is printed once in front.

## Assembler gotchas (GNU as, `-m68010`)

- `|` starts a comment, so write `+` in expressions, not `|`.
- The 68010 has no absolute-plus-index addressing. Load the base into an address register and use `0(%aN,%dN.w)`.
- gas doesn't realign code after odd-length data. Put `.balign 2` after any `.byte` table that sits between routines, or the code after it lands at odd addresses and the first call is an address error (before the vector base is set, the ROM reports `UNEXPECTED USE OF FFFFFFF4`). To check, list the odd addresses in `nm`: only strings and byte variables should be there.
- Short branches (`.s`) go out of range as code grows. Change them to `.w` when the assembler complains.
- Use unique label prefixes per routine. Prefixes in use include `bf_`, `bk_`, `ck_`, `cf_`, `ss_`, `hw_`, `tm_`.
- An `.equ` chained through forward references can resolve wrongly. Define it directly from a label instead, as `IMG_END` is.
