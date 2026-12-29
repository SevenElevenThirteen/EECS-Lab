.section    .start
.global     _start

_start:
    li      sp, 0x10003f00
    jal     main
1:  j       1b
