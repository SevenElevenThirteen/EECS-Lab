`include "control_signals.vh"

module immediate_generator (
    input      [               31:7] instr,
    input      [`IMM_TYPE_WIDTH-1:0] imm_sel,
    output reg [               31:0] imm_out
);

    always @(*) begin
        case (imm_sel)
            `IMM_I: imm_out = instr[31: 20];
            `IMM_S: imm_out = (instr[31: 25] << 5) | instr[11: 7];
            `IMM_B: imm_out = (instr[31] << 12) | (instr[7] << 11) 
                                | (instr[30: 25] << 5) | (instr[11: 8] << 1);
            `IMM_U: imm_out = instr[31: 12] << 12;
            `IMM_J: imm_out = (instr[31] << 20) | (instr[19: 12] << 12)
                                | (instr[20] << 11) | (instr[30: 21] << 1);
            default: imm_out = {32{1'bx}};
        endcase
    end

endmodule