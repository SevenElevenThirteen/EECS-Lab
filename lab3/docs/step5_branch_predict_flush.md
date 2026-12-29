# Step 5：静态预测 `PC+4` 与分支/跳转清空（Flush）

- **所在分支**：`pipeline/step5-branch-predict-flush`（基于 `pipeline/step4-load-use` 创建）
- **核心目标**：移除 Step 2 引入的保守控制停顿，改为“默认顺序取指（静态预测不跳转 `PC+4`）+ `EX` 级确认跳转成立时清空（Flush）错误路径指令”，使所有不跳转分支实现 **0 惩罚**，同时保证错误路径指令绝不修改任何架构状态或外设。

---

## 一、改动位置概览

1. **`lab3/src/core/cpu.sv`**
   - **移除保守控制停顿**：删除 `id_is_ctrl`、`ex_is_ctrl` 对 `PC` 和 `IF/ID` 的提前冻结逻辑，`IF` 级默认每拍沿 `if_pc_plus_4` 顺序取指。
   - **新增 `ex_flush` 清空机制**：当 `EX` 级有效指令的分支条件成立或为 `JAL`/`JALR`（即 `ex_pc_sel == PC_ALU`）时，拉高 `ex_flush`：
     - 将 `next_pc` 重定向至 `ex_target_pc`；
     - 同时清空 `IF/ID`（`if_id_flush = ex_flush`）与 `ID/EX`（`id_ex_flush = ex_flush | data_stall`），将两条已进入流水线的错误路径指令置为气泡（`valid = 0`）。
   - **明确多事件优先级（越老的指令越优先）**：
     - 优先级 1：`ex_flush`（`EX` 级跳转成立）→ 重定向 `PC`，清空 `IF/ID` 与 `ID/EX`；
     - 优先级 2：`data_stall`（`ID` 级紧邻 Load-Use）→ 冻结 `PC` 与 `IF/ID`，向 `ID/EX` 注入气泡；
     - 优先级 3：正常顺序执行 → `PC <= PC + 4`，各级正常推进。
   - **更新性能统计**：`data_stall_evt = (!ex_flush) && data_stall`，每次 `ex_flush` 统计为 2 个控制冒险气泡周期（与 Step 2–4 口径一致）。

---

## 二、核心改动原理与逻辑依据

### 1. 为什么“预测 `PC+4` + 猜错 Flush”优于保守停顿
- 在 Step 2–4 的保守方案中，只要遇到分支或跳转，无论最终是否跳转，都要付出 **2 拍** 控制停顿。
- 实际程序中，相当一部分条件分支不会跳转（例如 `if` 判断不成立、循环退出条件、本基准测试中 50% 的偶奇判断分支）。采用静态预测 `PC+4`（Always-Not-Taken）后：
  - **分支不跳转（猜对）**：已经顺序进入 `IF/ID`、`ID/EX` 的两条指令正好是正确路径，无需任何停顿或清空，控制冒险惩罚降至 **0 拍**；
  - **分支跳转或无条件跳转（猜错）**：在 `EX` 级确认跳转并重定向 `PC`，同时将 `IF/ID` 与 `ID/EX` 中两条错误路径指令清空为气泡，惩罚仍为 **2 拍**，最坏情况不劣于保守方案，平均性能显著提升。

### 2. 为什么必须规定 `ex_flush` 优先级高于 `data_stall`
- 处于 `EX` 级的分支/跳转指令在程序顺序上**老于**处于 `ID` 级的指令。
- 如果 `EX` 级分支已经确定跳转，说明 `ID` 级的那条指令本就属于错误路径、即将被作废。此时绝不能让 `ID` 级的 `data_stall` 冻结 `PC` 或阻止清空 `IF/ID`，否则会丢失分支目标更新或把错误路径指令滞留在流水线中。
- 将 `pc_ce = ex_flush ? 1'b1 : !data_stall`、`if_id_flush = ex_flush`、`id_ex_flush = ex_flush | data_stall` 后，`ex_flush` 在任何组合下都具有最高优先级。

### 3. 错误路径指令的副作用隔离
- 被 `ex_flush` 清空的两条指令最多只执行到 `ID` 和 `IF` 阶段，尚未进入 `MEM` 或 `WB`，因此不可能已经修改寄存器堆、DMEM 或 MMIO 外设；被清空后它们的 `valid` 置为 `0`，配合 Step 1 建立的 `valid` 门控（`rf_we`、`dmem_en`、`mmio_addr`、`mmio_wbe`），它们作为气泡流过 `EX/MEM/WB` 时不会产生任何副作用。

---

## 三、验证结果与全流程性能对比

在 WSL 环境下运行全套回归测试：
```bash
cd lab3 && make tb_alu tb_register_file tb_immediate_generator tb_controller tb_cpu tb_pipeline tb_hello_world
```
- 所有基础单元测试（`tb_alu`、`tb_register_file`、`tb_immediate_generator`、`tb_controller`）、**`tb_cpu`（65/65）**、**`tb_pipeline`**（含错误路径寄存器/LEDs MMIO 隔离测试）及 **`tb_hello_world`**（完整串口输出 `Hello, World!\r\n`）全部通过。
- 标准化基准测试（16 元素数组求和 + 偶数计数）实测对比如下：

| 指标 | Step 2（纯 Stall） | Step 3（+Forwarding） | Step 4（最小 Load-Use） | Step 5（预测 PC+4 + Flush） | 较 Step 4 变化 |
| :--- | :---: | :---: | :---: | :---: | :---: |
| 动态退休指令数 (`instret`) | 127 | 127 | 127 | 127 | — |
| 总周期数 (`cycles`) | 339 | 227 | 211 | **193** | **-18 (-8.5%)** |
| 数据冒险停顿 (`data_stalls`) | 144 | 32 | 16 | **16** | 0 |
| 控制冒险气泡 (`ctrl_stalls`) | 66 | 66 | 66 | **48** | **-18 (-27.3%)** |
| **实测 CPI** | **2.669** | **1.787** | **1.661** | **1.520** | **-0.141 (-8.5%)** |

9 次不跳转分支（8 次偶数判断不跳 + 1 次循环结束退出）共节省了 $9 \times 2 = 18$ 个周期，控制冒险气泡从 66 降至 48，CPI 进一步降至 **1.520**（相较 Step 2 纯停顿版本总周期减少 **43.1%**）。
