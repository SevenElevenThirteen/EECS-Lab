`timescale 1ns/1ns

`include "opcode.vh"
`include "mem_path.vh"

module tb_full_test();
  reg clk, rst;
  parameter CPU_CLOCK_PERIOD = 10; // 100 MHz
  parameter CPU_CLOCK_FREQ   = 1_000_000_000 / CPU_CLOCK_PERIOD;
  localparam BAUD_RATE       = 115200;
  localparam BAUD_PERIOD     = 1_000_000_000 / BAUD_RATE;
  localparam FPGA_LED_NUM    = 16;
  localparam FPGA_SWITCH_NUM = 16;
  localparam TIMEOUT_CYCLE   = 2_000_000;

  initial clk = 0;
  always #(CPU_CLOCK_PERIOD/2) clk = ~clk;

  wire serial_out;
  wire [FPGA_LED_NUM-1:0] leds;
  reg  [FPGA_SWITCH_NUM-1:0] switches;

  cpu #(
    .CPU_CLOCK_FREQ(CPU_CLOCK_FREQ),
    .RESET_PC(32'h1000_0000),
    .BAUD_RATE(BAUD_RATE),
    .FPGA_LED_NUM(FPGA_LED_NUM),
    .FPGA_SWITCH_NUM(FPGA_SWITCH_NUM),
    .LEDS_BASE_ADDR(32'h8000_0000),
    .UART_CNTL_ADDR(32'h8000_0010),
    .UART_RX_DATA_ADDR(32'h8000_0014),
    .UART_TX_DATA_ADDR(32'h8000_0018),
    .SWITCHES_BASE_ADDR(32'h8000_0020)
  ) cpu (
    .clk(clk),
    .rst(rst),
    .leds(leds),
    .switches(switches),
    .serial_in(1'b1),
    .serial_out(serial_out)
  );

  integer i;
  reg [9:0] rx_frame;
  reg [7:0] rx_ch;
  reg [7:0] line_buf [0:63];
  integer   line_len = 0;
  integer   done = 0;
  integer   failed = 0;
  integer   total_chars = 0;
  reg [31:0] perf_cycles_snap;
  reg [31:0] perf_instret_snap;
  reg [31:0] perf_data_stalls_snap;
  reg [31:0] perf_ctrl_stalls_snap;

  function automatic integer line_is_all_pass;
    begin
      line_is_all_pass = (line_len == 8 &&
        line_buf[0] == "A" && line_buf[1] == "L" && line_buf[2] == "L" && line_buf[3] == " " &&
        line_buf[4] == "P" && line_buf[5] == "A" && line_buf[6] == "S" && line_buf[7] == "S");
    end
  endfunction

  function automatic integer line_is_fail;
    begin
      line_is_fail = (line_len == 4 &&
        line_buf[0] == "F" && line_buf[1] == "A" && line_buf[2] == "I" && line_buf[3] == "L");
    end
  endfunction

  task recv_uart_byte;
    output [7:0] ch;
    begin
      wait (serial_out === 1'b0);
      for (i = 0; i < 10; i = i + 1) begin
        #(BAUD_PERIOD / 2);
        rx_frame[i] = serial_out;
        #(BAUD_PERIOD / 2);
      end
      if (rx_frame[0] !== 1'b0 || rx_frame[9] !== 1'b1) begin
        $display("[FAIL] UART framing error: start=%b stop=%b payload=0x%02h",
                 rx_frame[0], rx_frame[9], rx_frame[8:1]);
        failed = 1;
      end
      ch = rx_frame[8:1];
    end
  endtask

  initial begin
    // Omit VCD dump by default (long UART simulation would create ~900 MB VCD).
    #1;
    // Zero-initialize IMEM and DMEM first to avoid warnings / X values
    for (i = 0; i < `IMEM_PATH.DEPTH; i = i + 1) `IMEM_PATH.mem[i] = 32'b0;
    for (i = 0; i < `DMEM_PATH.DEPTH; i = i + 1) `DMEM_PATH.mem[i] = 32'b0;
    $readmemh("../sw/full_test/full_test.hex", `IMEM_PATH.mem);
    $readmemh("../sw/full_test/full_test.hex", `DMEM_PATH.mem);

    switches = 16'h5A3C;
    rst = 1'b1;
    repeat (10) @(posedge clk);
    @(negedge clk);
    rst = 1'b0;

    $display("=== Running full_test.hex on CPU (switches=16'h%04h) ===", switches);

    while (!done) begin
      recv_uart_byte(rx_ch);
      total_chars = total_chars + 1;
      $write("%c", rx_ch);
      if (rx_ch == 8'h0a) begin
        if (line_is_all_pass()) begin
          done = 1;
        end else if (line_is_fail()) begin
          failed = 1;
          done = 1;
        end
        line_len = 0;
      end else if (rx_ch != 8'h0d) begin
        if (line_len < 64) begin
          line_buf[line_len] = rx_ch;
          line_len = line_len + 1;
        end
      end
    end

    // Snapshot LEDs and performance counters
    repeat (10) @(posedge clk);
    perf_cycles_snap      = cpu.perf_cycles;
    perf_instret_snap     = cpu.perf_instret;
    perf_data_stalls_snap = cpu.perf_data_stalls;
    perf_ctrl_stalls_snap = cpu.perf_ctrl_stalls;

    $display("=== full_test finished ===");
    $display("UART chars received : %0d", total_chars);
    $display("Final FPGA LEDs     : 16'h%04h (expected 16'h00ff)", leds);
    $display("Perf counters       : cycles=%0d, instret=%0d, data_stalls=%0d, ctrl_stalls=%0d, CPI=%.3f",
             perf_cycles_snap, perf_instret_snap, perf_data_stalls_snap, perf_ctrl_stalls_snap,
             (perf_instret_snap > 0) ? (1.0 * perf_cycles_snap / perf_instret_snap) : 0.0);

    if (failed || leds !== 16'h00FF) begin
      $display("[FAIL] full_test verification failed!");
      $fatal(1);
    end else begin
      $display("[PASS] ALL full_test checks PASSED!");
      $finish;
    end
  end

  initial begin
    repeat (TIMEOUT_CYCLE) @(posedge clk);
    $display("[FAIL] Timeout after %0d cycles!", TIMEOUT_CYCLE);
    $fatal(1);
  end
endmodule
