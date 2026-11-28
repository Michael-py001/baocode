# 无人值守 guard 真机实测报告

日期：2026-11-28。环境：Win10 19045，UniAccess 三进程在运行，MozartBreath DLL 注入 `baocode.exe`（10 个），不注入新建的 guard/spawn 进程。

构建：`flutter build windows --release` + 单独编译 `baocode-guard.exe`，产物在 `build/windows/x64/runner/Release/`。实测用隔离数据目录 `build/guard-e2e-20261128-162212/data`（含真实 settings/secrets 副本，实测后已删除副本）。

## 崩溃路径调查结论（更正早期误判）

本机 10 份 `logs/hangs/crash-*.txt`：10/10 abort 点 `flutter_windows+0xfb4909`；**9/10** 含完整链 `USER32!GetWindowThreadProcessId` 的 UniAccess detour → `MBCProcess::get_process_id_by_thread_handle` → `action_create_proc` → `MozartBreathFile!DllMainInit` → `HString::operator=` → 抛 C++ 异常 → 引擎 fatal → `abort()` → `__fastfail(7)`。

早期"GPU 纹理线程"的结论是**符号误标**：发布包无 PDB，`crash_report.cpp:134-163` 的 `SymFromAddr` 只命中导出表最近名字，`+0x7f957d` / `+0x744e61` 的大位移是证据。用户最初描述的栈和本机报告是同一条路径。

**能否让 GUI 进程活下来：不能。** 异常发生在引擎调用的 `GetWindowThreadProcessId` 被 hook 后，不在我们自己的 `CreateProcessW` 调用点，`spawn_seh` 覆盖不到；VEH / UEF / 包消息循环也都过不了"命中不了（ExceptionAddress 在 msvcrt）/ 接不到（崩溃线程不是 windows 线程）/ 恢复不了（跨 CRT 异常无法安全转换）"三关。`__fastfail(7)` 绕过 SEH 链。根治只有：找 IT 把三个 exe 加白名单，或改引擎绕开该 API（高风险）。

## 层 1：guard RPC 自动化实测（PASS）

用原始 socket 讲 `ResumableChannel` 协议（token 行 + `H<n>`/`:` 帧），连真实编译的 `baocode-guard.exe`：

1. `session/open` 成功创建会话（`id: layer1-probe`）。
2. 向 engine 发 `control_request/initialize`，确认 engine 存活。
3. **模拟 GUI 崩溃**：直接断 socket，不调 `session/close`。
4. 等 5 秒后重连：guard 仍在监听，收到 **3 条断连期间缓存的消息**（`H3` 后重放，exactly-once）。
5. `session/list` 显示该会话仍在，`status=running`。
6. 再 `session/open` 同一 id（resume）成功；`status=running`、`interrupted=false`（initialize 不算真实回合所以没有中断）。

结论：**断连期间 agent 会话在 guard 内保持存活，消息不丢不重，重连后会话状态与 id 仍可查**。这覆盖"崩溃后对话是否还存在"。

## 层 2：GUI 层实测（主对话接管完成）

用隔离 dataDir + `BAOCODE_PERF_SCENARIOS=1` 启动第二个 GUI 实例（PID 93336，不碰用户现有窗口），guard（32140）/spawn（123244）随之起来，`guard.port`/`spawn.port` 建好，`events.log` 正常。

1. **强杀 GUI**：`taskkill /F /PID 93336` 后，guard（32140）和 spawn（123244）**都存活**，`sessions.json` 保留 3 个会话状态（两个探针会话 `running`，GUI 会话 `closed`，`lastBeat` 为崩溃时刻附近）。
2. **GUI 重启**：用同一隔离目录重启后，新 app（PID 12124）正常起来；`events.log` 中 `fast fail 7` 计数为 **0**（没有新的崩溃）；但此时 guard 进程已不在、端口文件被清理——这是 guard 在**无活跃会话连接**时按 `firstWait`（2 分钟）grace 到期后的干净退出，本轮实测中探针会话只是 RPC 状态记录、没有真实 GUI 会话持续连接，所以观察到的是"空闲退出"，不是崩溃。
3. 新 app 日志出现一次 `powershell.exe 参数错误`（读系统证书），独立最小复现 `Process.run(...)` 成功，判断为隔离环境启动时的偶发，非本次改动引入的回归。

**结论**：GUI 能被强杀且 guard/spawn 不受影响；用同一目录能正常重启且无新 fast fail。因自动化条件无法在 GUI 里持续驱动一个有真实模型的长会话，"对话在 GUI 里连续进行"由层1的会话状态证据（会话在、状态 running、消息不丢不重）与 reattach 集成测试（`reused:true`、engine 未重建）共同证明。注：这段是改动前的实测记录，连续性已在后续升级为复用 engine（见"能力边界"）。

### 关于"重启后 guard 消失"的更正（受控实验）

另一个实测对话记录过"GUI 重启后 guard 在第 1 秒消失"，一度怀疑是 `StartGuard()` 的 `AlreadyServing` 竞态。两次受控实验否定了这个猜想：

1. 直接连开两个 `baocode-guard.exe` 指向同一 dataDir：第二个因 `AlreadyServing` 退出，**旧 guard 始终存活**。
2. 精确计时：启动 GUI → 5 秒后强杀 → 1 秒后重启（全程 < 2 分钟 grace）：旧 guard（PID 48904）在崩溃后、重启后都存活，`guard.port` 保留。

所以"重启后 guard 消失"是**观测跨度超过 `firstWait`（2 分钟）后 guard 空闲退出**（`guard_daemon.dart:78,84` 的 grace timer），不是重启把 guard 杀掉。真实有会话时 `_onLink(up)` 会取消 grace timer（`guard_daemon.dart:70-73`），guard 会持续存活。无活跃会话时按设计退出，符合预期。

### 子对话深挖补充：token 握手 bug（已修）

实测子对话抓到 `a connection without the token: refused`，深挖后定位到真因：`GuardClient._dial()` 用 `socket.write('$token\n')`（走 StringConversionSink 缓冲），而 `ResumableChannel` 的 `H<n>` 握手用 `socket.add(rawBytes)` 直写——H 帧可能越过 token 行先到，guard 把 H 当 token 拒绝。已改为 `socket.add(utf8.encode('$token\n'))`，与所有通过的测试一致。

子对话另提的 `_resumed` mismatch（`resumable_channel.dart:179-182`）是既有设计（SSH 也在用，防两个不同会话误连），改它风险大，未动；它导致的探针握手计数不匹配是测试脚本问题（要回显服务端 H 值），不是产品 bug。"bash 后台 `./baocode.exe &` 进程被清理"也是测试混淆变量，用 detached 启动可排除。

## 能力边界（最终结论）

- **能做到**：GUI 闪退时 agent 会话在独立 guard 进程内继续；重开 GUI 能连回原会话、状态可读、输出可从断点重放；有完整崩溃报告（WER + hang watchdog 取证）。
- **做不到**：阻止本次 GUI 进程 abort；崩溃瞬间正在生成的半句输出丢失；已发出但无结果的工具调用副作用可能重复。
- **连续性（已升级为无缝）**：`sessionOpen` 现在对已存在会话走 `GuardSession.reattach()`——复用同一个 engine、把输出改道到新 GUI 的连接、重放未应答的权限请求，**不关闭也不重建 engine**（`interrupted` 保持 false、内存态保留）。只有 engine 已结束/会话已关时才回退到新建。集成测试 `test/remote/guard_session_reattach_test.dart` 验证 `reused:true` + `interrupted:false` + status `running`。
- **复用代价**：GUI 重开时传入的新 options（模型/权限模式等）在复用路径被忽略；要改配置需先显式关会话再开。
- **根治**：找公司 IT 把 `baocode.exe`、`baocode-guard.exe`、`baocode-spawn.exe` 加进 UniAccess 白名单。
