module Counter #(
    parameter N = 8  // number of digits
) (
    input clk,
    input rst,
    input en,
    output [N*4-1:0] out
);

wire [N-2: 0] nine;

genvar i;
generate
    for (i = 0; i < N; i = i + 1) begin : gen_digits
        wire [3:0] digits;
        wire ce;

        if (i == 0) begin : gen_first_ce
            assign ce = en;
        end else begin : gen_other_ce
            assign ce = en & (&nine[i-1: 0]);
        end

        if (i + 1 < N) begin : gen_nine
            assign nine[i] = (digits == 4'd9);
        end

        REGISTER_R_CE #(
            .N(4)
        ) regi (
            .clk(clk),
            .rst(rst),
            .ce(ce),
            .d((digits == 4'd9) ? 4'd0 : (digits + 4'd1)),
            .q(digits)
        );

        assign out[i * 4 + 3: i * 4] = digits;
    end
endgenerate

endmodule
