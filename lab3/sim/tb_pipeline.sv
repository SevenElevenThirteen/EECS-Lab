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

  function automatic [31:0] enc_u(input [19:0] imm20, input [4:0] rd, input [6:0] opc);
    enc_u = {imm20, rd, opc};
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

  initial begin
    $dumpfile("tb_pipeline.vcd");
    $dumpvars(0, tb_pipeline);

    // ------------------------------------------------------------------------
    // Test 1: Independent ALU + U-type + Load + Store (no data/control hazards)
    // ------------------------------------------------------------------------
    $display("=== Step 1 Test: Independent Instructions in 5-Stage Pipeline ===");
    clear_mem();

    `RF_PATH.mem[1]  = 32'd10;
    `RF_PATH.mem[2]  = 32'd25;
    `RF_PATH.mem[3]  = 32'h0000_0040; // DMEM base word 16
    `RF_PATH.mem[4]  = 32'hCAFE_BABE;
    `DMEM_PATH.mem[16] = 32'hDEAD_BEEF;

    `IMEM_PATH.mem[0] = enc_r(`FNC7_0, 5'd2, 5'd1, `FNC_ADD_SUB, 5'd10);      // x10 = 10 + 25 = 35
    `IMEM_PATH.mem[1] = enc_r(`FNC7_1, 5'd1, 5'd2, `FNC_ADD_SUB, 5'd11);      // x11 = 25 - 10 = 15
    `IMEM_PATH.mem[2] = enc_i(12'd7,   5'd1, `FNC_ADD_SUB, 5'd12, `OPC_ARI_ITYPE); // x12 = 10 + 7 = 17
    `IMEM_PATH.mem[3] = enc_u(20'h12345, 5'd13, `OPC_LUI);                    // x13 = 0x12345000
    `IMEM_PATH.mem[4] = enc_u(20'h00001, 5'd14, `OPC_AUIPC);                  // x14 = 0x1000_0010 + 0x1000 = 0x1000_1010
    `IMEM_PATH.mem[5] = enc_i(12'd0,   5'd3, `FNC_LW, 5'd15, `OPC_LOAD);      // x15 = dmem[16] = 0xDEAD_BEEF
    `IMEM_PATH.mem[6] = enc_s(12'd4,   5'd4, 5'd3, `FNC_SW);                  // dmem[17] = 0xCAFE_BABE
    `IMEM_PATH.mem[7] = enc_i(12'd99,  5'd0, `FNC_ADD_SUB, 5'd0, `OPC_ARI_ITYPE); // x0 stays 0

    reset_cpu();
    // 8 instructions + 4 fill/drain cycles = 12 cycles
    repeat (14) @(posedge clk);
    #1;

    check_rf(5'd10, 32'd35,        "ADD independent");
    check_rf(5'd11, 32'd15,        "SUB independent");
    check_rf(5'd12, 32'd17,        "ADDI independent");
    check_rf(5'd13, 32'h1234_5000, "LUI independent");
    check_rf(5'd14, 32'h1000_1010, "AUIPC independent");
    check_rf(5'd15, 32'hDEAD_BEEF, "LW independent");
    check_dmem(17,  32'hCAFE_BABE, "SW independent");
    check_rf(5'd0,  32'd0,         "x0 hardwired zero");

    $display("[INFO] Step 1 perf: cycles=%0d, instret=%0d", cpu.perf_cycles, cpu.perf_instret);

    if (err_cnt == 0) begin
      $display("ALL STEP 1 PIPELINE TESTS PASSED!");
      $finish;
    end else begin
      $display("STEP 1 PIPELINE TESTS FAILED (%0d errors)", err_cnt);
      $fatal(1);
    end
  end
endmodule
