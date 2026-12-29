#include "uart.h"
#include "memory_map.h"

#define LEDS_BYTE0 (*((volatile u8*)0x80000000))
#define LEDS_BYTE1 (*((volatile u8*)0x80000001))

static void uart_puts(const char *s) {
    while (*s) {
        uart_write_u8((u8)*s++);
    }
}

static void uart_put_hex16(u16 v) {
    for (i32 i = 12; i >= 0; i -= 4) {
        u8 nib = (u8)((v >> i) & 0xFu);
        uart_write_u8((u8)(nib < 10 ? ('0' + nib) : ('A' + nib - 10)));
    }
}

/* T1: All RV32I ALU R/I-type ops + LUI + AUIPC */
static i32 test_alu(void) {
    volatile u32 a = 0xFFFFFF9Cu; /* -100 */
    volatile u32 b = 200u;
    volatile u32 sh = 20u;
    u32 r;
    u32 ua = a, ub = b, ush = sh;

    /* R-type */
    asm volatile("add  %0, %1, %2" : "=r"(r) : "r"(ua), "r"(ub));
    if (r != 100u) return 0;
    asm volatile("sub  %0, %1, %2" : "=r"(r) : "r"(ua), "r"(ub));
    if (r != 0xFFFFFED4u) return 0;
    asm volatile("and  %0, %1, %2" : "=r"(r) : "r"(ua), "r"(ub));
    if (r != 0x00000088u) return 0;
    asm volatile("or   %0, %1, %2" : "=r"(r) : "r"(ua), "r"(ub));
    if (r != 0xFFFFFFDCu) return 0;
    asm volatile("xor  %0, %1, %2" : "=r"(r) : "r"(ua), "r"(ub));
    if (r != 0xFFFFFF54u) return 0;
    asm volatile("sll  %0, %1, %2" : "=r"(r) : "r"(ua), "r"(ush));
    if (r != 0xF9C00000u) return 0;
    asm volatile("srl  %0, %1, %2" : "=r"(r) : "r"(ua), "r"(ush));
    if (r != 0x00000FFFu) return 0;
    asm volatile("sra  %0, %1, %2" : "=r"(r) : "r"(ua), "r"(ush));
    if (r != 0xFFFFFFFFu) return 0;
    asm volatile("slt  %0, %1, %2" : "=r"(r) : "r"(ua), "r"(ub));
    if (r != 1u) return 0;
    asm volatile("sltu %0, %1, %2" : "=r"(r) : "r"(ua), "r"(ub));
    if (r != 0u) return 0;

    /* I-type */
    asm volatile("addi  %0, %1, -200" : "=r"(r) : "r"(ua));
    if (r != 0xFFFFFED4u) return 0;
    asm volatile("andi  %0, %1, -200" : "=r"(r) : "r"(ua));
    if (r != 0xFFFFFF18u) return 0;
    asm volatile("ori   %0, %1, -200" : "=r"(r) : "r"(ua));
    if (r != 0xFFFFFFBCu) return 0;
    asm volatile("xori  %0, %1, -200" : "=r"(r) : "r"(ua));
    if (r != 0x000000A4u) return 0;
    asm volatile("slli  %0, %1, 20"   : "=r"(r) : "r"(ua));
    if (r != 0xF9C00000u) return 0;
    asm volatile("srli  %0, %1, 20"   : "=r"(r) : "r"(ua));
    if (r != 0x00000FFFu) return 0;
    asm volatile("srai  %0, %1, 20"   : "=r"(r) : "r"(ua));
    if (r != 0xFFFFFFFFu) return 0;
    asm volatile("slti  %0, %1, -50"  : "=r"(r) : "r"(ua));
    if (r != 1u) return 0;
    asm volatile("sltiu %0, %1, 100"  : "=r"(r) : "r"(ua));
    if (r != 0u) return 0;

    /* U-type */
    asm volatile("lui %0, 0x12345" : "=r"(r));
    if (r != 0x12345000u) return 0;
    asm volatile(
        "auipc %0, 0\n"
        "lui   t0, 0x10000\n"
        "sltu  %0, %0, t0\n"
        : "=r"(r) : : "t0"
    );
    if (r != 0u) return 0;

    return 1;
}

/* T2: SW, SH (+0/+2), SB (+0..+3), LW, LH, LHU, LB, LBU */
static volatile u32 mem_buf[2];

static i32 test_load_store(void) {
    volatile u8  *bp = (volatile u8 *)mem_buf;
    volatile i8  *sbp = (volatile i8 *)mem_buf;
    volatile u16 *hp = (volatile u16 *)mem_buf;
    volatile i16 *shp = (volatile i16 *)mem_buf;

    mem_buf[0] = 0xDEADBEEFu;
    if (mem_buf[0] != 0xDEADBEEFu) return 0;

    /* LH / LHU signed and unsigned */
    if (shp[0] != (i16)0xBEEF) return 0;
    if (shp[1] != (i16)0xDEAD) return 0;
    if (hp[0]  != 0xBEEFu)     return 0;
    if (hp[1]  != 0xDEADu)     return 0;

    /* LB / LBU signed and unsigned */
    if (sbp[0] != (i8)0xEF || sbp[1] != (i8)0xBE ||
        sbp[2] != (i8)0xAD || sbp[3] != (i8)0xDE) return 0;
    if (bp[0] != 0xEFu || bp[1] != 0xBEu ||
        bp[2] != 0xADu || bp[3] != 0xDEu) return 0;

    /* SH (+0, +2) and SB (+0..+3) */
    mem_buf[1] = 0u;
    hp[2] = 0x5678u;
    hp[3] = 0x1234u;
    if (mem_buf[1] != 0x12345678u) return 0;

    bp[4] = 0xAAu;
    bp[5] = 0xBBu;
    bp[6] = 0xCCu;
    bp[7] = 0xDDu;
    if (mem_buf[1] != 0xDDCCBBAAu) return 0;

    return 1;
}

/* T3: All 6 branch instructions (taken + not-taken, signed vs unsigned) */
static i32 test_branches(void) {
    volatile u32 neg = 0xFFFFFFFFu; /* -1 signed, MAX unsigned */
    volatile u32 pos = 1u;
    u32 a = neg, b = pos, c1 = 0, c2 = 0;

    asm volatile(
        "beq  %2, %2, 1f; addi %0, %0, 1;  1:\n"
        "beq  %2, %3, 2f; addi %0, %0, 2;  2:\n"
        "bne  %2, %3, 3f; addi %0, %0, 4;  3:\n"
        "bne  %2, %2, 4f; addi %0, %0, 8;  4:\n"
        "blt  %2, %3, 5f; addi %0, %0, 16; 5:\n"
        "blt  %3, %2, 6f; addi %0, %0, 32; 6:\n"
        "bge  %3, %2, 7f; addi %1, %1, 1;  7:\n"
        "bge  %2, %3, 8f; addi %1, %1, 2;  8:\n"
        "bltu %3, %2, 9f; addi %1, %1, 4;  9:\n"
        "bltu %2, %3, 10f; addi %1, %1, 8; 10:\n"
        "bgeu %2, %3, 11f; addi %1, %1, 16; 11:\n"
        "bgeu %3, %2, 12f; addi %1, %1, 32; 12:\n"
        : "+r"(c1), "+r"(c2) : "r"(a), "r"(b)
    );
    /* Not-taken bits: 2 | 8 | 32 = 42 in both c1 and c2 */
    return (c1 == 42u && c2 == 42u);
}

/* T4: JAL (recursive fib) and JALR (indirect call) */
static u32 fib(u32 n) {
    if (n < 2u) return n;
    return fib(n - 1u) + fib(n - 2u);
}

static u32 add_val(u32 x) {
    return x + 17u;
}

static i32 test_jumps(void) {
    if (fib(7u) != 13u) return 0;
    volatile u32 (*fn)(u32) = add_val;
    if (fn(25u) != 42u) return 0;
    return 1;
}

/* T5: Pipeline RAW forwarding (dist 1, 2, 3, overwrite priority, x0) */
static i32 test_raw_forwarding(void) {
    u32 r, r2;
    asm volatile(
        "addi t0, zero, 5\n"
        "addi t1, t0, 10\n"     /* dist 1: t1 = 15 */
        "add  t2, t1, t0\n"     /* dist 1 on t1, dist 2 on t0: t2 = 20 */
        "add  t3, t2, t0\n"     /* dist 1 on t2, dist 3 on t0: t3 = 25 */
        "addi t4, zero, 100\n"  /* overwrite priority test */
        "addi t4, zero, 7\n"    /* EX/MEM (7) must beat MEM/WB (100) */
        "addi %0, t4, 0\n"
        "addi zero, t0, 99\n"   /* x0 must remain 0 */
        "add  %1, t3, zero\n"
        : "=r"(r), "=r"(r2) : : "t0", "t1", "t2", "t3", "t4"
    );
    return (r == 7u && r2 == 25u);
}

/* T6: Load-use & store forwarding (lw->add, lw->sw, lw->beq, add->sw) */
static i32 test_load_use_store(void) {
    volatile u32 slot[2];
    slot[0] = 33u;
    slot[1] = 0u;
    u32 ok;
    asm volatile(
        "lw   t0, 0(%1)\n"
        "addi t1, t0, 9\n"      /* tight lw -> addi: 42 */
        "sw   t1, 4(%1)\n"      /* tight addi -> sw */
        "lw   t2, 4(%1)\n"
        "sw   t2, 0(%1)\n"      /* tight lw -> sw */
        "lw   t3, 0(%1)\n"
        "beq  t3, t1, 1f\n"     /* tight lw -> beq */
        "addi %0, zero, 0\n"
        "j    2f\n"
        "1: addi %0, zero, 1\n"
        "2:\n"
        : "=r"(ok) : "r"(slot) : "t0", "t1", "t2", "t3", "memory"
    );
    return (ok == 1u && slot[0] == 42u && slot[1] == 42u);
}

/* T7: Wrong-path flush safety on taken BEQ and JAL */
static i32 test_flush_safety(void) {
    u32 mark = 0x5Au;
    asm volatile(
        "addi t0, zero, 1\n"
        "beq  t0, t0, 1f\n"
        "addi %0, zero, 1\n"    /* wrong path: must be flushed */
        "addi %0, zero, 2\n"    /* wrong path: must be flushed */
        "1:\n"
        "jal  t1, 2f\n"
        "addi %0, zero, 3\n"    /* wrong path: must be flushed */
        "addi %0, zero, 4\n"    /* wrong path: must be flushed */
        "2:\n"
        : "+r"(mark) : : "t0", "t1"
    );
    return (mark == 0x5Au);
}

/* T8: MMIO LEDs (sh/sb/readback) and Switches */
static i32 test_mmio(u16 *sw_out) {
    FPGA_LEDS = 0xA55Au;
    if (FPGA_LEDS != 0xA55Au) return 0;

    LEDS_BYTE0 = 0x3Cu;
    LEDS_BYTE1 = 0xC3u;
    if (FPGA_LEDS != 0xC33Cu) return 0;

    *sw_out = FPGA_SWITCHES;
    return 1;
}

static void report(u8 num, i32 ok) {
    uart_write_u8('T');
    uart_write_u8((u8)('0' + num));
    uart_write_u8(':');
    uart_write_u8(ok ? 'P' : 'F');
    uart_write_u8('\r');
    uart_write_u8('\n');
}

int main(void) {
    u16 mask = 0u;
    u16 sw = 0u;
    i32 ok;

    ok = test_alu();            report(1, ok); if (ok) mask |= (1u << 0);
    ok = test_load_store();     report(2, ok); if (ok) mask |= (1u << 1);
    ok = test_branches();       report(3, ok); if (ok) mask |= (1u << 2);
    ok = test_jumps();          report(4, ok); if (ok) mask |= (1u << 3);
    ok = test_raw_forwarding(); report(5, ok); if (ok) mask |= (1u << 4);
    ok = test_load_use_store(); report(6, ok); if (ok) mask |= (1u << 5);
    ok = test_flush_safety();   report(7, ok); if (ok) mask |= (1u << 6);
    ok = test_mmio(&sw);        report(8, ok); if (ok) mask |= (1u << 7);

    uart_puts("SW:");
    uart_put_hex16(sw);
    uart_puts("\r\n");

    FPGA_LEDS = mask;

    if (mask == 0x00FFu) {
        uart_puts("ALL PASS\r\n");
    } else {
        uart_puts("FAIL\r\n");
    }

    return 0;
}
