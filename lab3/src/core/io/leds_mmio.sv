module leds_mmio #(
    parameter FPGA_LED_NUM = 16,
    parameter LEDS_BASE_ADDR = 32'h8000_0000
) (
    input clk,
    input rst,

    input [31:0] addr,
    input [31:0] din,
    input [3:0] wbe,
    output [31:0] dout,

    output [FPGA_LED_NUM-1:0] leds
);

    wire addr_match = (addr[31:2] == LEDS_BASE_ADDR[31:2]);

    wire [FPGA_LED_NUM-1:0] leds_q;
    reg  [31:0] leds_ext;

    always @(*) begin
        leds_ext = 32'b0;
        leds_ext[FPGA_LED_NUM-1:0] = leds_q;
    end

    wire [31:0] leds_next_ext = {
        wbe[3] ? din[31:24] : leds_ext[31:24],
        wbe[2] ? din[23:16] : leds_ext[23:16],
        wbe[1] ? din[15:8]  : leds_ext[15:8],
        wbe[0] ? din[7:0]   : leds_ext[7:0]
    };

    REGISTER_R_CE #(
        .N(FPGA_LED_NUM),
        .INIT({FPGA_LED_NUM{1'b0}})
    ) leds_reg (
        .q(leds_q),
        .d(leds_next_ext[FPGA_LED_NUM-1:0]),
        .clk(clk),
        .rst(rst),
        .ce(addr_match && (|wbe))
    );

    assign leds = leds_q;
    assign dout = addr_match ? leds_ext : 32'b0;

endmodule