# 五级流水线 RV32I CPU 扩展实验总说明

本文档总结从 `main` 分支的单周期 RV32I 处理器演进至完整五级流水线处理器的全部设计与优化，并与无流水线（单周期）版本进行结构、原理与实测性能对比。

---

## 一、分支与渐进实现路线

为保证每一步改动均可独立回归验证、且不直接修改主分支 `main`，整个实现按指导书推荐顺序拆分为 5 个递增分支：

| 步骤 | Git 分支 | 核心改动 | 对应说明文档 |
| :---: | :--- | :--- | :--- |
| Baseline | `main` | 单周期 RV32I CPU（保持原样未修改） | — |
| Step 1 | `pipeline/step1-five-stage` | 划分 IF/ID/EX/MEM/WB 五级 + 四组流水线寄存器 + `valid` 气泡门控 | `lab3/docs/step1_five_stage.md` |
| Step 2 | `pipeline/step2-stall-only` | `ID` 级数据冒险纯停顿（检测 EX/MEM/WB）+ 控制冒险保守 2 拍停顿 | `lab3/docs/step2_stall_only.md` |
| Step 3 | `pipeline/step3-forwarding` | `EX/MEM -> EX`、`MEM/WB -> EX`、`WB -> ID` 三级转发，消除全部非 Load 数据停顿 | `lab3/docs/step3_forwarding.md` |
| Step 4 | `pipeline/step4-load-use` | 将 Load 停顿压缩至理论最小 1 拍（紧邻 Load-Use 停 1 拍后经 `MEM/WB -> EX` 前递） | `lab3/docs/step4_load_use.md` |
| Step 5 | `pipeline/step5-branch-predict-flush` | 静态预测 `PC+4`（不跳转 0 惩罚）+ `EX` 级跳转成立时 Flush `IF/ID` 与 `ID/EX` | `lab3/docs/step5_branch_predict_flush.md` |

所有子模块（`alu.sv`、`controller.sv`、`branch_comparator.sv`、`immediate_generator.sv`、`register_file.sv`、`imem.sv`、`dmem.sv`、`uart_mmio.sv`、`leds_mmio.sv`、`switches_mmio.sv`）接口均保持不变并 100% 复用，原有单元测试全部直接通过。

---

## 二、对比无流水线（单周期）版本：优化点与硬件原理

### 1. 关键路径拆分与吞吐率提升（单周期 → 五级流水线）
- **单周期版本的瓶颈**：
  在 `main` 的单周期实现中，一条最慢指令（如 `lw`）必须在一个时钟周期内依次串行通过：
  $$\text{PC} \to \text{IMEM 读} \to \text{译码 + RegFile 读} \to \text{ALU 地址计算} \to \text{DMEM/MMIO 读与切片} \to \text{WB 多路选择} \to \text{RegFile 写建立时间}$$
  整个芯片的最高时钟频率被这条最长的组合路径死死限制；且在执行 `lw` 时，其余大部分时间内各部件处于空闲等待状态。
- **流水线优化原理**：
  在五个功能边界插入 `IF/ID`、`ID/EX`、`EX/MEM`、`MEM/WB` 四组同步寄存器后，原本串联的组合逻辑被切分为 5 段短路径：
  - 时钟周期只需覆盖**最慢单个阶段**的延迟（理论上时钟频率可提升接近 5 倍，受寄存器开销和阶段不均衡影响，FPGA 上通常可提升 2.5× ~ 4×）；
  - 不同指令在时间上重叠执行（空间换时间 / 指令级并行 ILP），稳态下每个时钟周期都可以退休 1 条指令，大幅提高整体指令吞吐率（$\text{Throughput} = \frac{f_{\text{clk}}}{\text{CPI}}$）。
  - 注意：流水线**不缩短**单条指令延迟（单条指令反而从 1 周期变为 5 个更短的周期），它提升的是**吞吐率**。

### 2. 气泡机制与 MMIO/存储副作用安全（单周期所没有的问题）
- **单周期**：每个周期必然执行且只执行一条有效指令，无需区分“空操作气泡”。
- **流水线优化原理**：
  引入每级随指令传递的 `valid` 有效位（`valid = 0` 表示气泡）。在 `WB` 级用 `wb_valid` 门控 `rf_we`，在 `MEM` 级用 `mem_valid && (mem_is_load || mem_is_store)` 门控 `dmem_en`、`mmio_addr` 与 `mmio_wbe`。
  - 这保证了复位填充、停顿插入气泡、分支清空错误路径以及非访存指令都**不会误写寄存器、不会误写 DMEM、更不会误触发 UART 的 `rx_ready`/`tx_valid` 握手**。

### 3. 数据冒险优化：从纯停顿到三级数据转发 + 最小 Load-Use
- **单周期**：前一条指令在时钟上升沿写完寄存器堆后，下一条指令在下一周期才开始取指和读寄存器，天然不存在 RAW 数据冒险。
- **流水线优化原理**：
  多条指令重叠导致“消费者读寄存器时，生产者尚未写回”。我们分三步将其代价压至经典五级流水的理论极限：
  1. **精确源寄存器判别（Step 2）**：只对真正读取 `rs1`/`rs2` 的指令检测冲突，排除 `lui`/`auipc`/`jal` 等指令在对应位段的立即数误触发，并排除 `x0`。
  2. **三级旁路前递（Step 3）**：
     - `EX/MEM -> EX`（最高优先级）：覆盖紧邻 ALU/LUI/AUIPC/JAL/JALR 结果（区分 `WB_PC` 转发 `pc+4`，显式禁止转发 Load 地址）；
     - `MEM/WB -> EX`（次优先级）：覆盖间隔 1 条的运算结果及停顿 1 拍后的 Load 数据；
     - `WB -> ID`（写先于读旁路）：覆盖间隔 2 条的 RAW 依赖。
     - 转发目标同时覆盖 **ALU 双输入、`branch_comparator` 双输入、`JALR` 基址、以及 `Store` 待写数据**。
  3. **最小 1 拍 Load-Use（Step 4）**：由于 Load 数据在 `MEM` 级末尾才就绪，仅对紧邻 Load-Use 保留 1 拍停顿（冻结 `PC` 与 `IF/ID`，向 `ID/EX` 注气泡），下一拍即可通过 `MEM/WB -> EX` 拿到正确数据；间隔 ≥ 1 条指令的 Load 依赖完全 0 停顿。

### 4. 控制冒险优化：静态预测 `PC+4` + 优先级裁决 Flush
- **单周期**：分支比较和目标地址在同一周期完成，下一拍直接从正确 PC 取指，无控制冒险。
- **流水线优化原理（Step 5）**：
  - `IF` 级默认推测顺序取指（`PC + 4`），使所有**不跳转分支实现 0 惩罚**；
  - 仅当 `EX` 级确认跳转成立（`ex_flush = 1`）时重定向 `PC <= ex_target_pc`，并同时清空 `IF/ID` 与 `ID/EX` 中的 2 条错误路径指令（惩罚 2 拍）；
  - 严格贯彻**越老的指令越优先**：`ex_flush` 优先级高于 `ID` 级 `data_stall`，确保错误路径上的指令绝不会因停顿而被误保留。

---

## 三、各版本实测性能对比

使用 `lab3/sim/tb_pipeline.sv` 中的标准化基准测试程序（16 元素整数数组求和 + 偶数计数循环，共 **127** 条动态指令，包含 16 次紧邻 Load-Use、23 次跳转成立、9 次分支不跳转及密集 ALU/Store/Branch 依赖）以及 `tb_hello_world` 进行实测：

| 版本 | 架构特点 | 动态指令 (`instret`) | 总周期 (`cycles`) | 数据停顿 (`data_stalls`) | 控制停顿/气泡 (`ctrl_stalls`) | 实测 CPI | 相对 Step 2 周期缩减 | `Hello, World!` 首字节启动周期 |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **Baseline (`main`)** | 单周期（无流水线） | 127 | 127 | 0 | 0 | 1.000* | — | 25 |
| **Step 2** | 五级流水 · 纯 Stall | 127 | 339 | 144 | 66 | 2.669 | 基准 | 64 |
| **Step 3** | + 三级数据转发 | 127 | 227 | 32 | 66 | 1.787 | **-33.0%** | 38 |
| **Step 4** | + 最小 1 拍 Load-Use | 127 | 211 | 16 | 66 | 1.661 | **-37.8%** | 36 |
| **Step 5** | + 预测 `PC+4` & Flush | 127 | **193** | **16** | **48** | **1.520** | **-43.1%** | **34** |

> *注：单周期版本虽然 CPI 恒为 `1.000`，但其单个时钟周期长度 $T_{\text{single}}$ 必须容纳全部 5 级串联延迟；而五级流水线将时钟周期缩短至单级延迟 $T_{\text{pipe}}$。根据 CPU 性能公式：
> $$\text{Speedup} = \frac{T_{\text{single}} \times \text{CPI}_{\text{single}}}{T_{\text{pipe}} \times \text{CPI}_{\text{pipe}}} = \frac{f_{\text{pipe}}}{f_{\text{single}}} \times \frac{1.000}{1.520}$$
> 只要流水线带来的主频提升 $f_{\text{pipe}} / f_{\text{single}} > 1.52$（五级流水在 FPGA 综合中通常可达 2.5× ~ 4×），总执行时间即可大幅优于单周期 CPU。*

---

## 四、回归测试覆盖情况

在最终分支 `pipeline/step5-branch-predict-flush` 上，WSL 环境中全部测试项均一次性通过：
- `make tb_alu`、`make tb_register_file`、`make tb_immediate_generator`、`make tb_controller`：全部通过；
- `make tb_cpu`：65 / 65 条 RV32I 全指令测试全部通过；
- `make tb_pipeline`：连续 RAW（距离 1/2/3）、Load-Use（距离 1/2）、ALU/Load→Store、Store→Load、Load→Branch、JAL→`ra`、JALR、错误路径寄存器与 LEDs MMIO 隔离、CPI 基准测试全部通过；
- `make tb_hello_world`：完整编译的 C 程序经串口正确输出 `Hello, World!\r\n`，验证了复杂函数调用、循环轮询与 UART MMIO 协同工作的正确性。

---

## 五、进一步优化方向（展望）

若后续希望将 CPI 进一步逼近 1.0，可在 Step 5 基础上继续演进：
1. **分支/跳转判定前移至 `ID` 级**：将无条件跳转 `JAL` 或分支比较前移到 `ID` 级，可将跳转惩罚从 2 拍降至 1 拍（需权衡 `ID` 级增加转发与比较器对时钟周期的影响）；
2. **动态分支预测（BTB + 2-bit 饱和计数器）**：在本基准循环中，循环回跳分支 16 次里有 15 次成立，若加入静态“向后跳预测成立”或 2-bit 动态预测器，可将 48 拍控制气泡进一步削减一半以上。
