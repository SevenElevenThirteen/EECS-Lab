# Step 4：最小 1 拍 Load-Use 停顿

- **所在分支**：`pipeline/step4-load-use`（基于 `pipeline/step3-forwarding` 创建）
- **核心目标**：将 Load 数据冒险的停顿条件压缩至理论最小——仅在“紧邻 Load-Use”场景插入 **1 个气泡**，并由 `MEM/WB -> EX` 旁路直接前递加载结果；距离 ≥ 2 的 Load 依赖实现 0 停顿。

---

## 一、改动位置概览

1. **`lab3/src/core/cpu.sv`**
   - 精简 **Hazard Detection Unit**：移除对 `MEM` 级 Load 的停顿判断（`mem_load_writes_rd`），`data_stall` 收缩为单一的 `load_use_stall`：
     - 仅当 `EX` 级为有效 `Load` 指令且写入非零寄存器（`ex_valid && ex_is_load && ex_rf_we && ex_rd != 0`），并且当前 `ID` 级有效指令真实读取了该目的寄存器（`(id_use_rs1 && id_rs1 == ex_rd) || (id_use_rs2 && id_rs2 == ex_rd)`）时才拉高停顿。
2. **`lab3/sim/tb_pipeline.sv`**
   - 在 Test 2 中补充**距离为 2 的 Load-Use 测试**（`lw x8` → 独立指令 → `add x10, x8, x9`），验证间隔 1 条指令后通过 `MEM/WB -> EX` 转发可 0 停顿拿到正确加载数据。

---

## 二、核心改动原理与逻辑依据

### 1. 为什么紧邻 Load-Use 必须保留恰好 1 拍停顿
- 在五级流水线中，`lw` 指令在 `EX` 级仅计算访存地址，直到 `MEM` 级末尾才从 `dmem/mmio` 读出并完成字节/半字切片扩展，锁存进 `MEM/WB` 寄存器。
- 若紧跟在 `lw` 后的消费者指令（`add`、`sw`、`beq`、`jalr` 等）不加停顿直接进入 `EX`，则它在 `EX` 级需要数据时，`lw` 才刚进入 `MEM` 级（尚未锁存到 `MEM/WB`），因此无法通过标准 `EX/MEM` 转发获取。
- 插入 **1 个气泡**后，时序恰好对齐：
  - 第 $t$ 拍：`lw` 在 `EX`，消费者在 `ID` → 触发 `load_use_stall`，冻结 `PC` 与 `IF/ID`，向 `ID/EX` 注入气泡；
  - 第 $t+1$ 拍：`lw` 在 `MEM`（完成访存并切片），气泡在 `EX`，消费者仍在 `ID` → 此时 `ex_valid = 0`，`load_use_stall` 自动撤销，消费者放行进入 `ID/EX`；
  - 第 $t+2$ 拍：`lw` 在 `WB`（`wb_data = wb_mem_dout`，`wb_fwd_en = 1`），消费者在 `EX` → **`MEM/WB -> EX` 旁路将加载结果直接前递给消费者**（涵盖 ALU、`branch_comparator`、`jalr` 基址以及 `store` 待写数据）。

### 2. 为什么间隔 1 条指令（距离 2）不再需要停顿
- 当 `lw` 与消费者之间隔了 1 条独立指令时，消费者到达 `ID` 级时 `lw` 已经处于 `MEM` 级；下一拍消费者到达 `EX` 级时，`lw` 刚好到达 `WB` 级，同样由 `MEM/WB -> EX` 直接前递，无需任何停顿。
- 相比 Step 3 仍对 `MEM` 级 Load 停顿（导致紧邻 Load-Use 停 2 拍、距离 2 停 1 拍），本步将所有不必要的 Load 停顿彻底消除。

---

## 三、验证结果与性能对比

在 WSL 环境下运行：
```bash
cd lab3 && make tb_cpu tb_pipeline tb_hello_world
```
- **`tb_cpu`**：65 / 65 全部通过；**`tb_hello_world`**：串口完整输出 `Hello, World!\r\n`（首字节启动周期进一步从 38 拍降至 36 拍）。
- **`tb_pipeline`**：全部功能测试（含距离 1 和距离 2 的 Load-Use、Load→Store、Load→Branch）通过，基准测试对比如下：

| 指标 | Step 2（纯 Stall） | Step 3（+Forwarding） | Step 4（最小 Load-Use） | 较 Step 3 变化 |
| :--- | :---: | :---: | :---: | :---: |
| 动态退休指令数 (`instret`) | 127 | 127 | 127 | — |
| 总周期数 (`cycles`) | 339 | 227 | **211** | **-16 (-7.0%)** |
| 数据冒险停顿 (`data_stalls`) | 144 | 32 | **16** | **-16 (-50.0%)** |
| 控制冒险停顿 (`ctrl_stalls`) | 66 | 66 | 66 | 0 |
| **实测 CPI** | **2.669** | **1.787** | **1.661** | **-0.126 (-7.0%)** |

此时 16 次循环中的 Load-Use 停顿已达到五级流水的理论下界（每次 1 拍，共 16 拍），主要剩余瓶颈转移至控制冒险（66 周期，占总周期的 31.3%），下一步（Step 5）通过“静态预测 `PC+4` + 猜错 Flush”优化控制冒险。
