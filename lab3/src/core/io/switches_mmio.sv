module switches_mmio #(
    parameter FPGA_SWITCH_NUM = 16,
    parameter SWITCHES_BASE_ADDR = 32'h8000_0020
) (
    input clk,
    input rst,

    input [31:0] addr,
    input [31:0] din,
    input [3:0] wbe,
    output [31:0] dout,

    input [FPGA_SWITCH_NUM-1:0] switches
);

    wire addr_match = (addr[31:2] == SWITCHES_BASE_ADDR[31:2]);

    wire [FPGA_SWITCH_NUM-1:0] switches_sync1;
    wire [FPGA_SWITCH_NUM-1:0] switches_sync2;

    REGISTER_R #(
        .N(FPGA_SWITCH_NUM),
        .INIT({FPGA_SWITCH_NUM{1'b0}})
    ) sync_stage1 (
        .q(switches_sync1),
        .d(switches),
        .clk(clk),
        .rst(rst)
    );

    REGISTER_R #(
        .N(FPGA_SWITCH_NUM),
        .INIT({FPGA_SWITCH_NUM{1'b0}})
    ) sync_stage2 (
        .q(switches_sync2),
        .d(switches_sync1),
        .clk(clk),
        .rst(rst)
    );

    reg [31:0] switches_ext;

    always @(*) begin
        switches_ext = 32'b0;
        switches_ext[FPGA_SWITCH_NUM-1:0] = switches_sync2;
    end

    assign dout = addr_match ? switches_ext : 32'b0;

endmodule