# Step 3：数据转发（Forwarding / Bypass）

- **所在分支**：`pipeline/step3-forwarding`（基于 `pipeline/step2-stall-only` 创建）
- **核心目标**：在 `EX` 级与 `ID` 级引入三级数据旁路通路（`EX/MEM -> EX`、`MEM/WB -> EX`、`WB -> ID`），消除所有非 Load 类指令之间的 RAW 数据冒险停顿，仅对尚未完成访存的 Load 指令保留保守停顿。

---

## 一、改动位置概览

1. **`lab3/src/core/cpu.sv`**
   - **ID 级写先于读旁路（`WB -> ID`）**：当 `WB` 级正在写回的目的寄存器恰好等于 `ID` 级读取的 `rs1`/`rs2`（且 `wb_rd != 0`）时，直接选用 `wb_data` 替代寄存器堆异步读出值。
   - **EX 级前递选择网络（`EX/MEM -> EX` 与 `MEM/WB -> EX`）**：新增 `ex_rs1_fwd` 和 `ex_rs2_fwd` 两个多路选择器，并接入：
     - ALU 的 `a`、`b` 输入（覆盖 R/I 算术、Load/Store 基址及 `JALR` 跳转基址）；
     - 分支比较器 `branch_comparator` 的 `a`、`b` 输入（覆盖 ALU/JAL→Branch）；
     - `EX/MEM` 寄存器的 `mem_rs2_val` 输入（覆盖 ALU/JAL→Store 待写数据）。
   - **`EX/MEM` 转发源构造**：定义 `mem_fwd_en`（显式排除 `mem_is_load`）与 `mem_fwd_data`（区分 `WB_PC` 的 `mem_pc + 4` 与普通 `mem_alu_out`）。
   - **精简冒险检测单元**：将 `data_stall` 从检测全部 `EX/MEM/WB` 写寄存器指令，缩小为仅检测 `EX/MEM` 中的 `Load` 指令。

---

## 二、核心改动原理与逻辑依据

### 1. 为什么转发能消除运算类指令停顿
- 在 Step 2 中，`add x1, x2, x3` 的结果其实在第 3 拍（`EX` 结束）就已由 ALU 算出并锁存进 `EX/MEM`，但后继指令必须傻等 3 拍直到它写回寄存器堆。
- 引入三条旁路后，不同距离的运算类 RAW 依赖全部实现 **0 停顿**：
  - **紧邻（距离 1）**：`EX/MEM -> EX` 直接前递；
  - **隔 1 条（距离 2）**：`MEM/WB -> EX` 直接前递；
  - **隔 2 条（距离 3）**：`WB -> ID` 写先于读旁路直接前递。

### 2. 多源冲突优先级：越新的指令越优先
- 若连续两条指令都写同一个寄存器（如 `add x1, ...` 后紧跟 `sub x1, ...`，再紧跟 `and x4, x1, ...`），此时 `EX/MEM` 持有较新的 `sub` 结果，`MEM/WB` 持有较旧的 `add` 结果。
- 因此 `EX` 级转发多路选择器必须严格按 **`EX/MEM` > `MEM/WB` > `ID/EX`** 的顺序裁决，确保消费端始终拿到程序语义上最新的值。

### 3. 特殊指令与防误转发边界
- **`JAL` / `JALR` 写回 `PC+4`**：`JAL`/`JALR` 在 `EX` 级用 ALU 计算跳转目标，但写回 `rd` 的是 `pc + 4` 而非 `alu_out`。因此 `EX/MEM` 转发源必须根据 `mem_wb_sel == WB_PC` 选择 `mem_pc + 4`。
- **禁止转发 Load 的 `alu_out`**：`Load` 指令在 `EX/MEM` 寄存器里的 `mem_alu_out` 是访存有效地址而非从内存读出的数据，因此 `mem_fwd_en` 必须加上 `!mem_is_load` 约束。
- **Store 数据转发**：`sw rs2, imm(rs1)` 的待写数据 `rs2` 在 `EX` 级进入 `EX/MEM` 流水线寄存器之前必须经过 `ex_rs2_fwd` 转发，否则 `MEM` 级写入内存的仍是旧值。

### 4. 本步对 Load 的保守处理
- 在本步中，我们暂时对处于 `EX` 或 `MEM` 级的 `Load` 冲突保持停顿（2 拍停顿，等 `Load` 进入 `WB` 后经 `WB -> ID` 读出），从而先隔离验证所有非 Load 转发路径的正确性；在 Step 4 中再进一步把 Load 停顿压缩到理论最小的 1 拍。

---

## 三、验证结果与性能对比

在 WSL 环境下运行：
```bash
cd lab3 && make tb_cpu tb_pipeline tb_hello_world
```
- **`tb_cpu`**：65 / 65 全部通过；**`tb_hello_world`**：串口完整输出 `Hello, World!\r\n`（首字节启动周期从 64 拍降至 38 拍）。
- **`tb_pipeline`**：全部功能测试通过，基准测试对比如下：

| 指标 | Step 2（纯 Stall） | Step 3（+Forwarding） | 变化 |
| :--- | :---: | :---: | :---: |
| 动态退休指令数 (`instret`) | 127 | 127 | — |
| 总周期数 (`cycles`) | 339 | **227** | **-112 (-33.0%)** |
| 数据冒险停顿 (`data_stalls`) | 144 | **32** | **-112 (-77.8%)** |
| 控制冒险停顿 (`ctrl_stalls`) | 66 | 66 | 0 |
| **实测 CPI** | **2.669** | **1.787** | **-0.882 (-33.0%)** |

剩余的 32 周期数据停顿恰好对应基准循环 16 次迭代中每次 `lw x5, 0(x1)` 紧跟 `add x3, x3, x5` 产生的 2 拍保守 Load 停顿，下一步（Step 4）将其压缩至最小 1 拍。
