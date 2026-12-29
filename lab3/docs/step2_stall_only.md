# Step 2：纯停顿（Pure-Stall）冒险处理基础版本

- **所在分支**：`pipeline/step2-stall-only`（基于 `pipeline/step1-five-stage` 创建）
- **核心目标**：在不引入数据转发（forwarding）与分支预测的前提下，仅通过停顿（stall）与气泡注入完整解决所有数据冒险（RAW）和控制冒险，使五级流水线能够正确运行全部 RV32I 测试与 `Hello, World!` 程序。

---

## 一、改动位置概览

1. **`lab3/src/core/cpu.sv`**
   - 在 `ID` 级新增源寄存器真实使用标志 `id_use_rs1`、`id_use_rs2` 与控制指令标志 `id_is_ctrl`；在 `EX` 级新增 `ex_is_ctrl`。
   - 新增 **Hazard Detection Unit（冒险检测单元）**：在 `ID` 级比对当前指令源寄存器与 `EX / MEM / WB` 三级在途指令的目的寄存器，生成 `data_stall`。
   - 完善 `PC` 与 `IF/ID`、`ID/EX` 的控制逻辑（`pc_ce`、`if_id_ce`、`if_id_flush`、`id_ex_flush`、`next_pc`），实现数据冒险停顿与控制冒险保守停顿。
   - 接入性能统计事件 `data_stall_evt` 与 `ctrl_stall_evt`。
2. **`lab3/sim/tb_pipeline.sv`**
   - 扩展测试套件，覆盖：
     - **Test 1**：距离为 1/2/3 的连续 RAW 数据冒险；
     - **Test 2**：Load-Use、ALU→Store、Store→Load、Load→Store 组合冒险；
     - **Test 3**：Load→Branch、JAL→使用 `ra`、JALR 控制冒险，以及错误路径指令不得修改寄存器或 LEDs MMIO 的安全校验；
     - **Test 4**：标准化 **CPI 基准测试程序**（16 元素数组求和 + 偶数计数循环，共 127 条动态指令），用于纵向对比后续每一步的优化收益。

---

## 二、核心改动原理与逻辑依据

### 1. 源寄存器真实使用判断（避免误停顿）
- **原理**：RISC-V 指令的 `inst[19:15]` 与 `inst[24:20]` 在固定位置，但并非所有指令都真的读取 `rs1`/`rs2`（例如 `lui`、`auipc`、`jal` 中这两段属于立即数字段）。若不加区分直接比较，会引发虚假数据冒险导致不必要的停顿。
- **实现**：
  - `id_use_rs1` 仅对 `R-type / I-ALU / Load / Store / Branch / JALR` 置 1；
  - `id_use_rs2` 仅对 `R-type / Store / Branch` 置 1。

### 2. 数据冒险检测与“冻结前级、放行后级”原则
- **触发条件**：当前 `ID` 级指令有效（`id_valid`），且真实读取的 `rs1` 或 `rs2`（非 `x0`）与 `EX / MEM / WB` 任一级满足 `valid && rf_we && rd != 0` 的较早指令的目的寄存器冲突时，拉高 `data_stall`。
- **为何也检测 `WB` 级**：`register_file` 采用异步读、时钟上升沿同步写。若某条指令正在 `WB` 级准备于本周期上升沿写入寄存器堆，同一周期 `ID` 级组合读出的是旧值。在纯停顿版本中不加任何旁路，因此必须等到 `WB` 写完后的下一拍再读取（紧邻依赖停顿 3 拍）。
- **控制动作**：
  - `pc_ce = 0`、`if_id_ce = 0`（冻结 `PC` 与 `IF/ID`，让被阻塞的指令停在 `ID` 原地等待）；
  - `id_ex_flush = 1`（向 `ID/EX` 注入气泡 `valid = 0`）；
  - `EX / MEM / WB` 正常向后推进，使较早指令得以写回并解除依赖（避免整条流水线冻结造成死锁）。

### 3. 控制冒险的保守停顿策略
- **原理**：分支方向与跳转目标在 `EX` 级才能最终确定。保守策略保证在分支/跳转结果明确前，**不让任何后续指令进入 `ID` 执行**：
  - 当控制指令位于 `ID` 且无数据冒险（`id_is_ctrl && !data_stall`）时：放行它进入 `ID/EX`，同时冻结 `PC` 并将 `IF/ID` 清空为气泡（第 1 个控制气泡）；
  - 下一拍该控制指令到达 `EX`（`ex_is_ctrl`）：此时 `EX` 计算出最终 `next_pc`（跳转取 `ex_target_pc`，不跳取 `ex_pc + 4`）并更新 `PC`，同时再次清空 `IF/ID`（第 2 个控制气泡，丢弃本拍仍按旧 PC 取出的指令）；
  - 再下一拍 `IF` 即可从正确的 `PC` 取指。
- **代价**：每条分支或跳转指令无论是否跳转，固定插入 **2 个控制气泡**。

---

## 三、验证结果与性能数据

在 WSL 环境下运行：
```bash
cd lab3 && make tb_cpu tb_pipeline tb_hello_world
```
- **`tb_cpu`**：全部 **65 / 65** 条 RV32I 指令测试通过。
- **`tb_hello_world`**：串口完整正确输出 `Hello, World!\r\n`，验证停顿期间未产生重复 UART MMIO 写操作。
- **`tb_pipeline`**：4 大类冒险与安全测试全部通过；标准化基准测试实测数据如下：

| 指标 | Step 2（纯 Stall） |
| :--- | :---: |
| 动态退休指令数 (`instret`) | 127 |
| 总周期数 (`cycles`) | 339 |
| 数据冒险停顿周期 (`data_stalls`) | 144 |
| 控制冒险停顿周期 (`ctrl_stalls`) | 66 |
| **实测 CPI** | **2.669** |

可见纯停顿版本功能已完全正确，但大量周期消耗在数据冒险停顿（144 周期，占总周期的 42.5%）和控制冒险停顿（66 周期，占 19.5%）上，下一步将通过数据转发大幅削减数据停顿。
