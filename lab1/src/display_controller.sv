module DisplayController #(
    parameter N = 8
) (
    input clk,
    input [N * 7 - 1: 0] in,
    output [6: 0] seg,
    output [N - 1: 0] an
);

localparam WIDTH = $clog2(N);

wire [WIDTH - 1: 0] index;

REGISTER #(
    .N(WIDTH)
) cnt (
    .clk(clk),
    .d((index == WIDTH'(N - 1)) ? WIDTH'(0) : (index + WIDTH'(1))),
    .q(index)
);

assign an = ~({{(N - 1){1'b0}}, 1'b1} << index);

wire [6: 0] digit [0: N - 1];

genvar i;
generate
    for (i = 0; i < N; i = i + 1) begin: get_digit
        assign digit[i] = in[i * 7 +: 7];
    end
endgenerate

assign seg = digit[index];

endmodule
