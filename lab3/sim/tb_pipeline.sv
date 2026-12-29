`timescale 1ns/1ns

`include "opcode.vh"
`include "mem_path.vh"

module tb_pipeline();
  localparam CPU_CLOCK_PERIOD = 10;
  localparam CPU_CLOCK_FREQ   = 1_000_000_000 / CPU_CLOCK_PERIOD;

  reg clk = 0;
  always #(CPU_CLOCK_PERIOD/2) clk = ~clk;

  reg         rst;
  wire [15:0] leds;
  reg  [15:0] switches = 16'h0;

  cpu #(
    .CPU_CLOCK_FREQ(CPU_CLOCK_FREQ),
    .RESET_PC(32'h1000_0000)
  ) cpu (
    .clk(clk),
    .rst(rst),
    .leds(leds),
    .switches(switches),
    .serial_in(1'b1),
    .serial_out()
  );

  // Instruction encoders
  function automatic [31:0] enc_r(input [6:0] f7, input [4:0] rs2, input [4:0] rs1, input [2:0] f3, input [4:0] rd);
    enc_r = {f7, rs2, rs1, f3, rd, `OPC_ARI_RTYPE};
  endfunction

  function automatic [31:0] enc_i(input [11:0] imm, input [4:0] rs1, input [2:0] f3, input [4:0] rd, input [6:0] opc);
    enc_i = {imm, rs1, f3, rd, opc};
  endfunction

  function automatic [31:0] enc_s(input [11:0] imm, input [4:0] rs2, input [4:0] rs1, input [2:0] f3);
    enc_s = {imm[11:5], rs2, rs1, f3, imm[4:0], `OPC_STORE};
  endfunction

  function automatic [31:0] enc_b(input [12:0] imm, input [4:0] rs2, input [4:0] rs1, input [2:0] f3);
    enc_b = {imm[12], imm[10:5], rs2, rs1, f3, imm[4:1], imm[11], `OPC_BRANCH};
  endfunction

  function automatic [31:0] enc_u(input [19:0] imm20, input [4:0] rd, input [6:0] opc);
    enc_u = {imm20, rd, opc};
  endfunction

  function automatic [31:0] enc_j(input [20:0] imm, input [4:0] rd);
    enc_j = {imm[20], imm[10:1], imm[11], imm[19:12], rd, `OPC_JAL};
  endfunction

  integer err_cnt = 0;

  task clear_mem;
    integer i;
    begin
      for (i = 0; i < `RF_PATH.DEPTH; i = i + 1)   `RF_PATH.mem[i]   = 32'b0;
      for (i = 0; i < `DMEM_PATH.DEPTH; i = i + 1) `DMEM_PATH.mem[i] = 32'b0;
      for (i = 0; i < `IMEM_PATH.DEPTH; i = i + 1) `IMEM_PATH.mem[i] = `INST_NOP;
    end
  endtask

  task reset_cpu;
    begin
      @(negedge clk);
      rst = 1'b1;
      repeat (2) @(posedge clk);
      @(negedge clk);
      rst = 1'b0;
    end
  endtask

  task wait_rf(input [4:0] idx, input [31:0] exp, input integer max_cycles, input [255:0] msg);
    integer c;
    begin
      c = 0;
      while (`RF_PATH.mem[idx] !== exp && c < max_cycles) begin
        @(posedge clk);
        #1;
        c = c + 1;
      end
      if (`RF_PATH.mem[idx] !== exp) begin
        $display("[FAIL] %0s: timeout after %0d cycles, x%0d = 0x%08h (expected 0x%08h)",
                 msg, max_cycles, idx, `RF_PATH.mem[idx], exp);
        err_cnt = err_cnt + 1;
      end else begin
        $display("[PASS] %0s: x%0d = 0x%08h (in %0d cycles)", msg, idx, `RF_PATH.mem[idx], c);
      end
    end
  endtask

  task check_rf(input [4:0] idx, input [31:0] exp, input [255:0] msg);
    begin
      if (`RF_PATH.mem[idx] !== exp) begin
        $display("[FAIL] %0s: x%0d = 0x%08h (expected 0x%08h)", msg, idx, `RF_PATH.mem[idx], exp);
        err_cnt = err_cnt + 1;
      end else begin
        $display("[PASS] %0s: x%0d = 0x%08h", msg, idx, `RF_PATH.mem[idx]);
      end
    end
  endtask

  task check_dmem(input [31:0] word_idx, input [31:0] exp, input [255:0] msg);
    begin
      if (`DMEM_PATH.mem[word_idx] !== exp) begin
        $display("[FAIL] %0s: dmem[%0d] = 0x%08h (expected 0x%08h)", msg, word_idx, `DMEM_PATH.mem[word_idx], exp);
        err_cnt = err_cnt + 1;
      end else begin
        $display("[PASS] %0s: dmem[%0d] = 0x%08h", msg, word_idx, `DMEM_PATH.mem[word_idx]);
      end
    end
  endtask

  integer i;
  integer bm_cycles, bm_instret, bm_data_stalls, bm_ctrl_stalls;
  real    bm_cpi;

  initial begin
    $dumpfile("tb_pipeline.vcd");
    $dumpvars(0, tb_pipeline);

    // ========================================================================
    // Test 1: Back-to-back & Multi-distance RAW Data Hazards (ALU chain)
    // ========================================================================
    $display("=== Test 1: RAW Data Hazards (distance 1, 2, 3) ===");
    clear_mem();
    // x1 = 5
    // x2 = x1 + 10 = 15 (dist 1)
    // x3 = x2 + x1 = 20 (dist 1 on x2, dist 2 on x1)
    // x4 = x3 + x1 = 25 (dist 1 on x3, dist 3 on x1)
    // x5 = x4 - x2 = 10 (dist 1 on x4, dist 3 on x2)
    // x6 = 1 (done flag)
    `IMEM_PATH.mem[0] = enc_i(12'd5,  5'd0, `FNC_ADD_SUB, 5'd1, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[1] = enc_i(12'd10, 5'd1, `FNC_ADD_SUB, 5'd2, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[2] = enc_r(`FNC7_0, 5'd1, 5'd2, `FNC_ADD_SUB, 5'd3);
    `IMEM_PATH.mem[3] = enc_r(`FNC7_0, 5'd1, 5'd3, `FNC_ADD_SUB, 5'd4);
    `IMEM_PATH.mem[4] = enc_r(`FNC7_1, 5'd2, 5'd4, `FNC_ADD_SUB, 5'd5);
    `IMEM_PATH.mem[5] = enc_i(12'd1,  5'd0, `FNC_ADD_SUB, 5'd6, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[6] = enc_j(21'd0,  5'd0); // halt

    reset_cpu();
    wait_rf(5'd6, 32'd1, 60, "RAW chain completion");
    check_rf(5'd1, 32'd5,  "RAW x1");
    check_rf(5'd2, 32'd15, "RAW x2 (dist 1)");
    check_rf(5'd3, 32'd20, "RAW x3 (dist 1+2)");
    check_rf(5'd4, 32'd25, "RAW x4 (dist 1+3)");
    check_rf(5'd5, 32'd10, "RAW x5 (dist 1+3)");

    // ========================================================================
    // Test 2: Load-Use & Store Data Hazards
    // ========================================================================
    $display("=== Test 2: Load-Use & Store Data Hazards ===");
    clear_mem();
    `DMEM_PATH.mem[0] = 32'h0000_002A; // 42 at byte addr 0
    `DMEM_PATH.mem[1] = 32'h0000_0064; // 100 at byte addr 4
    // 0: addi x1, x0, 0         (base = 0)
    // 1: lw   x2, 0(x1)         (x2 = 42, RAW on x1)
    // 2: addi x3, x2, 8         (x3 = 50, load-use on x2)
    // 3: sw   x3, 8(x1)         (dmem[2] = 50, ALU->store rs2 hazard)
    // 4: lw   x4, 8(x1)         (x4 = 50, store->load same addr)
    // 5: sw   x4, 12(x1)        (dmem[3] = 50, load->store rs2 hazard)
    // 6: lw   x5, 4(x1)         (x5 = 100)
    // 7: add  x6, x5, x4        (x6 = 150, load-use dist 1 on rs1)
    // 8: lw   x8, 0(x1)         (x8 = 42)
    // 9: addi x9, x0, 10        (independent filler -> dist 2 load-use next!)
    // 10: add x10, x8, x9       (x10 = 52, load-use dist 2 via MEM/WB->EX, 0 stall)
    // 11: addi x7, x0, 1        (done)
    `IMEM_PATH.mem[0]  = enc_i(12'd0, 5'd0, `FNC_ADD_SUB, 5'd1, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[1]  = enc_i(12'd0, 5'd1, `FNC_LW,      5'd2, `OPC_LOAD);
    `IMEM_PATH.mem[2]  = enc_i(12'd8, 5'd2, `FNC_ADD_SUB, 5'd3, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[3]  = enc_s(12'd8, 5'd3, 5'd1, `FNC_SW);
    `IMEM_PATH.mem[4]  = enc_i(12'd8, 5'd1, `FNC_LW,      5'd4, `OPC_LOAD);
    `IMEM_PATH.mem[5]  = enc_s(12'd12, 5'd4, 5'd1, `FNC_SW);
    `IMEM_PATH.mem[6]  = enc_i(12'd4, 5'd1, `FNC_LW,      5'd5, `OPC_LOAD);
    `IMEM_PATH.mem[7]  = enc_r(`FNC7_0, 5'd4, 5'd5, `FNC_ADD_SUB, 5'd6);
    `IMEM_PATH.mem[8]  = enc_i(12'd0, 5'd1, `FNC_LW,      5'd8, `OPC_LOAD);
    `IMEM_PATH.mem[9]  = enc_i(12'd10, 5'd0, `FNC_ADD_SUB, 5'd9, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[10] = enc_r(`FNC7_0, 5'd9, 5'd8, `FNC_ADD_SUB, 5'd10);
    `IMEM_PATH.mem[11] = enc_i(12'd1, 5'd0, `FNC_ADD_SUB, 5'd7, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[12] = enc_j(21'd0, 5'd0);

    reset_cpu();
    wait_rf(5'd7, 32'd1, 80, "Load-Use & Store completion");
    check_rf(5'd2, 32'd42,  "LW x2");
    check_rf(5'd3, 32'd50,  "Load-use ADDI x3");
    check_dmem(2,  32'd50,  "ALU->SW dmem[2]");
    check_rf(5'd4, 32'd50,  "SW->LW x4");
    check_dmem(3,  32'd50,  "LW->SW dmem[3]");
    check_rf(5'd6, 32'd150, "Load-use dist 1 ADD x6");
    check_rf(5'd10, 32'd52, "Load-use dist 2 ADD x10");

    // ========================================================================
    // Test 3: Control Hazards (ALU->Branch, Load->Branch, JAL->use ra, JALR)
    //         + Wrong-path flush safety (must not write RF or LEDs MMIO)
    // ========================================================================
    $display("=== Test 3: Control Hazards & Wrong-Path Safety ===");
    clear_mem();
    `DMEM_PATH.mem[0] = 32'd7;
    // 0: lui  x10, 0x80000      (MMIO LEDs addr)
    // 1: addi x1, x0, 7
    // 2: lw   x2, 0(x0)         (x2 = 7)
    // 3: beq  x1, x2, +12       (taken -> idx 6; load->branch hazard!)
    // 4: addi x20, x0, 0xBAD    (WRONG PATH: must not execute)
    // 5: sw   x1, 0(x10)        (WRONG PATH MMIO: LEDs must stay 0!)
    // 6: jal  x11, +12          (jump -> idx 9; x11 = 0x1000_001C)
    // 7: addi x21, x0, 0xBAD    (WRONG PATH)
    // 8: sw   x1, 0(x10)        (WRONG PATH MMIO)
    // 9: addi x12, x11, 0       (use ra from JAL immediately!)
    // 10: addi x13, x11, 16     (target = 0x1000_002C = idx 11? wait: 0x1C + 20 = 0x30 = idx 12)
    // 11: jalr x14, x13, 4      (jump to 0x1000_0030 = idx 12; x14 = 0x1000_0030)
    // 12: addi x15, x0, 0x55    (landed at idx 12)
    // 13: sh   x15, 0(x10)      (LEDs = 0x0055)
    // 14: addi x31, x0, 1       (done)
    // 15: jal  x0, 0
    `IMEM_PATH.mem[0]  = enc_u(20'h80000, 5'd10, `OPC_LUI);
    `IMEM_PATH.mem[1]  = enc_i(12'd7, 5'd0, `FNC_ADD_SUB, 5'd1, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[2]  = enc_i(12'd0, 5'd0, `FNC_LW,      5'd2, `OPC_LOAD);
    `IMEM_PATH.mem[3]  = enc_b(13'd12, 5'd2, 5'd1, `FNC_BEQ);
    `IMEM_PATH.mem[4]  = enc_i(12'h1AD, 5'd0, `FNC_ADD_SUB, 5'd20, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[5]  = enc_s(12'd0, 5'd1, 5'd10, `FNC_SW);
    `IMEM_PATH.mem[6]  = enc_j(21'd12, 5'd11);
    `IMEM_PATH.mem[7]  = enc_i(12'h1AD, 5'd0, `FNC_ADD_SUB, 5'd21, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[8]  = enc_s(12'd0, 5'd1, 5'd10, `FNC_SW);
    `IMEM_PATH.mem[9]  = enc_i(12'd0, 5'd11, `FNC_ADD_SUB, 5'd12, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[10] = enc_i(12'd16, 5'd11, `FNC_ADD_SUB, 5'd13, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[11] = enc_i(12'd4, 5'd13, 3'b000, 5'd14, `OPC_JALR);
    `IMEM_PATH.mem[12] = enc_i(12'h55, 5'd0, `FNC_ADD_SUB, 5'd15, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[13] = enc_s(12'd0, 5'd15, 5'd10, `FNC_SH);
    `IMEM_PATH.mem[14] = enc_i(12'd1, 5'd0, `FNC_ADD_SUB, 5'd31, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[15] = enc_j(21'd0, 5'd0);

    reset_cpu();
    wait_rf(5'd31, 32'd1, 100, "Control hazards completion");
    check_rf(5'd20, 32'd0,         "BEQ wrong-path x20 untouched");
    check_rf(5'd21, 32'd0,         "JAL wrong-path x21 untouched");
    check_rf(5'd11, 32'h1000_001C, "JAL link x11");
    check_rf(5'd12, 32'h1000_001C, "JAL->ADDI x12");
    check_rf(5'd14, 32'h1000_0030, "JALR link x14");
    check_rf(5'd15, 32'h0000_0055, "JALR target x15");
    if (leds !== 16'h0055) begin
      $display("[FAIL] LEDs = 0x%04h (expected 0x0055)", leds);
      err_cnt = err_cnt + 1;
    end else begin
      $display("[PASS] LEDs = 0x%04h (wrong-path MMIO blocked)", leds);
    end

    // ========================================================================
    // Test 4: Standardized CPI Benchmark (Array Sum + Branch + Load-Use + ALU)
    //   Computes sum of 16 integers [1..16] = 136, plus even-count = 8
    // ========================================================================
    $display("=== Test 4: CPI Benchmark (16-element array sum & even count) ===");
    clear_mem();
    for (i = 0; i < 16; i = i + 1) begin
      `DMEM_PATH.mem[i] = i + 1; // 1, 2, ..., 16
    end
    // x1 = base ptr (0)
    // x2 = loop counter (16)
    // x3 = sum (0)
    // x4 = even_cnt (0)
    // loop (idx 4):
    //   4: lw   x5, 0(x1)        (load arr[i])
    //   5: add  x3, x3, x5       (load-use: sum += arr[i])
    //   6: andi x6, x5, 1        (x6 = arr[i] & 1)
    //   7: bne  x6, x0, +8       (if odd, skip even_cnt++; taken 8 times, not-taken 8 times)
    //   8: addi x4, x4, 1        (even_cnt++)
    //   9: addi x1, x1, 4        (ptr += 4)
    //  10: addi x2, x2, -1       (cnt--)
    //  11: bne  x2, x0, -28      (loop back to idx 4; taken 15 times, not-taken 1 time)
    //  12: sw   x3, 64(x0)       (dmem[16] = sum = 136)
    //  13: sw   x4, 68(x0)       (dmem[17] = even_cnt = 8)
    //  14: addi x31, x0, 1       (done flag)
    //  15: jal  x0, 0            (halt)
    `IMEM_PATH.mem[0]  = enc_i(12'd0,  5'd0, `FNC_ADD_SUB, 5'd1, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[1]  = enc_i(12'd16, 5'd0, `FNC_ADD_SUB, 5'd2, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[2]  = enc_i(12'd0,  5'd0, `FNC_ADD_SUB, 5'd3, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[3]  = enc_i(12'd0,  5'd0, `FNC_ADD_SUB, 5'd4, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[4]  = enc_i(12'd0,  5'd1, `FNC_LW,      5'd5, `OPC_LOAD);
    `IMEM_PATH.mem[5]  = enc_r(`FNC7_0, 5'd5, 5'd3, `FNC_ADD_SUB, 5'd3);
    `IMEM_PATH.mem[6]  = enc_i(12'd1,  5'd5, `FNC_AND,     5'd6, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[7]  = enc_b(13'd8,  5'd0, 5'd6, `FNC_BNE);
    `IMEM_PATH.mem[8]  = enc_i(12'd1,  5'd4, `FNC_ADD_SUB, 5'd4, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[9]  = enc_i(12'd4,  5'd1, `FNC_ADD_SUB, 5'd1, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[10] = enc_i(-12'd1, 5'd2, `FNC_ADD_SUB, 5'd2, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[11] = enc_b(-13'd28, 5'd0, 5'd2, `FNC_BNE);
    `IMEM_PATH.mem[12] = enc_s(12'd64, 5'd3, 5'd0, `FNC_SW);
    `IMEM_PATH.mem[13] = enc_s(12'd68, 5'd4, 5'd0, `FNC_SW);
    `IMEM_PATH.mem[14] = enc_i(12'd1,  5'd0, `FNC_ADD_SUB, 5'd31, `OPC_ARI_ITYPE);
    `IMEM_PATH.mem[15] = enc_j(21'd0,  5'd0);

    reset_cpu();
    wait_rf(5'd31, 32'd1, 1000, "Benchmark completion");
    bm_cycles      = cpu.perf_cycles;
    bm_instret     = cpu.perf_instret;
    bm_data_stalls = cpu.perf_data_stalls;
    bm_ctrl_stalls = cpu.perf_ctrl_stalls;
    bm_cpi         = (bm_instret > 0) ? (1.0 * bm_cycles / bm_instret) : 0.0;

    check_rf(5'd3,  32'd136, "Benchmark sum = 136");
    check_rf(5'd4,  32'd8,   "Benchmark even_cnt = 8");
    check_dmem(16,  32'd136, "Benchmark dmem[16] = 136");
    check_dmem(17,  32'd8,   "Benchmark dmem[17] = 8");
    $display("[BENCHMARK] cycles=%0d, instret=%0d, data_stalls=%0d, ctrl_stalls=%0d, CPI=%.3f",
             bm_cycles, bm_instret, bm_data_stalls, bm_ctrl_stalls, bm_cpi);

    if (err_cnt == 0) begin
      $display("ALL PIPELINE TESTS PASSED!");
      $finish;
    end else begin
      $display("PIPELINE TESTS FAILED (%0d errors)", err_cnt);
      $fatal(1);
    end
  end
endmodule
