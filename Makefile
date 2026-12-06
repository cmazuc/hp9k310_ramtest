AS      = m68k-linux-gnu-as
LD      = m68k-linux-gnu-ld
OBJDUMP = m68k-linux-gnu-objdump
PYTHON  = python3

LOAD    = 0xFFF80000
# code must end below the variables: VARS - LOAD in ramtest.s (0xFFF83000 - 0xFFF80000)
MAXCODE = 12288
SRC     = ramtest.s
OBJ     = ramtest.o
BIN     = ramtest.bin
IMAGE   = SYS_RTEST
BOOTDIR = /var/lib/rbootd

.PHONY: all install clean dump

all: $(IMAGE)

$(OBJ): $(SRC)
	$(AS) -m68010 $< -o $@

# code has absolute refs (vector table) so it must be linked at the load address
$(BIN): $(OBJ)
	$(LD) -Ttext=$(LOAD) -e _start --oformat=binary $< -o $@
	@size=$$(stat -c %s $@); if [ $$size -gt $(MAXCODE) ]; then \
		echo "$@: $$size bytes overlaps the variables at +$(MAXCODE)"; rm -f $@; exit 1; fi

$(IMAGE): $(BIN) make_lif.py
	$(PYTHON) make_lif.py $(BIN) $(IMAGE) $(LOAD)

dump: $(OBJ)
	$(OBJDUMP) -d -m68010 $<

install: $(BOOTDIR)/$(IMAGE)

# real file target: only runs when $(IMAGE) is newer than the installed copy
$(BOOTDIR)/$(IMAGE): $(IMAGE)
	sudo install -D -m 644 $< $@

clean:
	rm -f $(OBJ) $(BIN) $(IMAGE)
