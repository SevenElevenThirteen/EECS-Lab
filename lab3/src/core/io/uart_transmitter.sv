module uart_transmitter #(
    parameter CLOCK_FREQ = 100_000_000,
    parameter BAUD_RATE = 115_200)
(
    input clk,
    input reset,

    input [7:0] data_in,
    input data_in_valid,
    output data_in_ready,

    output serial_out
);
    localparam  SYMBOL_EDGE_TIME    =   CLOCK_FREQ / BAUD_RATE;
    localparam  CLOCK_COUNTER_WIDTH =   $clog2(SYMBOL_EDGE_TIME);

    wire fire = data_in_valid & data_in_ready;

    wire start;
    wire start_ce;
    wire start_rst;
    REGISTER_R_CE #() start_reg (
        .q(start),
        .d(1'b1),
        .ce(start_ce),
        .rst(start_rst),
        .clk(clk)
    );

    wire [3: 0] bit_cnt;
    wire bit_cnt_ce;
    wire bit_cnt_rst;
    REGISTER_R_CE #(
        .N(4)
    ) bit_cnt_reg (
        .q(bit_cnt),
        .d(bit_cnt + 4'b1),
        .ce(bit_cnt_ce),
        .rst(bit_cnt_rst),
        .clk(clk)
    );

    wire [CLOCK_COUNTER_WIDTH - 1: 0] clock;
    wire clock_ce;
    wire clock_rst;
    REGISTER_R_CE #(
        .N(CLOCK_COUNTER_WIDTH)
    ) clock_reg (
        .q(clock),
        .d(clock + CLOCK_COUNTER_WIDTH'(1)),
        .ce(clock_ce),
        .rst(clock_rst),
        .clk(clk)
    );
    
    wire ready_ce;
    wire ready_rst;
    REGISTER_R_CE #(
        .N(1),
        .INIT(1'b1)
    ) ready_reg (
        .q(data_in_ready),
        .d(1'b0),
        .ce(ready_ce),
        .rst(ready_rst),
        .clk(clk)
    );
    
    wire [9: 0] data;
    wire [9: 0] data_nxt;
    wire data_ce;
    wire data_rst;
    REGISTER_R_CE #(
        .N(10),
        .INIT({10{1'b1}})
    ) data_reg (
        .q(data),
        .d(data_nxt),
        .ce(data_ce),
        .rst(data_rst),
        .clk(clk)
    );

    wire done = (bit_cnt == 10);
    wire add = (clock + 1 == SYMBOL_EDGE_TIME);

    assign data_nxt = fire ? {1'b1, data_in, 1'b0} : {1'b1, data[9: 1]};
    assign data_ce = fire | add;
    assign data_rst = reset | done;
    assign serial_out = data[0];

    assign start_ce = fire & (bit_cnt == 0);
    assign start_rst = reset | done;

    assign clock_ce = start;
    assign clock_rst = reset | done | add;

    assign bit_cnt_ce = add;
    assign bit_cnt_rst = reset | done;

    assign ready_ce = fire;
    assign ready_rst = reset | done;

endmodule
