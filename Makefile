# laravel-asm build. GNU as and ld are the reference toolchain (they run in the dev container:
# ./armtisan build). Two link passes: the second embeds a symbol table so backtraces have names.

AS      ?= as
LD      ?= ld
NM      ?= nm
ASFLAGS ?= -I .

SRCS  := $(shell find framework/src app routes database -name '*.s' | sort)
OBJS  := $(SRCS:%.s=build/obj/%.o)
DEPS  := $(wildcard framework/include/*.inc) $(shell find app/Models -name '*.s')
VIEWS := $(shell find resources/views -name '*.blade.html' | sort)

all: build/armtisan

# Make cannot see a deleted source file; this stamp changes whenever the file list does.
build/sources: FORCE
	@mkdir -p build
	@echo '$(SRCS) $(VIEWS)' | cmp -s - $@ || echo '$(SRCS) $(VIEWS)' > $@

build/armtisan: $(OBJS) build/obj/views.o build/obj/symbols.o build/sources
	$(LD) -static -o $@ $(OBJS) build/obj/views.o build/obj/symbols.o
	@size=$$(wc -c < $@); echo "  BUILT  build/armtisan ($$size bytes)"

build/obj/%.o: %.s $(DEPS)
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<

build/views.s: $(VIEWS) tools/views.sh build/sources
	@mkdir -p build
	sh tools/views.sh $(VIEWS) > $@

build/obj/views.o: build/views.s framework/include/bti.inc
	$(AS) $(ASFLAGS) -o $@ $<

build/obj/symbols-empty.o: tools/symbols-empty.s framework/include/bti.inc
	@mkdir -p build/obj
	$(AS) $(ASFLAGS) -o $@ $<

build/symbols.s: $(OBJS) build/obj/views.o build/obj/symbols-empty.o tools/symbols.sh build/sources
	$(LD) -static -o build/pass1 $(OBJS) build/obj/views.o build/obj/symbols-empty.o
	$(NM) -n build/pass1 | sh tools/symbols.sh > $@

build/obj/symbols.o: build/symbols.s
	$(AS) $(ASFLAGS) -o $@ $<

.PHONY: all FORCE
FORCE:
