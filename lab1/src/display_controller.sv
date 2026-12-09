module DisplayController #(
    parameter N = 8,
    parameter DEPTH = 17
) (
    input clk,
    input [N * 7 - 1: 0] in,
    output [6: 0] seg,
    output [N - 1: 0] an
);

    wire [DEPTH - 1: 0] loop;

    for (genvar i = 0; i < DEPTH; i = i + 1) begin: adjust_freq
        wire cl = ((i == 0) ? clk : loop[i - 1]);
        REGISTER #() regi(
            .clk(cl),
            .d(loop[i] ^ 1'd1),
            .q(loop[i])
        );
    end

    localparam WIDTH = $clog2(N);
    wire [WIDTH - 1: 0] index;
    REGISTER #(
        .N(WIDTH)
    ) cnt (
        .clk(loop[DEPTH - 1]),
        .d((index == WIDTH'(N - 1)) ? WIDTH'(0) : (index + WIDTH'(1))),
        .q(index)
    );

    assign an = ~({{(N - 1){1'b0}}, 1'b1} << index);

    wire [6: 0] digit [0: N - 1];
    for (genvar i = 0; i < N; i = i + 1) begin: get_digit
        assign digit[i] = in[i * 7 +: 7];
    end

    assign seg = digit[index];

endmodule
