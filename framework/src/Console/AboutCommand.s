// framework/src/Console/AboutCommand.s
//
// php artisan about: the environment, and the CPU underneath it. EL0 may not read the ID
// registers, but Linux traps the MRS and answers with sanitised values when AT_HWCAP has
// HWCAP_CPUID. The registers and their fields come from data/id_registers.s, generated from
// Arm's machine-readable specification.

        .include "framework/include/laravel.inc"

        .set AT_HWCAP, 16
        .set AT_HWCAP2, 26
        .set HWCAP_CPUID, 11            // bit numbers, from the kernel's uapi/asm/hwcap.h
        .set HWCAP_PACA, 30
        .set HWCAP2_BTI, 17

        .set IDR_name, 0                // the layout of data/id_registers.s
        .set IDR_name_len, 8
        .set IDR_read, 16
        .set IDR_fields, 24
        .set IDR_nfields, 32
        .set IDR_SIZE, 40
        .set IDF_name, 0
        .set IDF_name_len, 8
        .set IDF_lsb, 16
        .set IDF_width, 24
        .set IDF_SIZE, 32

        .set UTS_FIELD, 65              // struct utsname: six fields of 65 bytes
        .set UTS_release, 130

        .bss
        .balign 8
utsname:        .skip 6 * UTS_FIELD

        .text

        command "about", AboutCommand_handle, "Display basic information about your application"

// section "CPU": a blank line and a green heading, dotted to the edge
        .macro  section title
        mov     w0, #'\n'
        bl      out_char
        bl      detail_begin
        out     "\033[32;1m\title\033[0m"
        bl      detail_middle
        bl      detail_end
        .endm

// row "Debug Mode": the first column. Write the second, then bl detail_end.
        .macro  row first
        bl      detail_begin
        out     "\first"
        bl      detail_middle
        .endm

controller AboutCommand_handle
        save    x19, x20
        section "Environment"
        row     "Application Name"
        bl      app_name
        bl      out_bytes
        bl      detail_end
        row     "laravel-asm Version"
        bl      app_version
        bl      out_bytes
        bl      detail_end
        row     "Architecture"
        out     "AArch64"
        bl      detail_end
        row     "PHP"
        out     "not installed"
        bl      detail_end
        row     "Environment"
        lit     x0, x1, "APP_ENV"
        bl      env
        cbnz    x0, 1f
        lit     x0, x1, "production"
1:      bl      out_bytes
        bl      detail_end
        row     "Debug Mode"
        bl      app_debug
        cbz     x0, 2f
        out     "\033[33;1mENABLED\033[0m"
        b       3f
2:      out     "OFF"
3:      bl      detail_end
        row     "Kernel"
        bl      out_kernel
        bl      detail_end

        section "CPU"
        mov     x0, #AT_HWCAP
        bl      getauxval
        tbz     x0, #HWCAP_CPUID, 4f
        bl      about_cpu
        b       5f
4:      row     "ID registers"
        out     "hidden (the kernel does not set HWCAP_CPUID)"
        bl      detail_end

5:      section "Security"
        bl      about_security
        mov     w0, #'\n'
        bl      out_char
        mov     x0, #0
        restore x19, x20
        ret_fn

// about_cpu(): MIDR_EL1 decoded, then every ID register with its non-zero fields
fn about_cpu
        save    x19, x20
        save    x21, x22
        bl      read_MIDR_EL1
        mov     x19, x0
        row     "Implementer"
        ubfx    x0, x19, #24, #8
        la      x1, implementers
        la      x2, implementers_end
        bl      table_find
        cbz     x0, 1f
        bl      out_bytes
        out     " ("
        ubfx    x0, x19, #24, #8
        mov     x1, #2
        bl      out_hexn
        out     ")"
        b       2f
1:      ubfx    x0, x19, #24, #8
        mov     x1, #2
        bl      out_hexn
        out     " (unknown)"
2:      bl      detail_end
        row     "Part"
        ubfx    x9, x19, #24, #8        // the key: implementer << 12 | part number
        ubfx    x10, x19, #4, #12
        orr     x0, x10, x9, lsl #12
        la      x1, parts
        la      x2, parts_end
        bl      table_find
        cbz     x0, 3f
        bl      out_bytes
        out     " ("
        ubfx    x0, x19, #4, #12
        mov     x1, #3
        bl      out_hexn
        out     ")"
        b       4f
3:      ubfx    x0, x19, #4, #12
        mov     x1, #3
        bl      out_hexn
        out     " (unknown)"
4:      bl      detail_end
        row     "Revision"
        mov     w0, #'r'
        bl      out_char
        ubfx    x0, x19, #20, #4        // Variant
        bl      out_u64
        mov     w0, #'p'
        bl      out_char
        ubfx    x0, x19, #0, #4         // Revision
        bl      out_u64
        bl      detail_end

        la      x20, id_registers
        la      x21, id_registers_end
5:      cmp     x20, x21
        b.hs    9f
        ldr     x9, [x20, #IDR_read]
        blr     x9
        mov     x22, x0
        bl      detail_begin
        ldr     x0, [x20, #IDR_name]
        ldr     x1, [x20, #IDR_name_len]
        bl      out_bytes
        bl      detail_middle
        mov     x0, x22
        mov     x1, #16
        bl      out_hexn
        bl      detail_end
        mov     x0, x22
        mov     x1, x20
        bl      out_fields
        add     x20, x20, #IDR_SIZE
        b       5b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// out_fields(x0 value, x1 register): "    AES=2 SHA1=1 SHA2=2 ...", wrapped at the console width.
// Fields up to four bits wide print in decimal, wider ones (Implementer, PartNum) in hex.
fn out_fields
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        ldr     x20, [x1, #IDR_fields]
        ldr     x21, [x1, #IDR_nfields]
        mov     x22, #0                 // the column; 0 while the line is empty
        bl      console_width
        mov     x26, x0
1:      cbz     x21, 8f
        ldr     x9, [x20, #IDF_lsb]
        ldr     x25, [x20, #IDF_width]
        lsr     x23, x19, x9
        mov     x10, #1
        lsl     x10, x10, x25
        sub     x10, x10, #1
        and     x23, x23, x10           // the field's value
        cbz     x23, 7f
        ldr     x24, [x20, #IDF_name_len]
        add     x24, x24, #1            // name=
        cmp     x25, #4
        b.hi    2f
        cmp     x23, #10
        cinc    x24, x24, hs
        add     x24, x24, #1
        b       3f
2:      add     x9, x25, #3
        add     x24, x24, x9, lsr #2
        add     x24, x24, #2            // 0x
3:      cbz     x22, 4f
        add     x9, x22, x24
        add     x9, x9, #1
        cmp     x9, x26
        b.ls    5f
        mov     w0, #'\n'
        bl      out_char
4:      mov     x0, #4
        bl      out_spaces
        mov     x22, #4
        b       6f
5:      mov     w0, #' '
        bl      out_char
        add     x22, x22, #1
6:      add     x22, x22, x24
        ldr     x0, [x20, #IDF_name]
        ldr     x1, [x20, #IDF_name_len]
        bl      out_bytes
        mov     w0, #'='
        bl      out_char
        mov     x0, x23
        cmp     x25, #4
        b.hi    61f
        bl      out_u64
        b       7f
61:     add     x1, x25, #3
        lsr     x1, x1, #2
        bl      out_hexn
7:      add     x20, x20, #IDF_SIZE
        sub     x21, x21, #1
        b       1b
8:      cbz     x22, 9f
        mov     w0, #'\n'
        bl      out_char
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// about_security(): pointer authentication and BTI, from the ID registers when the kernel
// shows them, from the hwcaps when it does not
fn about_security
        save    x19, x20
        save    x21, x22
        mov     x0, #AT_HWCAP
        bl      getauxval
        mov     x19, x0
        mov     x0, #AT_HWCAP2
        bl      getauxval
        mov     x20, x0

        row     "Pointer authentication"
        tbz     x19, #HWCAP_CPUID, 3f
        bl      read_ID_AA64ISAR1_EL1
        mov     x21, x0
        bl      read_ID_AA64ISAR2_EL1
        mov     x22, x0
        ubfx    x9, x21, #4, #4         // ID_AA64ISAR1_EL1.APA
        cbz     x9, 1f
        out     "active (QARMA5)"
        b       5f
1:      ubfx    x9, x22, #12, #4        // ID_AA64ISAR2_EL1.APA3
        cbz     x9, 2f
        out     "active (QARMA3)"
        b       5f
2:      ubfx    x9, x21, #8, #4         // ID_AA64ISAR1_EL1.API
        cbz     x9, 4f
        out     "active (IMPLEMENTATION DEFINED algorithm)"
        b       5f
3:      tbz     x19, #HWCAP_PACA, 4f
        out     "active (HWCAP_PACA)"
        b       5f
4:      out     "not available (security is a production feature)"
5:      bl      detail_end

        row     "Branch protection (BTI)"
        tbz     x19, #HWCAP_CPUID, 6f
        bl      read_ID_AA64PFR1_EL1
        ubfx    x9, x0, #0, #4          // ID_AA64PFR1_EL1.BT
        cbz     x9, 7f
        b       61f
6:      tbz     x20, #HWCAP2_BTI, 7f
61:     bl      bti_enforced            // the CPU has it: did the kernel guard our pages?
        cbz     x0, 62f
        out     "enforced (a route can only lead to a bti j)"
        b       8f
62:     out     "available, not enforced (the kernel did not guard this binary's pages)"
        b       8f
7:      out     "not available (security is a production feature)"
8:      bl      detail_end
        restore x21, x22
        restore x19, x20
        ret_fn

// out_kernel(): "Linux 6.8.0-1012-aws", from uname(2)
fn out_kernel
        la      x0, utsname
        syscall SYS_uname
        cbnz    x0, 9f
        la      x0, utsname
        mov     x1, #UTS_FIELD
        bl      strnlen
        mov     x1, x0
        la      x0, utsname
        bl      out_bytes
        mov     w0, #' '
        bl      out_char
        la      x0, utsname + UTS_release
        mov     x1, #UTS_FIELD
        bl      strnlen
        mov     x1, x0
        la      x0, utsname + UTS_release
        bl      out_bytes
9:      ret_fn

// getauxval(x0 type) -> x0 value, 0 when the auxiliary vector does not have it
leaf getauxval
        la      x9, auxv
        ldr     x9, [x9]
        cbz     x9, 2f
1:      ldp     x10, x11, [x9], #16
        cbz     x10, 2f
        cmp     x10, x0
        b.ne    1b
        mov     x0, x11
        ret
2:      mov     x0, #0
        ret

// table_find(x0 key, x1 table, x2 end) -> x0, x1 the name (x0 = 0 when the key is not there)
leaf table_find
1:      cmp     x1, x2
        b.hs    2f
        ldr     x9, [x1], #24
        cmp     x9, x0
        b.ne    1b
        ldp     x0, x1, [x1, #-16]
        ret
2:      mov     x0, #0
        mov     x1, #0
        ret

// ---------------------------------------------------------------------------------------------
// Who made the CPU: MIDR_EL1.Implementer, and the part numbers of the cores people run Linux on.
// The codes are the ones the kernel's asm/cputype.h knows them by.
// ---------------------------------------------------------------------------------------------

        .macro  vendor code, name
        .pushsection .rodata.lit, "a"
.Lv\@:  .ascii  "\name"
.Lve\@:
        .popsection
        .quad   \code, .Lv\@, .Lve\@ - .Lv\@
        .endm

        .macro  part implementer, number, name
        .pushsection .rodata.lit, "a"
.Lp\@:  .ascii  "\name"
.Lpe\@:
        .popsection
        .quad   (\implementer << 12) | \number, .Lp\@, .Lpe\@ - .Lp\@
        .endm

        .section .rodata
        .balign 8
implementers:
        vendor  0x41, "Arm Limited"
        vendor  0x42, "Broadcom"
        vendor  0x43, "Cavium"
        vendor  0x46, "Fujitsu"
        vendor  0x48, "HiSilicon"
        vendor  0x4e, "NVIDIA"
        vendor  0x50, "Applied Micro"
        vendor  0x51, "Qualcomm"
        vendor  0x61, "Apple"
        vendor  0x6d, "Microsoft"
        vendor  0xc0, "Ampere"
implementers_end:

parts:
        part    0x41, 0xd03, "Cortex-A53"
        part    0x41, 0xd04, "Cortex-A35"
        part    0x41, 0xd05, "Cortex-A55"
        part    0x41, 0xd07, "Cortex-A57"
        part    0x41, 0xd08, "Cortex-A72"
        part    0x41, 0xd09, "Cortex-A73"
        part    0x41, 0xd0a, "Cortex-A75"
        part    0x41, 0xd0b, "Cortex-A76"
        part    0x41, 0xd0c, "Neoverse N1"
        part    0x41, 0xd0d, "Cortex-A77"
        part    0x41, 0xd40, "Neoverse V1"
        part    0x41, 0xd41, "Cortex-A78"
        part    0x41, 0xd44, "Cortex-X1"
        part    0x41, 0xd46, "Cortex-A510"
        part    0x41, 0xd47, "Cortex-A710"
        part    0x41, 0xd48, "Cortex-X2"
        part    0x41, 0xd49, "Neoverse N2"
        part    0x41, 0xd4a, "Neoverse E1"
        part    0x41, 0xd4b, "Cortex-A78C"
        part    0x41, 0xd4d, "Cortex-A715"
        part    0x41, 0xd4e, "Cortex-X3"
        part    0x41, 0xd4f, "Neoverse V2"
        part    0x41, 0xd80, "Cortex-A520"
        part    0x41, 0xd81, "Cortex-A720"
        part    0x41, 0xd82, "Cortex-X4"
        part    0x41, 0xd84, "Neoverse V3"
        part    0x41, 0xd85, "Cortex-X925"
        part    0x41, 0xd87, "Cortex-A725"
        part    0x41, 0xd8e, "Neoverse N3"
        part    0x61, 0x022, "M1 Icestorm"
        part    0x61, 0x023, "M1 Firestorm"
        part    0x61, 0x024, "M1 Pro Icestorm"
        part    0x61, 0x025, "M1 Pro Firestorm"
        part    0x61, 0x028, "M1 Max Icestorm"
        part    0x61, 0x029, "M1 Max Firestorm"
        part    0x61, 0x032, "M2 Blizzard"
        part    0x61, 0x033, "M2 Avalanche"
        part    0x61, 0x034, "M2 Pro Blizzard"
        part    0x61, 0x035, "M2 Pro Avalanche"
        part    0x61, 0x038, "M2 Max Blizzard"
        part    0x61, 0x039, "M2 Max Avalanche"
parts_end:
