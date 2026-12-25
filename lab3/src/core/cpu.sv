`include "opcode.vh"
`include "control_signals.vh"

module cpu # (
    parameter CPU_CLOCK_FREQ = 100_000_000,
    parameter RESET_PC = 32'h4000_0000,
    parameter BAUD_RATE = 115200,
    parameter PROG_MIF_HEX = "",
    parameter FPGA_LED_NUM = 16,
    parameter FPGA_SWITCH_NUM = 16,
    parameter LEDS_BASE_ADDR = 32'h8000_0000,
    parameter UART_CNTL_ADDR = 32'h8000_0010,
    parameter UART_RX_DATA_ADDR = 32'h8000_0014,
    parameter UART_TX_DATA_ADDR = 32'h8000_0018,
    parameter SWITCHES_BASE_ADDR = 32'h8000_0020
) (
    input clk,
    input rst,
    output [FPGA_LED_NUM-1:0] leds,
    input [FPGA_SWITCH_NUM-1:0] switches,
    input serial_in,
    output serial_out
);
    localparam DWIDTH = 32;
    localparam IMEM_AWIDTH = 10;
    localparam DMEM_AWIDTH = 12;
    localparam RF_AWIDTH = 5;

    //==========================================================================
    // Pipeline Control Signals (Step 2: Pure-Stall Data & Control Hazards)
    //==========================================================================
    wire data_stall;
    wire id_is_ctrl;
    wire ex_is_ctrl;

    // Priority: ex_is_ctrl > data_stall > id_is_ctrl > normal
    wire pc_ce       = ex_is_ctrl ? 1'b1 : (data_stall || id_is_ctrl) ? 1'b0 : 1'b1;
    wire if_id_ce    = ex_is_ctrl ? 1'b1 : (data_stall) ? 1'b0 : 1'b1;
    wire if_id_flush = ex_is_ctrl ? 1'b1 : (data_stall) ? 1'b0 : id_is_ctrl;
    wire id_ex_flush = ex_is_ctrl ? 1'b0 : data_stall;

    //==========================================================================
    // Stage 1: IF (Instruction Fetch)
    //==========================================================================
    wire [DWIDTH-1:0] if_pc;
    wire [DWIDTH-1:0] if_pc_plus_4 = if_pc + 32'd4;
    wire [DWIDTH-1:0] ex_pc;
    wire [DWIDTH-1:0] ex_target_pc;
    wire              ex_pc_sel;
    wire [DWIDTH-1:0] next_pc = ex_is_ctrl
                                ? ((ex_pc_sel == `PC_ALU) ? ex_target_pc : (ex_pc + 32'd4))
                                : if_pc_plus_4;

    REGISTER_R_CE #(
        .N(DWIDTH),
        .INIT(RESET_PC)
    ) pc_reg (
        .q(if_pc),
        .d(next_pc),
        .ce(pc_ce),
        .rst(rst),
        .clk(clk)
    );

    wire [IMEM_AWIDTH-1:0] imem_raddr = if_pc[IMEM_AWIDTH+1:2];
    wire [DWIDTH-1:0]      imem_dout;

    imem #(
        .DWIDTH(DWIDTH),
        .AWIDTH(IMEM_AWIDTH),
        .PROG_MIF_HEX(PROG_MIF_HEX)
    ) imem_inst (
        .raddr(imem_raddr),
        .dout(imem_dout)
    );

    wire              if_valid = 1'b1;
    wire [DWIDTH-1:0] if_instr = imem_dout;

    //==========================================================================
    // IF/ID Pipeline Register
    //==========================================================================
    wire              id_valid;
    wire [DWIDTH-1:0] id_pc;
    wire [DWIDTH-1:0] id_instr;

    wire if_id_rst = rst | if_id_flush;

    REGISTER_R_CE #(.N(1),      .INIT(1'b0))      if_id_valid_reg (.q(id_valid), .d(if_valid), .ce(if_id_ce), .rst(if_id_rst), .clk(clk));
    REGISTER_R_CE #(.N(DWIDTH), .INIT(RESET_PC))  if_id_pc_reg    (.q(id_pc),    .d(if_pc),    .ce(if_id_ce), .rst(if_id_rst), .clk(clk));
    REGISTER_R_CE #(.N(DWIDTH), .INIT(`INST_NOP)) if_id_instr_reg (.q(id_instr), .d(if_instr), .ce(if_id_ce), .rst(if_id_rst), .clk(clk));

    //==========================================================================
    // Stage 2: ID (Instruction Decode & Register Read)
    //==========================================================================
    wire [6:0] id_opcode = id_instr[6:0];
    wire [2:0] id_funct3 = id_instr[14:12];
    wire [4:0] id_rs1    = id_instr[19:15];
    wire [4:0] id_rs2    = id_instr[24:20];
    wire [4:0] id_rd     = id_instr[11:7];

    wire id_is_branch = (id_opcode == `OPC_BRANCH);
    wire id_is_jal    = (id_opcode == `OPC_JAL);
    wire id_is_jalr   = (id_opcode == `OPC_JALR);
    wire id_is_load   = (id_opcode == `OPC_LOAD);
    wire id_is_store  = (id_opcode == `OPC_STORE);

    // Which source registers does the ID instruction actually read?
    wire id_use_rs1 = (id_opcode == `OPC_ARI_RTYPE) ||
                      (id_opcode == `OPC_ARI_ITYPE) ||
                      (id_opcode == `OPC_LOAD)      ||
                      (id_opcode == `OPC_STORE)     ||
                      (id_opcode == `OPC_BRANCH)    ||
                      (id_opcode == `OPC_JALR);
    wire id_use_rs2 = (id_opcode == `OPC_ARI_RTYPE) ||
                      (id_opcode == `OPC_STORE)     ||
                      (id_opcode == `OPC_BRANCH);

    assign id_is_ctrl = id_valid && (id_is_branch || id_is_jal || id_is_jalr);

    // Control Unit (decode in ID; branch decision resolved in EX)
    wire                       cntl_pc_sel_unused;
    wire [`IMM_TYPE_WIDTH-1:0] id_imm_sel;
    wire                       id_rf_we;
    wire                       id_br_un;
    wire                       id_a_sel;
    wire                       id_b_sel;
    wire [`ALUOP_WIDTH-1:0]    id_alu_sel;
    wire [`ST_TYPE_WIDTH-1:0]  id_st_sel;
    wire [`LD_TYPE_WIDTH-1:0]  id_ld_sel;
    wire [`WB_TYPE_WIDTH-1:0]  id_wb_sel;

    controller #(
        .DWIDTH(DWIDTH)
    ) cntl_inst (
        .instr(id_instr),
        .pc_sel(cntl_pc_sel_unused),
        .imm_sel(id_imm_sel),
        .rf_we(id_rf_we),
        .br_eq(1'b0),
        .br_lt(1'b0),
        .br_un(id_br_un),
        .a_sel(id_a_sel),
        .b_sel(id_b_sel),
        .alu_sel(id_alu_sel),
        .st_sel(id_st_sel),
        .ld_sel(id_ld_sel),
        .wb_sel(id_wb_sel)
    );

    // Immediate Generator
    wire [DWIDTH-1:0] id_imm;
    immediate_generator immgen_inst (
        .instr(id_instr[31:7]),
        .imm_sel(id_imm_sel),
        .imm_out(id_imm)
    );

    // Register File (read in ID, write in WB) + WB->ID write-before-read bypass
    wire [RF_AWIDTH-1:0] rf_waddr;
    wire [DWIDTH-1:0]    rf_din;
    wire                 rf_we;
    wire [DWIDTH-1:0]    rf_dout0, rf_dout1;
    wire                 wb_writes_rd;
    wire [4:0]           wb_rd;
    reg  [DWIDTH-1:0]    wb_data;

    register_file #(
        .DWIDTH(DWIDTH),
        .AWIDTH(RF_AWIDTH)
    ) rf_inst (
        .raddr0(id_rs1),
        .raddr1(id_rs2),
        .dout0(rf_dout0),
        .dout1(rf_dout1),
        .waddr(rf_waddr),
        .din(rf_din),
        .we(rf_we),
        .clk(clk)
    );

    wire [DWIDTH-1:0] id_rs1_val = (wb_writes_rd && (wb_rd == id_rs1)) ? wb_data : rf_dout0;
    wire [DWIDTH-1:0] id_rs2_val = (wb_writes_rd && (wb_rd == id_rs2)) ? wb_data : rf_dout1;

    //==========================================================================
    // ID/EX Pipeline Register
    //==========================================================================
    wire                      ex_valid;
    wire [DWIDTH-1:0]         ex_rs1_val, ex_rs2_val, ex_imm;
    wire [4:0]                ex_rs1, ex_rs2, ex_rd;
    wire [2:0]                ex_funct3;
    wire                      ex_a_sel, ex_b_sel, ex_br_un;
    wire [`ALUOP_WIDTH-1:0]   ex_alu_sel;
    wire                      ex_is_branch, ex_is_jal, ex_is_jalr;
    wire [`ST_TYPE_WIDTH-1:0] ex_st_sel;
    wire [`LD_TYPE_WIDTH-1:0] ex_ld_sel;
    wire                      ex_is_load, ex_is_store;
    wire                      ex_rf_we;
    wire [`WB_TYPE_WIDTH-1:0] ex_wb_sel;

    wire id_ex_rst = rst | id_ex_flush;

    REGISTER_R #(.N(1),               .INIT(1'b0))       id_ex_valid_reg     (.q(ex_valid),     .d(id_valid),     .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(DWIDTH),          .INIT(RESET_PC))   id_ex_pc_reg        (.q(ex_pc),        .d(id_pc),        .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(DWIDTH),          .INIT(32'b0))      id_ex_rs1_val_reg   (.q(ex_rs1_val),   .d(id_rs1_val),   .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(DWIDTH),          .INIT(32'b0))      id_ex_rs2_val_reg   (.q(ex_rs2_val),   .d(id_rs2_val),   .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(DWIDTH),          .INIT(32'b0))      id_ex_imm_reg       (.q(ex_imm),       .d(id_imm),       .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(5),               .INIT(5'b0))       id_ex_rs1_reg       (.q(ex_rs1),       .d(id_rs1),       .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(5),               .INIT(5'b0))       id_ex_rs2_reg       (.q(ex_rs2),       .d(id_rs2),       .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(5),               .INIT(5'b0))       id_ex_rd_reg        (.q(ex_rd),        .d(id_rd),        .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(3),               .INIT(3'b0))       id_ex_funct3_reg    (.q(ex_funct3),    .d(id_funct3),    .rst(id_ex_rst), .clk(clk));

    REGISTER_R #(.N(1),               .INIT(`A_REG))     id_ex_a_sel_reg     (.q(ex_a_sel),     .d(id_a_sel),     .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(1),               .INIT(`B_IMM))     id_ex_b_sel_reg     (.q(ex_b_sel),     .d(id_b_sel),     .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(`ALUOP_WIDTH),    .INIT(`ALU_ADD))   id_ex_alu_sel_reg   (.q(ex_alu_sel),   .d(id_alu_sel),   .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(1),               .INIT(1'b0))       id_ex_br_un_reg     (.q(ex_br_un),     .d(id_br_un),     .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(1),               .INIT(1'b0))       id_ex_is_br_reg     (.q(ex_is_branch), .d(id_is_branch), .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(1),               .INIT(1'b0))       id_ex_is_jal_reg    (.q(ex_is_jal),    .d(id_is_jal),    .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(1),               .INIT(1'b0))       id_ex_is_jalr_reg   (.q(ex_is_jalr),   .d(id_is_jalr),   .rst(id_ex_rst), .clk(clk));

    REGISTER_R #(.N(`ST_TYPE_WIDTH),  .INIT(2'b0))       id_ex_st_sel_reg    (.q(ex_st_sel),    .d(id_st_sel),    .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(`LD_TYPE_WIDTH),  .INIT(3'b111))     id_ex_ld_sel_reg    (.q(ex_ld_sel),    .d(id_ld_sel),    .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(1),               .INIT(1'b0))       id_ex_is_load_reg   (.q(ex_is_load),   .d(id_is_load),   .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(1),               .INIT(1'b0))       id_ex_is_store_reg  (.q(ex_is_store),  .d(id_is_store),  .rst(id_ex_rst), .clk(clk));

    REGISTER_R #(.N(1),               .INIT(1'b0))       id_ex_rf_we_reg     (.q(ex_rf_we),     .d(id_rf_we),     .rst(id_ex_rst), .clk(clk));
    REGISTER_R #(.N(`WB_TYPE_WIDTH),  .INIT(`WB_ALU))    id_ex_wb_sel_reg    (.q(ex_wb_sel),    .d(id_wb_sel),    .rst(id_ex_rst), .clk(clk));

    //==========================================================================
    // Stage 3: EX (Execute, Data Forwarding & Branch Resolution)
    //==========================================================================
    wire              mem_fwd_en;
    wire [4:0]        mem_rd;
    wire [DWIDTH-1:0] mem_fwd_data;
    wire              wb_fwd_en;

    // Forwarding muxes for EX operands (priority: EX/MEM > MEM/WB > ID/EX)
    reg [DWIDTH-1:0] ex_rs1_fwd, ex_rs2_fwd;
    always @(*) begin
        if (mem_fwd_en && (mem_rd == ex_rs1))
            ex_rs1_fwd = mem_fwd_data;
        else if (wb_fwd_en && (wb_rd == ex_rs1))
            ex_rs1_fwd = wb_data;
        else
            ex_rs1_fwd = ex_rs1_val;
    end

    always @(*) begin
        if (mem_fwd_en && (mem_rd == ex_rs2))
            ex_rs2_fwd = mem_fwd_data;
        else if (wb_fwd_en && (wb_rd == ex_rs2))
            ex_rs2_fwd = wb_data;
        else
            ex_rs2_fwd = ex_rs2_val;
    end

    wire br_eq, br_lt;
    branch_comparator #(
        .DWIDTH(DWIDTH)
    ) br_comp_inst (
        .a(ex_rs1_fwd),
        .b(ex_rs2_fwd),
        .br_un(ex_br_un),
        .br_eq(br_eq),
        .br_lt(br_lt)
    );

    reg ex_branch_taken;
    always @(*) begin
        case (ex_funct3)
            `FNC_BEQ:             ex_branch_taken = br_eq;
            `FNC_BNE:             ex_branch_taken = !br_eq;
            `FNC_BLT, `FNC_BLTU:  ex_branch_taken = br_lt;
            `FNC_BGE, `FNC_BGEU:  ex_branch_taken = !br_lt;
            default:              ex_branch_taken = 1'b0;
        endcase
    end

    wire [DWIDTH-1:0] alu_a = (ex_a_sel == `A_REG) ? ex_rs1_fwd : ex_pc;
    wire [DWIDTH-1:0] alu_b = (ex_b_sel == `B_REG) ? ex_rs2_fwd : ex_imm;
    wire [DWIDTH-1:0] ex_alu_out;

    alu #(
        .DWIDTH(DWIDTH)
    ) alu_inst (
        .a(alu_a),
        .b(alu_b),
        .y(ex_alu_out),
        .sel(ex_alu_sel)
    );

    assign ex_target_pc = ex_is_jalr ? {ex_alu_out[31:1], 1'b0} : ex_alu_out;
    assign ex_pc_sel    = (ex_valid && (ex_is_jal || ex_is_jalr || (ex_is_branch && ex_branch_taken)))
                          ? `PC_ALU : `PC_PLUS_4;
    assign ex_is_ctrl   = ex_valid && (ex_is_branch || ex_is_jal || ex_is_jalr);

    //==========================================================================
    // EX/MEM Pipeline Register
    //==========================================================================
    wire                      mem_valid;
    wire [DWIDTH-1:0]         mem_pc;
    wire [DWIDTH-1:0]         mem_alu_out;
    wire [DWIDTH-1:0]         mem_rs2_val;
    wire [`ST_TYPE_WIDTH-1:0] mem_st_sel;
    wire [`LD_TYPE_WIDTH-1:0] mem_ld_sel;
    wire                      mem_is_load, mem_is_store;
    wire                      mem_rf_we;
    wire [`WB_TYPE_WIDTH-1:0] mem_wb_sel;

    REGISTER_R #(.N(1),               .INIT(1'b0))     ex_mem_valid_reg    (.q(mem_valid),    .d(ex_valid),    .rst(rst), .clk(clk));
    REGISTER_R #(.N(DWIDTH),          .INIT(RESET_PC)) ex_mem_pc_reg       (.q(mem_pc),       .d(ex_pc),       .rst(rst), .clk(clk));
    REGISTER_R #(.N(DWIDTH),          .INIT(32'b0))    ex_mem_alu_out_reg  (.q(mem_alu_out),  .d(ex_alu_out),  .rst(rst), .clk(clk));
    REGISTER_R #(.N(DWIDTH),          .INIT(32'b0))    ex_mem_rs2_val_reg  (.q(mem_rs2_val),  .d(ex_rs2_fwd),  .rst(rst), .clk(clk));
    REGISTER_R #(.N(5),               .INIT(5'b0))     ex_mem_rd_reg       (.q(mem_rd),       .d(ex_rd),       .rst(rst), .clk(clk));
    REGISTER_R #(.N(`ST_TYPE_WIDTH),  .INIT(2'b0))     ex_mem_st_sel_reg   (.q(mem_st_sel),   .d(ex_st_sel),   .rst(rst), .clk(clk));
    REGISTER_R #(.N(`LD_TYPE_WIDTH),  .INIT(3'b111))   ex_mem_ld_sel_reg   (.q(mem_ld_sel),   .d(ex_ld_sel),   .rst(rst), .clk(clk));
    REGISTER_R #(.N(1),               .INIT(1'b0))     ex_mem_is_load_reg  (.q(mem_is_load),  .d(ex_is_load),  .rst(rst), .clk(clk));
    REGISTER_R #(.N(1),               .INIT(1'b0))     ex_mem_is_store_reg (.q(mem_is_store), .d(ex_is_store), .rst(rst), .clk(clk));
    REGISTER_R #(.N(1),               .INIT(1'b0))     ex_mem_rf_we_reg    (.q(mem_rf_we),    .d(ex_rf_we),    .rst(rst), .clk(clk));
    REGISTER_R #(.N(`WB_TYPE_WIDTH),  .INIT(`WB_ALU))  ex_mem_wb_sel_reg   (.q(mem_wb_sel),   .d(ex_wb_sel),   .rst(rst), .clk(clk));

    // EX/MEM forwarding source (never forward load address!)
    assign mem_fwd_en   = mem_valid && mem_rf_we && (mem_rd != 5'd0) && !mem_is_load;
    assign mem_fwd_data = (mem_wb_sel == `WB_PC) ? (mem_pc + 32'd4) : mem_alu_out;

    //==========================================================================
    // Stage 4: MEM (Data Memory & Memory-Mapped I/O)
    //==========================================================================
    // Gate memory/MMIO address and write-enable with mem_valid so bubbles and
    // non-memory instructions never trigger spurious DMEM writes or UART handshakes.
    wire               mem_is_mem_op = mem_valid && (mem_is_load || mem_is_store);
    wire [DWIDTH-1:0]  mmio_addr     = mem_is_mem_op ? mem_alu_out : 32'b0;
    reg  [DWIDTH-1:0]  mmio_din, mmio_dout;
    reg  [DWIDTH/8-1:0] mmio_wbe;
    reg  [DWIDTH-1:0]  mmio_dout_inner;

    // Store byte-enable and data alignment (sw, sh, sb)
    always @(*) begin
        mmio_wbe = 4'b0;
        mmio_din = 32'b0;
        if (mem_valid && mem_is_store) begin
            case (mem_st_sel)
                `ST_WORD: begin
                    mmio_wbe = 4'b1111;
                    mmio_din = mem_rs2_val;
                end
                `ST_HALF: begin
                    case (mem_alu_out[1:0])
                        2'b00: begin
                            mmio_wbe = 4'b0011;
                            mmio_din = mem_rs2_val;
                        end
                        2'b10: begin
                            mmio_wbe = 4'b1100;
                            mmio_din = mem_rs2_val << 16;
                        end
                        default: begin
                            mmio_wbe = 4'b0;
                            mmio_din = 32'b0;
                        end
                    endcase
                end
                `ST_BYTE: begin
                    case (mem_alu_out[1:0])
                        2'b00: begin
                            mmio_wbe = 4'b0001;
                            mmio_din = mem_rs2_val;
                        end
                        2'b01: begin
                            mmio_wbe = 4'b0010;
                            mmio_din = mem_rs2_val << 8;
                        end
                        2'b10: begin
                            mmio_wbe = 4'b0100;
                            mmio_din = mem_rs2_val << 16;
                        end
                        2'b11: begin
                            mmio_wbe = 4'b1000;
                            mmio_din = mem_rs2_val << 24;
                        end
                    endcase
                end
                default: begin
                    mmio_wbe = 4'b0;
                    mmio_din = 32'b0;
                end
            endcase
        end
    end

    // Data Memory
    wire [DMEM_AWIDTH-1:0] dmem_addr = mmio_addr[DMEM_AWIDTH+1:2];
    wire [DWIDTH/8-1:0]    dmem_wbe  = mmio_wbe;
    wire [DWIDTH-1:0]      dmem_din  = mmio_din;
    wire [DWIDTH-1:0]      dmem_dout;
    wire                   dmem_en   = mem_is_mem_op && (mmio_addr[31] == 1'b0);

    dmem #(
        .DWIDTH(DWIDTH),
        .AWIDTH(DMEM_AWIDTH),
        .PROG_MIF_HEX(PROG_MIF_HEX)
    ) dmem_inst (
        .addr(dmem_addr),
        .wbe(dmem_wbe),
        .din(dmem_din),
        .dout(dmem_dout),
        .en(dmem_en),
        .clk(clk)
    );

    // UART MMIO
    wire [DWIDTH-1:0] uart_mmio_dout;
    uart_mmio #(
        .CLOCK_FREQ(CPU_CLOCK_FREQ),
        .BAUD_RATE(BAUD_RATE),
        .UART_CNTL_ADDR(UART_CNTL_ADDR),
        .UART_RX_DATA_ADDR(UART_RX_DATA_ADDR),
        .UART_TX_DATA_ADDR(UART_TX_DATA_ADDR)
    ) uart_mmio_inst (
        .addr(mmio_addr),
        .din(mmio_din),
        .wbe(mmio_wbe),
        .dout(uart_mmio_dout),
        .serial_in(serial_in),
        .serial_out(serial_out),
        .rst(rst),
        .clk(clk)
    );

    // LEDs MMIO
    wire [DWIDTH-1:0] leds_mmio_dout;
    leds_mmio #(
        .FPGA_LED_NUM(FPGA_LED_NUM),
        .LEDS_BASE_ADDR(LEDS_BASE_ADDR)
    ) leds_mmio_inst (
        .addr(mmio_addr),
        .din(mmio_din),
        .wbe(mmio_wbe),
        .dout(leds_mmio_dout),
        .leds(leds),
        .rst(rst),
        .clk(clk)
    );

    // Switches MMIO
    wire [DWIDTH-1:0] switches_mmio_dout;
    switches_mmio #(
        .FPGA_SWITCH_NUM(FPGA_SWITCH_NUM),
        .SWITCHES_BASE_ADDR(SWITCHES_BASE_ADDR)
    ) switches_mmio_inst (
        .addr(mmio_addr),
        .din(mmio_din),
        .wbe(mmio_wbe),
        .dout(switches_mmio_dout),
        .switches(switches),
        .rst(rst),
        .clk(clk)
    );

    // MMIO read data mux
    always @(*) begin
        if (mmio_addr[31:16] === 16'h8000) begin
            case (mmio_addr[7:4])
                4'h0:    mmio_dout_inner = leds_mmio_dout;
                4'h1:    mmio_dout_inner = uart_mmio_dout;
                4'h2:    mmio_dout_inner = switches_mmio_dout;
                default: mmio_dout_inner = 32'b0;
            endcase
        end else begin
            mmio_dout_inner = dmem_dout;
        end
    end

    // Load data slicing and sign/zero extension (lw, lh, lhu, lb, lbu)
    always @(*) begin
        mmio_dout = 32'b0;
        case (mem_ld_sel)
            `LD_WORD: begin
                mmio_dout = mmio_dout_inner;
            end
            `LD_HALF: begin
                case (mem_alu_out[1:0])
                    2'b00:   mmio_dout = {{16{mmio_dout_inner[15]}}, mmio_dout_inner[15:0]};
                    2'b10:   mmio_dout = {{16{mmio_dout_inner[31]}}, mmio_dout_inner[31:16]};
                    default: mmio_dout = 32'b0;
                endcase
            end
            `LD_HALF_UN: begin
                case (mem_alu_out[1:0])
                    2'b00:   mmio_dout = {16'b0, mmio_dout_inner[15:0]};
                    2'b10:   mmio_dout = {16'b0, mmio_dout_inner[31:16]};
                    default: mmio_dout = 32'b0;
                endcase
            end
            `LD_BYTE: begin
                case (mem_alu_out[1:0])
                    2'b00: mmio_dout = {{24{mmio_dout_inner[7]}},  mmio_dout_inner[7:0]};
                    2'b01: mmio_dout = {{24{mmio_dout_inner[15]}}, mmio_dout_inner[15:8]};
                    2'b10: mmio_dout = {{24{mmio_dout_inner[23]}}, mmio_dout_inner[23:16]};
                    2'b11: mmio_dout = {{24{mmio_dout_inner[31]}}, mmio_dout_inner[31:24]};
                endcase
            end
            `LD_BYTE_UN: begin
                case (mem_alu_out[1:0])
                    2'b00: mmio_dout = {24'b0, mmio_dout_inner[7:0]};
                    2'b01: mmio_dout = {24'b0, mmio_dout_inner[15:8]};
                    2'b10: mmio_dout = {24'b0, mmio_dout_inner[23:16]};
                    2'b11: mmio_dout = {24'b0, mmio_dout_inner[31:24]};
                endcase
            end
            default: mmio_dout = 32'b0;
        endcase
    end

    //==========================================================================
    // MEM/WB Pipeline Register
    //==========================================================================
    wire                      wb_valid;
    wire [DWIDTH-1:0]         wb_pc;
    wire [DWIDTH-1:0]         wb_alu_out;
    wire [DWIDTH-1:0]         wb_mem_dout;
    wire                      wb_rf_we;
    wire [`WB_TYPE_WIDTH-1:0] wb_wb_sel;

    REGISTER_R #(.N(1),              .INIT(1'b0))     mem_wb_valid_reg    (.q(wb_valid),    .d(mem_valid),  .rst(rst), .clk(clk));
    REGISTER_R #(.N(DWIDTH),         .INIT(RESET_PC)) mem_wb_pc_reg       (.q(wb_pc),       .d(mem_pc),     .rst(rst), .clk(clk));
    REGISTER_R #(.N(DWIDTH),         .INIT(32'b0))    mem_wb_alu_out_reg  (.q(wb_alu_out),  .d(mem_alu_out),.rst(rst), .clk(clk));
    REGISTER_R #(.N(DWIDTH),         .INIT(32'b0))    mem_wb_mem_dout_reg (.q(wb_mem_dout), .d(mmio_dout),  .rst(rst), .clk(clk));
    REGISTER_R #(.N(5),              .INIT(5'b0))     mem_wb_rd_reg       (.q(wb_rd),       .d(mem_rd),     .rst(rst), .clk(clk));
    REGISTER_R #(.N(1),              .INIT(1'b0))     mem_wb_rf_we_reg    (.q(wb_rf_we),    .d(mem_rf_we),  .rst(rst), .clk(clk));
    REGISTER_R #(.N(`WB_TYPE_WIDTH), .INIT(`WB_ALU))  mem_wb_wb_sel_reg   (.q(wb_wb_sel),   .d(mem_wb_sel), .rst(rst), .clk(clk));

    //==========================================================================
    // Stage 5: WB (Write Back)
    //==========================================================================
    wire [DWIDTH-1:0] wb_pc_plus_4 = wb_pc + 32'd4;

    always @(*) begin
        case (wb_wb_sel)
            `WB_MEM: wb_data = wb_mem_dout;
            `WB_ALU: wb_data = wb_alu_out;
            `WB_PC:  wb_data = wb_pc_plus_4;
            default: wb_data = wb_alu_out;
        endcase
    end

    assign rf_waddr     = wb_rd;
    assign rf_din       = wb_data;
    assign rf_we        = wb_valid && wb_rf_we;
    assign wb_writes_rd = wb_valid && wb_rf_we && (wb_rd != 5'd0);
    assign wb_fwd_en    = wb_writes_rd;

    //==========================================================================
    // Hazard Detection Unit (Step 3: Forwarding handles ALU/JAL/JALR;
    //                        conservative load stall on EX/MEM loads)
    //==========================================================================
    wire ex_load_writes_rd  = ex_valid  && ex_is_load  && ex_rf_we  && (ex_rd  != 5'd0);
    wire mem_load_writes_rd = mem_valid && mem_is_load && mem_rf_we && (mem_rd != 5'd0);

    wire rs1_hazard = id_valid && id_use_rs1 && (id_rs1 != 5'd0) && (
        (ex_load_writes_rd  && (ex_rd  == id_rs1)) ||
        (mem_load_writes_rd && (mem_rd == id_rs1))
    );
    wire rs2_hazard = id_valid && id_use_rs2 && (id_rs2 != 5'd0) && (
        (ex_load_writes_rd  && (ex_rd  == id_rs2)) ||
        (mem_load_writes_rd && (mem_rd == id_rs2))
    );

    assign data_stall = rs1_hazard || rs2_hazard;

    //==========================================================================
    // Performance Counters (for CPI & hazard statistics)
    //==========================================================================
    wire [31:0] perf_cycles;
    wire [31:0] perf_instret;
    wire [31:0] perf_data_stalls;
    wire [31:0] perf_ctrl_stalls;

    wire data_stall_evt = data_stall;
    wire ctrl_stall_evt = (!data_stall && id_is_ctrl) || ex_is_ctrl;

    REGISTER_R #(.N(32), .INIT(32'd0)) perf_cycles_reg      (.q(perf_cycles),      .d(perf_cycles + 32'd1),      .rst(rst), .clk(clk));
    REGISTER_R #(.N(32), .INIT(32'd0)) perf_instret_reg     (.q(perf_instret),     .d(perf_instret + {31'b0, wb_valid}), .rst(rst), .clk(clk));
    REGISTER_R #(.N(32), .INIT(32'd0)) perf_data_stalls_reg (.q(perf_data_stalls), .d(perf_data_stalls + {31'b0, data_stall_evt}), .rst(rst), .clk(clk));
    REGISTER_R #(.N(32), .INIT(32'd0)) perf_ctrl_stalls_reg (.q(perf_ctrl_stalls), .d(perf_ctrl_stalls + {31'b0, ctrl_stall_evt}), .rst(rst), .clk(clk));

endmodule
