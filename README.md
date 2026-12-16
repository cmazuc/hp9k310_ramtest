# ramtest: memory test for the HP 9000/310

This is a bare-metal RAM test for the HP 9000/310 (MC68010). The machine boots it over the network from `rbootd`. It runs straight on the hardware, with no operating system. It tests all free RAM in a loop forever and reports errors on the screen, on a serial terminal and on the front-panel LEDs.

[![The screen while testing a card with a bad D15](example_screen.png)](example_screen.mp4)

The screen while testing a 4 MB machine with a bad bit, D15, on one 1 MB board ([video](example_screen.mp4), 4x speed). It's rebuilt from a real serial log; error lines the log doesn't list are filled in along the board's pattern.

## Building and booting

Build tools:

- `m68k-linux-gnu-as`, `ld`, `nm` and `objcopy`
- `python3`

```
make            # builds SYS_RTEST (a LIF boot image)
make install    # copies it to /var/lib/rbootd (uses sudo)
```

Boot the 310 from the network and pick `SYS_RTEST` from the boot ROM's menu.

## How it works

- **Loading:** the boot ROM loads the image at `0xFFF80000`. The program then copies itself to just below `0xFFFFF000` and runs from there. The Makefile works out that address from the program's size.
- **What gets tested:** from the lowest free RAM up to the start of the program. When the boot ROM's own RAM test fails, the ROM moves the bottom of memory to just above the failure (rounded up to 64 KB) and leaves everything below out, so the bad RAM would never be tested. The program finds the real bottom by reading down in 256 KB steps until a bus error, and tests that lower range too. The start-up report says when this happens, with `Boot ROM marked FFC00000-FFE7FFFF as bad`. Each test then runs over the lower range first, and the status line shows `segment 1/2` or `segment 2/2`.
- **Parity:** if the RAM has parity, the program turns parity checking on. At start-up it checks that checking works: in each megabyte it tests, it writes one word with bad parity forced and reads it back, which must raise the parity interrupt. The start-up report then says `Parity: checked on all N MB`, or `Parity: not checked on` and the megabytes that gave no interrupt, by top address. Such a megabyte has no parity RAM, or its parity checking doesn't work. Nothing is shown unless a parity error happens. A parity error raises the level 7 interrupt. The program charges it to the board holding the address in the test's A0 register when it happened. That's where the test was reading, give or take a few bytes, so the board is very likely right but there is no bit or exact address.
- **What doesn't:** the program itself (code, variables and stack, about 7 KB; the code that only runs at start-up, about 2 KB, is tested once start-up is over), and the boot ROM's system area at `0xFFFFF000` and above.
- **Clock:** the bottom line shows the battery-backed clock's date and time, updated every half second. Serial lines start with the date and time. If the clock answers but doesn't hold a valid time at start-up, the program sets it to 1970-01-01 00:00:00 (24-hour). To set it, send `t` and a Unix timestamp over serial, ended by CR or LF, for example `t 1765800000`; the program answers `Clock set` with the new time in front. A character that doesn't fit the command cancels it and counts as ordinary input, so a space after the digits reboots.
- **Start-up report:** shows the CPU, display, I/O cards and serial port. The Memory line shows the RAM size and the tested ranges, and the Program line shows the range the program occupies after start-up. It ends with `CRC OK`, or `CRC BAD: read X expected Y`: at start-up the program reads back its own copy and checks it against a CRC-32 the Makefile stores in the image. A bad CRC means the copy in RAM differs from what was built, for example because the RAM the program sits in is faulty; the tests still run. After every cycle the program checks again, over the part that stays (from the end of the start-up code up): if that has changed since start-up, the Program line is replaced with `Program CRC BAD in cycle N: read X expected Y`, which also goes to serial.

### Modes

- **Quick** (the default) runs tests 1 and 2 only.
- **Full** runs all 8 tests. To switch, press **F** on the keyboard or type `f` on the serial line. The test running carries on, and the cycle then goes on to the other 6 tests.

Each pass through the tests is one cycle. Cycles repeat until you reboot.

### Rebooting

Press **Reset** on the keyboard, or send a **space** on the serial line.

### Output

The screen shows the start-up report, then these lines:

```
Cycle N  Test T/N [name]  step S/N  segment R/2
Board FFDFFFFF w0:D3,D7 w2:all
Board FFEFFFFF w2:D4
Error 1071 at FFE3CDAC expected FFE3CDAC got 7FE3CDAC
Error 1072 at FFE3CDBC expected FFE3CDBC got 7FE3CDBC
... down to the line above the clock
```

- **Error lines:** under the board lines, down to the line above the clock, the latest data errors, one a line: the error's number, its address, what was written and what was read. They fill the space from the top, then scroll, with the newest at the bottom; the number on the last line is the total so far. The screen keeps the last 16 and redraws them at most once a second, because the boot ROM draws text slowly; in a burst the lines jump ahead. `No errors` until the first. On a 50-column screen they read `Err N at A exp E got G`, and other lines too long for the screen are cut there (serial gets them whole). The board lines always leave at least 2 lines for them. Parity errors aren't counted or listed: a board that has had only parity errors still gets a board line, with no bits on it. An exception or `Rebooting` takes the last line.
- **Stack:** the program checks its stack use twice a second. If it ever reaches 384 of its 512 bytes, the clock line ends, flush right, with `WARNING: stack B/512` (the most used, in bytes), and the first warning also goes to serial.
- **Serial:** if a 98626 or 98644 serial card is present, output also goes there at 9600 8N1. Serial gets a new line only when something changes: a new test, range or step, the latest error when the count has changed (at most once a second, with the screen's error lines, so a burst of errors shows as a jump in the count), and the board lines: all of them whenever a board gains bits or has its first parity or bus error, and again at the start of each cycle.
- **Failing boards:** each 1 MB of RAM that has had errors gets a line, named by its top address, the way HP's troubleshooting guide names RAM boards. The line lists every data bit that has ever failed in it. `w0` is the 16-bit word at a long's address, which is bits 31-16 of the values shown. `w2` is the word 2 bytes above it, bits 15-0. `Dn` is the bit within that word, and `all` means all 16. A megabyte with only parity errors gets a line with no bits. A long list continues on the next line, indented; board lines can use the screen down to 2 lines above the clock line, and ` ...` cuts off the rest only when they are all used. Together, the address and bit narrow a fault down to one board and one data line, which you can map to a chip using the board layout.
- **LEDs before any error:** they show progress through the RAM.
- **LEDs after an error:** they cycle through the failed addresses (up to 16), one byte a second: bits 7-0, then 15-8, then 23-16, then dark. The test doesn't stop for them.

## The tests

| # | Name | What it does |
|---|------|--------------|
| 1 | Address test, walking ones | Writes a pattern at a base address and at base + 4, 8, 16, 32 and so on. The base is aligned to a power of two, so each location differs from it in exactly one address line. It flips each of those locations in turn and checks that none of the others changed. This finds address lines that are stuck or shorted together. Runs with `0x5555AAAA`, then `0xAAAA5555`: the two 16-bit words of each long differ, so a fault on A1, which picks the word, shows too. |
| 2 | Address test, own address | Writes every long with its own address, then checks it and writes the complement, then checks the complement. This finds addressing faults in all of RAM, where two addresses reach the same cells. The complement goes in one byte at a time, in the order 0, 1, 3, 2, which finds a byte strobe (UDS or LDS) or byte write enable that is stuck active: it spoils the other byte of the word. |
| 3 | Moving inversions, ones & zeros | Fills RAM with a pattern. Going up through memory, it checks each long and writes its inverse. Going back down, it checks the inverse and writes the pattern back. Runs with all zeros, then all ones. This finds cells that are stuck and cells that change when a neighbor is written (coupling faults). |
| 4 | Moving inversions, 8-bit pattern | The same as test 3, with `0x01010101` shifted left by 0 to 7 and the high byte of each word inverted (`0xFE01FE01`, `0xFD02FD02`, ...). That walks a 1 through the low byte of every word and a 0 through the high byte, and the inversion pass swaps them, so every pair of the 16 data lines carries different values in some step. |
| 5 | Moving inversions, random pattern | The same as test 3, with two random patterns. |
| 6 | Block move, 64 moves | Fills the lower half of RAM with shifting patterns and the upper half with their complement. It then copies each half over the other 64 times in 32-byte blocks, and checks both halves. This stresses the memory with long runs of back-to-back reads and writes. A bad cell's value gets copied to the same place in the other half. So when both places are wrong, the test writes each again and reads it back, and counts the one that still fails, with only the bits it gets wrong itself. If neither fails on a single write, the fault needs the copying to show, and the error is counted where it was found. |
| 7 | Random number sequence | Fills RAM from a random-number generator. It checks every long and writes the complement, then checks the complement. A new seed is used each cycle. |
| 8 | Hammer test | Fills RAM, then reads pairs of addresses 32 KB apart 10,000 times each, for pairs spread across all of RAM. It then checks that nothing changed. This finds cells that lose data when nearby rows are accessed over and over. Runs with all zeros, then all ones. |

## Exceptions

A bus error on a read or write of the RAM under test means the memory didn't answer. That counts as a memory error: it's listed as `Error N at A bus error`, its board gets a line, and the test goes on with the next range, skipping the rest of that pass.

If the CPU takes any other unexpected exception, the program stops and shows it on the line above the clock, and the LEDs blink. Exceptions include a bus error, an address error, an illegal instruction, or the stack overflowing its 512 bytes. The address of the failing instruction (PC) is shown, plus the fault address for bus and address errors. A space on the serial line, or the keyboard's Reset key, still reboots; F does nothing once the program has stopped. A card interrupting the program at a level it doesn't use doesn't stop it: that level is masked from then on.

## Files

- `ramtest.s`: the program (GNU as, 68010)
- `make_lif.py`: wraps the binary in a LIF boot image
- `Makefile`: builds the image, placing the program at the top of RAM
- `crc_patch.py`: stores the image's CRC-32 in it, for the program's self-check
- `example_screen.png`, `example_screen.mp4`: the screen while testing a failing board

## License

MIT; see [LICENSE](LICENSE).
