`timescale 1ns/1ns

`include "opcode.vh"
`include "mem_path.vh"

module tb_mmio();
  localparam CPU_CLOCK_PERIOD   = 10;
  localparam CPU_CLOCK_FREQ     = 1_000_000_000 / CPU_CLOCK_PERIOD;
  localparam FPGA_LED_NUM       = 16;
  localparam FPGA_SWITCH_NUM    = 16;
  localparam LEDS_BASE_ADDR     = 32'h8000_0000;
  localparam SWITCHES_BASE_ADDR = 32'h8000_0020;

  reg clk = 0;
  always #(CPU_CLOCK_PERIOD/2) clk = ~clk;

  integer error_cnt = 0;

  task automatic check_eq32;
    input [31:0] got;
    input [31:0] exp;
    input [255:0] label;
    begin
      if (got !== exp) begin
        $display("[FAIL] %0s: got 32'h%08h, expected 32'h%08h", label, got, exp);
        error_cnt = error_cnt + 1;
      end else begin
        $display("[PASS] %0s: 32'h%08h", label, got);
      end
    end
  endtask

  task automatic check_eq16;
    input [15:0] got;
    input [15:0] exp;
    input [255:0] label;
    begin
      if (got !== exp) begin
        $display("[FAIL] %0s: got 16'h%04h, expected 16'h%04h", label, got, exp);
        error_cnt = error_cnt + 1;
      end else begin
        $display("[PASS] %0s: 16'h%04h", label, got);
      end
    end
  endtask

  // ==================== Standalone leds_mmio ====================
  reg         led_rst;
  reg  [31:0] led_addr, led_din;
  reg  [3:0]  led_wbe;
  wire [31:0] led_dout;
  wire [FPGA_LED_NUM-1:0] led_out;

  leds_mmio #(
    .FPGA_LED_NUM(FPGA_LED_NUM),
    .LEDS_BASE_ADDR(LEDS_BASE_ADDR)
  ) dut_leds (
    .clk(clk),
    .rst(led_rst),
    .addr(led_addr),
    .din(led_din),
    .wbe(led_wbe),
    .dout(led_dout),
    .leds(led_out)
  );

  // ==================== Standalone switches_mmio ====================
  reg         sw_rst;
  reg  [31:0] sw_addr, sw_din;
  reg  [3:0]  sw_wbe;
  wire [31:0] sw_dout;
  reg  [FPGA_SWITCH_NUM-1:0] sw_in;

  switches_mmio #(
    .FPGA_SWITCH_NUM(FPGA_SWITCH_NUM),
    .SWITCHES_BASE_ADDR(SWITCHES_BASE_ADDR)
  ) dut_switches (
    .clk(clk),
    .rst(sw_rst),
    .addr(sw_addr),
    .din(sw_din),
    .wbe(sw_wbe),
    .dout(sw_dout),
    .switches(sw_in)
  );

  // ==================== End-to-end CPU integration ====================
  reg         cpu_rst;
  wire [FPGA_LED_NUM-1:0]    cpu_leds;
  reg  [FPGA_SWITCH_NUM-1:0] cpu_switches;

  cpu #(
    .CPU_CLOCK_FREQ(CPU_CLOCK_FREQ),
    .RESET_PC(32'h1000_0000),
    .FPGA_LED_NUM(FPGA_LED_NUM),
    .FPGA_SWITCH_NUM(FPGA_SWITCH_NUM),
    .LEDS_BASE_ADDR(LEDS_BASE_ADDR),
    .SWITCHES_BASE_ADDR(SWITCHES_BASE_ADDR)
  ) cpu (
    .clk(clk),
    .rst(cpu_rst),
    .leds(cpu_leds),
    .switches(cpu_switches),
    .serial_in(1'b1),
    .serial_out()
  );

  // Instruction encoding helpers
  function automatic [31:0] enc_lui(input [4:0] rd, input [19:0] imm20);
    enc_lui = {imm20, rd, `OPC_LUI};
  endfunction

  function automatic [31:0] enc_addi(input [4:0] rd, input [4:0] rs1, input [11:0] imm12);
    enc_addi = {imm12, rs1, `FNC_ADD_SUB, rd, `OPC_ARI_ITYPE};
  endfunction

  function automatic [31:0] enc_lhu(input [4:0] rd, input [4:0] rs1, input [11:0] imm12);
    enc_lhu = {imm12, rs1, `FNC_LHU, rd, `OPC_LOAD};
  endfunction

  function automatic [31:0] enc_lbu(input [4:0] rd, input [4:0] rs1, input [11:0] imm12);
    enc_lbu = {imm12, rs1, `FNC_LBU, rd, `OPC_LOAD};
  endfunction

  function automatic [31:0] enc_sh(input [4:0] rs2, input [4:0] rs1, input [11:0] imm12);
    enc_sh = {imm12[11:5], rs2, rs1, `FNC_SH, imm12[4:0], `OPC_STORE};
  endfunction

  function automatic [31:0] enc_sb(input [4:0] rs2, input [4:0] rs1, input [11:0] imm12);
    enc_sb = {imm12[11:5], rs2, rs1, `FNC_SB, imm12[4:0], `OPC_STORE};
  endfunction

  function automatic [31:0] enc_jal(input [4:0] rd, input [20:0] imm21);
    enc_jal = {imm21[20], imm21[10:1], imm21[11], imm21[19:12], rd, `OPC_JAL};
  endfunction

  integer i;
  reg [15:0] seen_a5c3;
  reg [15:0] seen_a55a;
  reg [15:0] seen_3c5a;

  initial begin
    $dumpfile("tb_mmio.vcd");
    $dumpvars(0, tb_mmio);

    // Initialize inputs
    led_rst  = 1'b1;
    led_addr = 32'b0;
    led_din  = 32'b0;
    led_wbe  = 4'b0;

    sw_rst   = 1'b1;
    sw_addr  = 32'b0;
    sw_din   = 32'b0;
    sw_wbe   = 4'b0;
    sw_in    = 16'h0000;

    cpu_rst      = 1'b1;
    cpu_switches = 16'h0000;

    repeat (3) @(posedge clk);
    @(negedge clk);
    led_rst = 1'b0;
    sw_rst  = 1'b0;

    // ------------------------------------------------------------
    // 1. Standalone leds_mmio tests
    // ------------------------------------------------------------
    $display("--- Testing leds_mmio standalone ---");
    led_addr = LEDS_BASE_ADDR;
    #1;
    check_eq16(led_out, 16'h0000, "leds reset value");
    check_eq32(led_dout, 32'h0000_0000, "leds reset dout");

    // sw (wbe=4'b1111)
    @(negedge clk);
    led_addr = LEDS_BASE_ADDR;
    led_din  = 32'hDEAD_BEEF;
    led_wbe  = 4'b1111;
    @(posedge clk); #1;
    check_eq16(led_out, 16'hBEEF, "leds sw");
    check_eq32(led_dout, 32'h0000_BEEF, "leds sw readback +0");

    // sh (wbe=4'b0011)
    @(negedge clk);
    led_addr = LEDS_BASE_ADDR;
    led_din  = 32'h0000_1234;
    led_wbe  = 4'b0011;
    @(posedge clk); #1;
    check_eq16(led_out, 16'h1234, "leds sh");

    // sb at +0 (wbe=4'b0001)
    @(negedge clk);
    led_addr = LEDS_BASE_ADDR + 32'd0;
    led_din  = 32'h0000_00AB;
    led_wbe  = 4'b0001;
    @(posedge clk); #1;
    check_eq16(led_out, 16'h12AB, "leds sb +0");

    // sb at +1 (wbe=4'b0010)
    @(negedge clk);
    led_addr = LEDS_BASE_ADDR + 32'd1;
    led_din  = 32'h0000_CD00;
    led_wbe  = 4'b0010;
    @(posedge clk); #1;
    check_eq16(led_out, 16'hCDAB, "leds sb +1");
    check_eq32(led_dout, 32'h0000_CDAB, "leds readback +1");

    // Write to upper bytes (+2, wbe=4'b1100) must not corrupt leds
    @(negedge clk);
    led_addr = LEDS_BASE_ADDR + 32'd2;
    led_din  = 32'hFFFF_0000;
    led_wbe  = 4'b1100;
    @(posedge clk); #1;
    check_eq16(led_out, 16'hCDAB, "leds upper bytes ignored");

    // Write to non-matching address ignored; dout == 0
    @(negedge clk);
    led_addr = 32'h8000_0004;
    led_din  = 32'h5555_5555;
    led_wbe  = 4'b1111;
    #1;
    check_eq32(led_dout, 32'h0000_0000, "leds non-match dout=0");
    @(posedge clk); #1;
    check_eq16(led_out, 16'hCDAB, "leds non-match write ignored");

    // Verify reset clears leds back to 0
    @(negedge clk);
    led_wbe = 4'b0000;
    led_rst = 1'b1;
    @(posedge clk); #1;
    led_rst = 1'b0;
    check_eq16(led_out, 16'h0000, "leds sync reset clears");

    // ------------------------------------------------------------
    // 2. Standalone switches_mmio tests
    // ------------------------------------------------------------
    $display("--- Testing switches_mmio standalone ---");
    sw_addr = SWITCHES_BASE_ADDR;
    #1;
    check_eq32(sw_dout, 32'h0000_0000, "switches reset dout");

    // 2-cycle synchronization delay
    @(negedge clk);
    sw_in = 16'hA5C3;
    #1;
    check_eq32(sw_dout, 32'h0000_0000, "switches before cycle 1");
    @(posedge clk); #1;
    check_eq32(sw_dout, 32'h0000_0000, "switches after cycle 1");
    @(posedge clk); #1;
    check_eq32(sw_dout, 32'h0000_A5C3, "switches after cycle 2 (+0)");

    // Read at +1 returns same word for cpu byte-slicing
    sw_addr = SWITCHES_BASE_ADDR + 32'd1;
    #1;
    check_eq32(sw_dout, 32'h0000_A5C3, "switches read +1");

    // Read-only: write with wbe=4'b1111 must be ignored
    @(negedge clk);
    sw_addr = SWITCHES_BASE_ADDR;
    sw_din  = 32'hDEAD_BEEF;
    sw_wbe  = 4'b1111;
    @(posedge clk); #1;
    check_eq32(sw_dout, 32'h0000_A5C3, "switches write ignored");

    // Non-matching address returns 0
    sw_wbe  = 4'b0000;
    sw_addr = 32'h8000_0024;
    #1;
    check_eq32(sw_dout, 32'h0000_0000, "switches non-match dout=0");

    // ------------------------------------------------------------
    // 3. End-to-end CPU integration test
    // ------------------------------------------------------------
    $display("--- Testing CPU + MMIO integration ---");
    for (i = 0; i < `RF_PATH.DEPTH; i = i + 1)   `RF_PATH.mem[i]   = 32'b0;
    for (i = 0; i < `DMEM_PATH.DEPTH; i = i + 1) `DMEM_PATH.mem[i] = 32'b0;
    for (i = 0; i < `IMEM_PATH.DEPTH; i = i + 1) `IMEM_PATH.mem[i] = `INST_NOP;

    // 0: lui  x1, 0x80000     (x1 = 0x8000_0000)
    // 1: addi x2, x1, 0x020   (x2 = 0x8000_0020)
    // 2: lhu  x3, 0(x2)       (x3 = 0x0000_A5C3)
    // 3: lbu  x4, 1(x2)       (x4 = 0x0000_00A5)
    // 4: sh   x3, 0(x1)       (leds = 0xA5C3)
    // 5: addi x5, x0, 0x5A    (x5 = 0x0000_005A)
    // 6: sb   x5, 0(x1)       (leds = 0xA55A)
    // 7: addi x6, x0, 0x3C    (x6 = 0x0000_003C)
    // 8: sb   x6, 1(x1)       (leds = 0x3C5A)
    // 9: lhu  x7, 0(x1)       (x7 = 0x0000_3C5A)
    // 10: jal x0, 0           (halt)
    `IMEM_PATH.mem[0]  = enc_lui (5'd1, 20'h80000);
    `IMEM_PATH.mem[1]  = enc_addi(5'd2, 5'd1, 12'h020);
    `IMEM_PATH.mem[2]  = enc_lhu (5'd3, 5'd2, 12'h000);
    `IMEM_PATH.mem[3]  = enc_lbu (5'd4, 5'd2, 12'h001);
    `IMEM_PATH.mem[4]  = enc_sh  (5'd3, 5'd1, 12'h000);
    `IMEM_PATH.mem[5]  = enc_addi(5'd5, 5'd0, 12'h05A);
    `IMEM_PATH.mem[6]  = enc_sb  (5'd5, 5'd1, 12'h000);
    `IMEM_PATH.mem[7]  = enc_addi(5'd6, 5'd0, 12'h03C);
    `IMEM_PATH.mem[8]  = enc_sb  (5'd6, 5'd1, 12'h001);
    `IMEM_PATH.mem[9]  = enc_lhu (5'd7, 5'd1, 12'h000);
    `IMEM_PATH.mem[10] = enc_jal (5'd0, 21'd0);

    cpu_switches = 16'hA5C3;
    cpu_rst      = 1'b1;
    repeat (4) @(posedge clk);
    @(negedge clk);
    cpu_rst = 1'b0;

    // Step through instructions and sample leds after each store
    // posedge 1: lui x1, sync1<=A5C3
    // posedge 2: addi x2, sync2<=A5C3
    // posedge 3: lhu x3
    // posedge 4: lbu x4
    // posedge 5: sh x3 -> leds=A5C3
    repeat (5) @(posedge clk); #1;
    seen_a5c3 = cpu_leds;
    check_eq16(seen_a5c3, 16'hA5C3, "cpu sh leds");

    // posedge 6: addi x5
    // posedge 7: sb x5, 0(x1) -> leds=A55A
    repeat (2) @(posedge clk); #1;
    seen_a55a = cpu_leds;
    check_eq16(seen_a55a, 16'hA55A, "cpu sb +0 leds");

    // posedge 8: addi x6
    // posedge 9: sb x6, 1(x1) -> leds=3C5A
    repeat (2) @(posedge clk); #1;
    seen_3c5a = cpu_leds;
    check_eq16(seen_3c5a, 16'h3C5A, "cpu sb +1 leds");

    // posedge 10: lhu x7, 0(x1)
    @(posedge clk); #1;
    check_eq32(`RF_PATH.mem[3], 32'h0000_A5C3, "cpu lhu switches x3");
    check_eq32(`RF_PATH.mem[4], 32'h0000_00A5, "cpu lbu switches+1 x4");
    check_eq32(`RF_PATH.mem[7], 32'h0000_3C5A, "cpu lhu leds x7");
    check_eq16(cpu_leds, 16'h3C5A, "cpu final leds");

    if (error_cnt == 0) begin
      $display("ALL MMIO TESTS PASSED!");
      $finish;
    end else begin
      $display("MMIO TESTS FAILED with %0d error(s).", error_cnt);
      $fatal(1);
    end
  end

endmodule
