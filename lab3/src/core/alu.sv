`include "control_signals.vh"

module alu #(
    parameter DWIDTH = 32
) (
    input [DWIDTH-1:0] a,
    input [DWIDTH-1:0] b,
    input [`ALUOP_WIDTH-1:0] sel,
    output reg [DWIDTH-1:0] y
);

    always @(*) begin
        case (sel)
            `ALU_ADD  :     y = a + b;
            `ALU_SUB  :     y = a - b;

            `ALU_AND  :     y = a & b;
            `ALU_OR   :     y = a | b;
            `ALU_XOR  :     y = a ^ b;
            
            `ALU_SLL  :     y = a << b[4: 0];
            `ALU_SRL  :     y = $unsigned(a) >> b[4: 0];
            `ALU_SRA  :     y = $signed(a) >>> b[4: 0];

            `ALU_SLT  :     y = ($signed(a) < $signed(b));
            `ALU_SLTU :     y = ($unsigned(a) < $unsigned(b));

            `ALU_A    :     y = a;
            `ALU_B    :     y = b;
            default:      y = {DWIDTH{1'bx}};
        endcase
    end

endmodule
