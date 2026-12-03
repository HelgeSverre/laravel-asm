// CGI variant (laravel-cobol style): lighttpd execs this per request; response goes to stdout.
        .global _start
_start: mov     x0, #1                  // stdout
        ldr     x1, =resp
        mov     x2, #resp_end - resp
        mov     x8, #64                 // write
        svc     #0
        mov     x0, #0
        mov     x8, #94                 // exit_group
        svc     #0
        .section .rodata
resp:   .ascii  "Status: 200 OK\r\nContent-Type: application/json\r\n\r\n"
        .ascii  "{\"message\":\"Hello, Artisan\",\"framework\":\"laravel-asm\"}"
resp_end:
