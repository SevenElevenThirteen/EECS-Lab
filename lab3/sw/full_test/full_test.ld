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
    /DISCARD/ : {
        * (.note.gnu.build-id);
        * (.eh_frame);
        * (.comment);
        * (.riscv.attributes);
    }
}
