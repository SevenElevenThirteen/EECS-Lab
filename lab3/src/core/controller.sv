`include "opcode.vh"
`include "control_signals.vh"

module controller #(
    parameter DWIDTH = 32
) (
    // instruction input
    input [DWIDTH-1:0] instr,
    // next_pc select
    output reg pc_sel, // PC_PLUS_4 / PC_ALU, total = 2
    // immediate select
    output reg [`IMM_TYPE_WIDTH-1:0] imm_sel, // IMM_I/S/B/U/J, total = 5
    // register file write enable
    output reg rf_we, // write back to rd
    // branch comparator signals
    input br_eq,
    input br_lt,
    output reg br_un, // unsigned cmp or signed cmp
    // alu inputs select
    output reg a_sel, // A_REG / A_PC, total = 2
    output reg b_sel, // B_REG / B_IMM, total = 2
    // alu op signals
    output reg [`ALUOP_WIDTH-1:0] alu_sel, // ALU_ADD - ALU_B, total = 12
    // dmem signals
    output reg [`ST_TYPE_WIDTH-1:0] st_sel, // ST_BYTE / HALF / WORD, total = 3
    output reg [`LD_TYPE_WIDTH-1:0] ld_sel, // LD_BYTE / BYTE_UN / HALF / HALF_UN / WORD, total = 5
    // writeback mux select (to rd)
    output reg [`WB_TYPE_WIDTH-1:0] wb_sel // WB_MEM / WB_ALU / WB_PC, total = 3
);

    wire [6: 0] opcode = instr[6: 0];
    wire [2: 0] func3 = instr[14: 12];
    wire func1 = instr[30];

    always @(*) begin
        pc_sel = `PC_PLUS_4;
        imm_sel = `IMM_I;
        rf_we = 1;
        br_un = 0;
        a_sel = `A_REG; b_sel = `B_IMM; alu_sel = `ALU_ADD;
        st_sel = 0; ld_sel = 3'b111; // if no store command, st_sel must be 0
        wb_sel = `WB_ALU;

        case (opcode)
            /*=============== Upper Imm, U-Type ===============*/
            `OPC_LUI: begin
                imm_sel = `IMM_U;
                alu_sel = `ALU_B;
            end
            `OPC_AUIPC: begin
                imm_sel = `IMM_U;
                a_sel = `A_PC; alu_sel = `ALU_ADD;
            end

            /*=============== Jump ===============*/
            `OPC_JAL: begin
                pc_sel = `PC_ALU;
                imm_sel = `IMM_J;
                a_sel = `A_PC;
                wb_sel = `WB_PC;
            end
            `OPC_JALR: begin
                pc_sel = `PC_ALU;
                wb_sel = `WB_PC;
            end

            /*=============== Branch, B-Type ===============*/
            `OPC_BRANCH: begin
                imm_sel = `IMM_B;
                rf_we = 0;
                br_un = (func3 == `FNC_BLTU || func3 == `FNC_BGEU);
                a_sel = `A_PC;

                case (func3)
                    `FNC_BEQ:  pc_sel = (br_eq  ? `PC_ALU : `PC_PLUS_4);
                    `FNC_BNE:  pc_sel = (!br_eq ? `PC_ALU : `PC_PLUS_4);
                    `FNC_BLT, 
                    `FNC_BLTU: pc_sel = (br_lt  ? `PC_ALU : `PC_PLUS_4);
                    `FNC_BGE, 
                    `FNC_BGEU: pc_sel = (!br_lt ? `PC_ALU : `PC_PLUS_4);
                    default:   pc_sel = `PC_PLUS_4;
                endcase
            end

            /*=============== Load, I-Type ===============*/
            `OPC_LOAD: begin
                wb_sel = `WB_MEM;
                case (func3)
                    `FNC_LB : ld_sel = `LD_BYTE;
                    `FNC_LH : ld_sel = `LD_HALF;
                    `FNC_LW : ld_sel = `LD_WORD;
                    `FNC_LBU: ld_sel = `LD_BYTE_UN;
                    `FNC_LHU: ld_sel = `LD_HALF_UN;
                    default:  ld_sel = 3'b111;
                endcase
            end

            /*=============== Store, S-Type ===============*/
            `OPC_STORE: begin
                imm_sel = `IMM_S;
                rf_we = 0;
                case (func3)
                    `FNC_SB: st_sel = `ST_BYTE;
                    `FNC_SH: st_sel = `ST_HALF;
                    `FNC_SW: st_sel = `ST_WORD;
                    default: st_sel = 0;
                endcase
            end

            /*=============== ALU: Reg with Imm/Reg,  I/R-Type ===============*/
            `OPC_ARI_ITYPE,
            `OPC_ARI_RTYPE: begin
                b_sel = (opcode == `OPC_ARI_ITYPE ? `B_IMM : `B_REG);
                case (func3)
                    `FNC_ADD_SUB: alu_sel = ((func1 == `FNC2_ADD || opcode == `OPC_ARI_ITYPE) // ADDI does not have SUBI !
                                             ? `ALU_ADD : `ALU_SUB);
                    `FNC_SLL    : alu_sel = `ALU_SLL;
                    `FNC_SLT    : alu_sel = `ALU_SLT;
                    `FNC_SLTU   : alu_sel = `ALU_SLTU;
                    `FNC_XOR    : alu_sel = `ALU_XOR;
                    `FNC_OR     : alu_sel = `ALU_OR;
                    `FNC_AND    : alu_sel = `ALU_AND;
                    `FNC_SRL_SRA: alu_sel = (func1 == `FNC2_SRL ? `ALU_SRL : `ALU_SRA);
                    default:      alu_sel = `ALU_A;
                endcase
            end

            default: begin end
        endcase
    end

endmodule
