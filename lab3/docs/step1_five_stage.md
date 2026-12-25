# Step 1：五级流水线划分与流水线寄存器

- **所在分支**：`pipeline/step1-five-stage`（基于 `main` 创建）
- **核心目标**：在不修改原有子模块接口的前提下，将单周期 RV32I 数据通路划分为 `IF / ID / EX / MEM / WB` 五级，并引入各级流水线寄存器与 `valid` 有效位（气泡机制）。

---

## 一、改动位置概览

1. **`lab3/src/core/cpu.sv`**
   - 将原本在一个时钟周期内串联完成的取指、译码、执行、访存、写回拆分为五个独立阶段。
   - 使用 `include/utils.sv` 提供的 `REGISTER_R` 与 `REGISTER_R_CE` 模板，新增 `IF/ID`、`ID/EX`、`EX/MEM`、`MEM/WB` 四组流水线寄存器，并将 `PC` 升级为带使能控制的 `REGISTER_R_CE`。
   - 保持 `controller.sv`、`alu.sv`、`branch_comparator.sv`、`immediate_generator.sv`、`register_file.sv`、`imem.sv`、`dmem.sv` 及所有 MMIO 模块接口不变，确保原有单元测试继续有效。
   - 新增性能计数器（`perf_cycles`、`perf_instret`、`perf_data_stalls`、`perf_ctrl_stalls`），为后续量化每步优化效果做准备。
2. **`lab3/sim/tb_pipeline.sv` 与 `lab3/Makefile`**
   - 新增流水线专用测试平台 `tb_pipeline` 及对应的 `make tb_pipeline` 规则，验证无数据依赖、无控制冒险的独立指令序列（R/I/U/Load/Store 及 `x0` 恒零特性）。

---

## 二、核心改动原理与逻辑依据

### 1. 五级划分与控制信号随指令流动
- **为什么控制信号必须在 `ID` 译码后随指令向后传递**：
  流水线在同一时钟周期内同时存在五条不同指令。如果像单周期那样直接把 `controller` 的输出拉到 `EX/MEM/WB`，较晚进入 `ID` 的指令会覆盖较早指令的控制信号。因此，在 `ID` 级一次性译码出所有控制信号后，按使用阶段逐级寄存传递：
  - `ID/EX` 携带 EX/MEM/WB 全部控制信号及 `rs1/rs2/rd`、操作数、立即数、`pc`；
  - `EX/MEM` 丢弃已用完的 EX 控制信号，仅保留 MEM/WB 控制信号与 ALU 结果、Store 数据、`rd`、`pc`；
  - `MEM/WB` 丢弃已用完的 MEM 控制信号，仅保留 WB 控制信号与写回候选数据、`rd`、`pc`。

### 2. 分支判定后移至 `EX` 级
- **原理**：在单周期中，`branch_comparator` 与 `controller` 都在同一周期直接决定 `pc_sel`。划分流水线后，`controller.sv` 在 `ID` 级运行，而操作数比较与目标地址计算都在 `EX` 级完成（后续引入数据转发也集中在 `EX` 级）。因此保留 `controller.sv` 原接口不变，将 `is_branch / is_jal / is_jalr / funct3` 传递到 `EX` 级，由 `EX` 级的 `branch_comparator` 结合 `ex_funct3` 生成 `ex_branch_taken` 和 `ex_pc_sel`，并对 `jalr` 目标地址清除最低位（`{ex_alu_out[31:1], 1'b0}`）。

### 3. `valid` 有效位与气泡安全门控
- **原理**：复位后或未来插入气泡时，流水线各级中可能存在无效指令（`valid = 0`）。必须保证无效指令**不产生任何架构状态或外设副作用**：
  - **写回门控**：`rf_we = wb_valid && wb_rf_we`，气泡不写寄存器堆。
  - **访存与 MMIO 门控**：`mem_is_mem_op = mem_valid && (mem_is_load || mem_is_store)`；仅当该条件成立时才将 `mem_alu_out` 送往 `mmio_addr` 并使能 `dmem_en`，且仅当 `mem_valid && mem_is_store` 时才产生非零 `mmio_wbe`。
  - **为什么必须门控 `mmio_addr`**：`uart_mmio.sv` 中读取 `UART_RX_DATA_ADDR` 时只要 `wbe == 0` 就会拉高 `uart_rx_ready`（消费串口接收缓冲）。若不对非访存指令或气泡屏蔽 `mmio_addr`，普通 ALU 结果恰好等于该地址时或气泡停留在 MEM 级时都会误触发 UART 握手。

### 4. 存储器与寄存器堆时序衔接
- 本实验 `imem`（`ASYNC_ROM`）、`dmem`（`ASYNC_RAM_WBE`）和 `register_file`（`ASYNC_RAM_1W2R`）均为**组合逻辑异步读、时钟上升沿同步写**，与经典五级流水线时序天然匹配：
  - `IF` 组合读出 `imem_dout`，上升沿锁存到 `IF/ID`；
  - `ID` 组合读出 `rf_dout0/1`，上升沿锁存到 `ID/EX`；
  - `MEM` 组合读出 `dmem/mmio`（上升沿完成 Store 写入），Load 切片结果在上升沿锁存到 `MEM/WB`；
  - `WB` 在上升沿写入 `register_file`。

---

## 三、验证结果与效果

在 WSL 环境下运行：
```bash
cd lab3 && make tb_alu tb_register_file tb_immediate_generator tb_controller tb_pipeline
```
- 原有 4 个基础子模块测试（`tb_alu`、`tb_register_file`、`tb_immediate_generator`、`tb_controller`）全部通过。
- `tb_pipeline` 中 8 条独立指令（`ADD`、`SUB`、`ADDI`、`LUI`、`AUIPC`、`LW`、`SW`、`x0` 写入保护）全部通过，验证了五级数据通路衔接正确、无冒险程序稳态吞吐率达到 1 指令/周期（14 周期退休 10 条指令，前 4 周期为流水线填充延迟）。
- **当前局限**：尚未加入数据冒险与控制冒险处理逻辑，因此存在 RAW 依赖或分支跳转的程序（如 `tb_cpu`、`tb_hello_world`）需在 Step 2 中解决。
