# ramtest: memory test for the HP 9000/310

This is a bare-metal RAM test for the HP 9000/310 (MC68010). The machine boots it over the network from `rbootd`. It runs straight on the hardware, with no operating system. It tests all free RAM in a loop forever and reports errors on the screen, on a serial terminal and on the front-panel LEDs.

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
- **What gets tested:** one range, from the lowest free RAM up to the start of the program.
- **What doesn't:** the program itself (code, variables and stack, about 8 KB), and the boot ROM's system area at `0xFFFFF000` and above.
- **Start-up report:** shows the CPU, display, I/O cards and serial port. The Memory line shows the RAM size and the tested range, and the Program line shows the range the program occupies.

### Modes

- **Quick** (the default) runs tests 1 and 2 only.
- **Full** runs all 8 tests. To switch, press **F** on the keyboard or type `f` on the serial line. This restarts from test 1 and keeps the errors found so far.

Each pass through the tests is one cycle. Cycles repeat until you reboot.

### Rebooting

Press **Reset** on the keyboard, or send a **space** on the serial line.

### Output

The screen shows the start-up report, then these lines:

```
Cycle N  Test T/N [name]  step S/N
No errors | Errors: N  Last: T at ADDRESS expected X got Y
Bad bits: BLOCK w0:D3,D7 w2:D4 ...
Exc: ...
```

- **Serial:** if a 98626 or 98644 serial card is present, output also goes there at 9600 8N1. Serial gets a new line only when something changes: a new test or step, a new error count, or new bad bits.
- **Bad bits:** for each 128 KB block that has had errors, this line lists every data bit that has ever failed. `w0` is the 16-bit word at a long's address, which is bits 31-16 of the values shown. `w2` is the word 2 bytes above it, bits 15-0. `Dn` is the bit within that word. Together, the block and bit narrow a fault down to one bank and one data line, which you can map to a chip using the board layout.
- **LEDs before any error:** they show progress through the RAM.
- **LEDs after an error:** they cycle through the failed addresses (up to 16), one byte a second: bits 7-0, then 15-8, then 23-16, then dark. When a new address fails for the first time, the test pauses while that address is shown once.

## The tests

| # | Name | What it does |
|---|------|--------------|
| 1 | Address test, walking ones | Writes a pattern at the base address and at base + 4, 8, 16, 32 and so on. It flips each of those locations in turn and checks that none of the others changed. This finds address lines that are stuck or shorted together. Runs with `0x55555555`, then `0xAAAAAAAA`. |
| 2 | Address test, own address | Writes every long with its own address, then checks it and writes the complement, then checks the complement. This finds addressing faults in all of RAM, where two addresses reach the same cells. |
| 3 | Moving inversions, ones & zeros | Fills RAM with a pattern. Going up through memory, it checks each long and writes its inverse. Going back down, it checks the inverse and writes the pattern back. Runs with all zeros, then all ones. This finds cells that are stuck and cells that change when a neighbor is written (coupling faults). |
| 4 | Moving inversions, 8-bit pattern | The same as test 3, with `0x01010101` shifted left by 0 to 7. That walks a 1 through each bit of every byte, and the inversion pass walks a 0. |
| 5 | Moving inversions, random pattern | The same as test 3, with two random patterns. |
| 6 | Block move, 64 moves | Fills the lower half of RAM with shifting patterns and the upper half with their complement. It then copies each half over the other 64 times in 32-byte blocks, and checks both halves. This stresses the memory with long runs of back-to-back reads and writes. |
| 7 | Random number sequence | Fills RAM from a random-number generator. It checks every long and writes the complement, then checks the complement. A new seed is used each cycle. |
| 8 | Hammer test | Fills RAM, then reads pairs of addresses 32 KB apart 10,000 times each, for pairs spread across all of RAM. It then checks that nothing changed. This finds cells that lose data when nearby rows are accessed over and over. Runs with all zeros, then all ones. |

## Exceptions

If the CPU takes an unexpected exception, the program stops and shows it under the bad-bits line, and the LEDs blink. Exceptions include a bus error, an address error, an illegal instruction, or the stack overflowing its 1 KB. The address of the failing instruction (PC) is shown, plus the fault address for bus and address errors. A space on the serial line still reboots.

## Files

- `ramtest.s`: the program (GNU as, 68010)
- `make_lif.py`: wraps the binary in a LIF boot image
- `Makefile`: builds the image, placing the program at the top of RAM

## License

MIT; see [LICENSE](LICENSE).
