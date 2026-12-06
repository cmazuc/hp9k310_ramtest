AS      = m68k-linux-gnu-as
LD      = m68k-linux-gnu-ld
OBJDUMP = m68k-linux-gnu-objdump
PYTHON  = python3

NM      = m68k-linux-gnu-nm
OBJCOPY = m68k-linux-gnu-objcopy

LOAD    = 0xFFF80000
RAMTOP  = 0xFFFFF000
SRC     = ramtest.s
SIZEELF = ramtest.size.elf
ELF     = ramtest.elf
OBJ     = ramtest.o
BIN     = ramtest.bin
IMAGE   = SYS_RTEST
BOOTDIR = /var/lib/rbootd

.PHONY: all install clean dump

all: $(IMAGE)

$(OBJ): $(SRC)
	$(AS) -m68010 $< -o $@

# The boot ROM loads the image at LOAD; it copies itself up to where it is linked:
# as high as fits below RAMTOP (code, variables and stack, from STACK_TOP when
# linked at 0), 16-byte aligned.
$(BIN): $(OBJ)
	$(LD) -Ttext=0 -e _start $< -o $(SIZEELF)
	@top=$$($(NM) $(SIZEELF) | awk '$$3 == "STACK_TOP" { print $$1 }'); \
	base=$$(printf '0x%X' $$(( ($(RAMTOP) - 0x$$top) & ~15 ))); \
	$(LD) -Ttext=$$base -e _start $< -o $(ELF); \
	start=$$($(NM) $(ELF) | awk '$$3 == "_start" { print $$1 }'); \
	end=$$($(NM) $(ELF) | awk '$$3 == "STACK_TOP" { print $$1 }'); \
	echo "$(BIN): runs at $$start-$$end"; \
	if [ $$(( 0x$$start != $$base || 0x$$end > $(RAMTOP) )) = 1 ]; then \
		echo "$(BIN): not placed at $$base below $(RAMTOP)"; exit 1; fi; \
	$(OBJCOPY) -O binary $(ELF) $@

$(IMAGE): $(BIN) make_lif.py
	$(PYTHON) make_lif.py $(BIN) $(IMAGE) $(LOAD)

dump: $(OBJ)
	$(OBJDUMP) -d -m68010 $<

install: $(BOOTDIR)/$(IMAGE)

# real file target: only runs when $(IMAGE) is newer than the installed copy
$(BOOTDIR)/$(IMAGE): $(IMAGE)
	sudo install -D -m 644 $< $@

clean:
	rm -f $(OBJ) $(SIZEELF) $(ELF) $(BIN) $(IMAGE)
