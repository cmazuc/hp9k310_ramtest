AS      = m68k-linux-gnu-as
LD      = m68k-linux-gnu-ld
OBJDUMP = m68k-linux-gnu-objdump
PYTHON  = python3

NM      = m68k-linux-gnu-nm
OBJCOPY = m68k-linux-gnu-objcopy

LOAD    = 0xFFF80000
RAMTOP  = 0xFFFFF000
SHORTMIN = 0xFFFF8000 # lowest address a sign-extended 16-bit absolute reaches
SRC     = ramtest.s
SIZEELF = ramtest.size.elf
ELF     = ramtest.elf
OBJ     = ramtest.o
BIN     = ramtest.bin
IMAGE   = SYS_RTEST
BOOTDIR = /var/lib/rbootd

.PHONY: all install clean dump FORCE

all: $(IMAGE)

$(OBJ): $(SRC) version.inc
	$(AS) -m68010 $< -o $@

# the commit in the banner, "+" when the tree has changes since; rewritten
# only when it changes, so an unchanged tree doesn't rebuild
version.inc: FORCE
	@v=$$(git describe --always --dirty=+ 2>/dev/null || echo unknown); \
	line=".ascii \"$$v\""; \
	[ "$$(cat $@ 2>/dev/null)" = "$$line" ] || echo "$$line" > $@

FORCE:

# The boot ROM loads the image at LOAD; it copies itself up to where it is linked:
# as high as fits below RAMTOP (code, variables and stack, from STACK_TOP when
# linked at 0), 16-byte aligned.  Then the CRC-32 of the image up to img_crc
# goes in there, for the program to check its copy against at start-up.
$(BIN): $(OBJ) crc_patch.py
	$(LD) -Ttext=0 -e _start $< -o $(SIZEELF)
	@top=$$($(NM) $(SIZEELF) | awk '$$3 == "STACK_TOP" { print $$1 }'); \
	base=$$(printf '0x%X' $$(( ($(RAMTOP) - 0x$$top) & ~15 ))); \
	$(LD) -Ttext=$$base -e _start $< -o $(ELF); \
	start=$$($(NM) $(ELF) | awk '$$3 == "_start" { print $$1 }'); \
	end=$$($(NM) $(ELF) | awk '$$3 == "STACK_TOP" { print $$1 }'); \
	echo "$(BIN): commit $$(sed 's/^\.ascii "\(.*\)"$$/\1/' version.inc)"; \
	echo "$(BIN): runs at $$start-$$end"; \
	if [ $$(( 0x$$start != $$base || 0x$$end > $(RAMTOP) )) = 1 ]; then \
		echo "$(BIN): not placed at $$base below $(RAMTOP)"; exit 1; fi; \
	if [ $$(( 0x$$start < $(SHORTMIN) )) = 1 ]; then \
		echo "$(BIN): starts below $(SHORTMIN), out of reach of the code's"; \
		echo "$(BIN): 16-bit absolute addresses"; exit 1; fi; \
	$(OBJCOPY) -O binary $(ELF) $@; \
	crc=$$($(NM) $(ELF) | awk '$$3 == "img_crc" { print $$1 }'); \
	$(PYTHON) crc_patch.py $@ $$(( 0x$$crc - 0x$$start ))

$(IMAGE): $(BIN) make_lif.py
	$(PYTHON) make_lif.py $(BIN) $(IMAGE) $(LOAD)

dump: $(OBJ)
	$(OBJDUMP) -d -m68010 $<

install: $(BOOTDIR)/$(IMAGE)

# real file target: only runs when $(IMAGE) is newer than the installed copy
$(BOOTDIR)/$(IMAGE): $(IMAGE)
	sudo install -D -m 644 $< $@

clean:
	rm -f $(OBJ) $(SIZEELF) $(ELF) $(BIN) $(IMAGE) version.inc
