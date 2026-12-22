SECTIONS
{
    . = 0x10000000;
    .text : {
        * (.start);
        * (.text*);
    }
    .rodata : {
        * (.rodata*);
    }
    .data : {
        * (.data*);
    }
    .bss : {
        * (.bss*);
    }
}
