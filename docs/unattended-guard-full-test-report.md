# 无人值守 guard 完整测试报告

日期：2026-11-28 ~ 29。环境：Win10 19045，Flutter 3.47.7 / Dart 3.13.5，VS 18 CMake，UniAccess 三进程在跑。构建分支 `feat/unattended-spawn-guard`。本地 HEAD `08ed04bd` 按用户要求**未推送**。

## 总评

首轮自动化全绿，但真机 crash→restart **发现一个真实 bug**：

> GUI 崩溃后 guard 存活，但重开 GUI 会让 guard 几秒内退出（`ending: mismatch`），会话无法连续。

根因：新 GUI 是全新 `ResumableChannel`（发 `H0`），而长驻 guard 的计数已推进（`H1`），`_resumed` 判 mismatch 后 `stop()`。已修复并**真机验证通过**（见文末「修复验证」）：修复后 crash→restart 中 guard PID 不变、`guard.port` 保留、会话 `running`、`fast fail 7`=0、无 token 拒绝。

最终状态：**自动化门禁 + 真机 crash→restart 均通过**。能力边界（不能阻止 UniAccess 触发的 GUI abort 等）见文末。

## 阶段 1：静态门禁（PASS）

| 命令 | 结果 |
|---|---|
| `flutter analyze --fatal-infos --no-pub` | No issues found（80.7s） |
| `dart format --output=none --set-exit-if-changed <本轮改动 dart 文件>` | 0 changed |
| `node --test .github/scripts/*.test.js` | 14 tests, 0 fail |

analyze 初次报 2 个 info：`packages/bao_remote/test/guard_spawn_client_test.dart:152,172` 的 `curly_braces_in_flow_control_structures`。已补花括号，复跑干净（带 `--fatal-infos`，与 CI 一致）。

## 阶段 2：Dart 单测 / 集成测试（PASS，25 项）

```
flutter test --no-pub test/remote/guard_registry_test.dart \
  test/remote/resumable_channel_test.dart test/remote/rpc_peer_test.dart   # 21 项全绿
flutter test --no-pub test/remote/guard_daemon_test.dart \
  test/remote/guard_rpc_test.dart test/remote/guard_session_reattach_test.dart # 3 项全绿
flutter test --no-pub test/kernel/claude_code/guard_client_handshake_test.dart # 1 项全绿（新增）
```

- registry：4 项（落盘往返、状态/中断标记、删除、坏文件容错）
- resumable_channel：9 项（含断链 exactly-once 重放、静默断链、mismatch/overflow、断前请求断后应答）
- rpc_peer：8 项（请求/应答、通知、类型异常、取消、关闭、非 JSON 行跳过、版本不符拒绝）
- guard_daemon：真 guard 进程经 socket 回答 `session/list`
- guard_rpc：`process/run` 真的经 SEH 服务起 `cmd.exe`，pid/stdout/exit=7
- guard_session_reattach：断连重连 `reused:true`、`interrupted:false`、engine 未重建

`test/remote/server_session_test.dart` 带 `@TestOn('mac-os || linux')`，本机 Windows 无测试运行（如实记为未在本机跑，非失败）。

新增 `test/kernel/claude_code/guard_client_handshake_test.dart`：用真正的 `GuardClient._dial()` 连带 token gate 的 `GuardListener`，断言服务端收到的第一行是 token、且 `session/list` 能拿到应答。补上 `08ed04bd` token 握手修复此前**零测试覆盖**的缺口。注意：在本机 Dart 3.13.5 上把源码临时改回 `socket.write()` 该测试仍通过（`write`+`add` 同块浏览器顺序保持），所以它验证的是「首行是 token + 握手能通过」的线上路径，竞态本身在这台机器上不可确定性复现。

SpawnClient 协议测试是独立 `void main()` 脚本，`flutter test` 不发现，单独跑：

```
dart run packages/bao_remote/test/guard_spawn_client_test.dart   # 8/8 ok，EXIT=0
```

初次发现该脚本 8 项断言全过但**进程不退出**（3 分钟超时）：假服务持有 socket 句柄，`main` 返回后 VM 不结束。已加显式 `exit(0/1)` 收尾，现 EXIT=0。

## 阶段 3：C++ / 协议层（PASS）

VS 自带 CMake（`D:/Program Files/Microsoft Visual Studio/18/Community/.../cmake.exe`，不在 PATH）：

```
cmake --build build/windows/x64 --config Release --target spawn_shim_test baocode-spawn baocode_spawn
```

- `spawn_shim_test.exe`：4/4 `ALL OK`（C++ 异常被 `__except` 接住；无关异常不外泄；空 PROCESS_INFORMATION 被拒；正常 spawn 拿到 exit 7）
- `python -I windows/spawn_shim/test_protocol.py`：`pid 129288 / stdout b'hello spawned \r\n' / exit 7 / PASS`

## 阶段 4：Release 产物重建（PASS）

```
flutter build windows --release --no-pub                       # √ baocode.exe
dart compile exe packages/bao_remote/bin/bao_guard.dart -o <Release>/baocode-guard.exe
cp <spawn_shim/Release>/baocode-spawn.exe baocode_spawn.dll <Release>/
```

四个产物时间戳均为 23:03，晚于最新源码改动（22:58）。真机用的是含 token 修复的新二进制，不是旧包。

## 阶段 5：真机 GUI 实测（隔离目录，独立进程）

隔离目录 `build/guard-full-e2e-20261128-230403/data`，从真实 `%APPDATA%\baocode` 复制 settings + secrets（仅测试期间，测试后已删除副本）。用 WMI `Win32_Process.Create` 启动第二个 GUI（bash 后台 `&` 会随 shell 被回收，已弃用）。用户原有 GUI PID 99592/90548 全程未动。

**崩溃前**：GUI PID 129636、guard PID 81832、spawn PID 129708 都存活；`guard.port`/`spawn.port` 建好；guard 内 2 个会话 `status=running`、`interrupted=false`；`events.log` token 拒绝计数 0、`fast fail 7` 计数 0。

**强杀 GUI**：`taskkill /F /PID 129636` → GUI 消失，**guard 81832 与 spawn 129708 都存活**，`sessions.json` 仍保留两个 running 会话，`fast fail 7` 0。这一半承诺成立。

**重启 GUI（同一目录）**：新 GUI PID 127968 正常起窗、无新 `fast fail 7`；但 **guard 进程在几秒内消失、`guard.port` 被删**（远早于 `firstWait` 2 分钟 grace；guard 走的是干净 `stop()`，`sessions.json` 被重写且其中一个会话变 `closed`）。

### 根因（受控探针确认）

用独立 Python 探针直连真实 `baocode-guard.exe` 复现：

```
连接1：token → 读服务端 H0 → 回 H0 → session/list 得到应答 → 发 A1 → 断开   [guard 存活]
连接2：token → 读服务端 H1 → 回 H0（新客户端从 0 开始）→ guard 退出
guard stderr: ... ending: mismatch
```

`ResumableChannel._resumed`（`resumable_channel.dart:179-182`）把 `H0` 判为 count 不匹配 → `_end(mismatch)` → `GuardDaemon.run()` 的 `Future.any([peer.done, channel.ended])` 触发 `stop()`。重开的 GUI 每次都是全新的 `GuardConnection` → 全新 `ResumableChannel`（`_acked=0`），而 guard 侧的 `_acked` 已被旧连接推进到 1+。**这就是崩溃后恢复失败的根因。**

注：现有 `guard_session_reattach_test.dart` 没发现它，因为测试在断线重连时**复用了同一个 `ResumableChannel` 对象**（注释里写明「matching GuardClient」），但真实 GUI 重启是**新进程、新对象**。之前 `gui-report.md` 推测的 `StartGuard` 竞态不是主因。

## 修复（已实施并验证）

方案：在 `ResumableChannel` 加可选开关 `resetOnFreshPeer`（默认 `false`），只在 guard 与 GUI 两端的 channel 上打开。开关打开时，`_resumed` 遇到无法 ack 的 H（典型是全新客户端的 `H0`）不再 `_end(mismatch)`，而是 `_reset()` 计数后对称地重新握手，双方收敛到全新 channel。SSH / `server_session` 与所有默认构造仍走原 `mismatch` 路径，语义不变。

- 代码：`packages/bao_remote/lib/src/rpc/resumable_channel.dart`（开关 + `_reset()` + 对称收敛）、`guard_daemon.dart` 与 `guard_client.dart`（两端打开开关）。
- 回归测试：`test/remote/resumable_channel_test.dart` 加 2 项（advanced↔fresh、双 advanced 收敛）；`guard_session_reattach_test.dart` 改为**两个独立 `GuardClient`** 模拟 GUI 重启（各自新 channel），并让心跳先 ACK 以推进 guard 计数——已验证：把开关关掉该测试必然超时失败，打开后通过。
- 自动化：全项目 `flutter analyze --fatal-infos --no-pub` 干净；guard 相关 Dart 测试 27/27 PASS。

### 修复验证：协议探针（PASS）

对重编后的 guard 重跑之前失败的探针：连接1 握手 + ACK 推进计数后断开，连接2 以全新 `H0` 重连——**guard 存活（exit=None），stderr 无 `ending: mismatch`**。修复前同样步骤 guard 退出。

### 修复验证：真机 crash→restart（PASS）

隔离目录 `build/guard-fix-e2e-20261129-161252`，WMI 启动 GUI 138000、guard 135640、spawn 131500，会话 `3a677272…` 为 `running`/`interrupted=false`。

1. `taskkill /F /PID 138000` → GUI 消失，**guard 135640 存活**，会话仍 running。
2. 同目录重启 GUI（141216）→ **guard PID 仍是 135640（原进程，未重建）**；`guard.port` 保留；`sessions.json` 原会话 `running`、`interrupted=false`，新会话也 running；`fast fail 7`=0、token 拒绝=0。
3. 清理：测试 GUI、测试 guard 已 kill，隔离目录里的 settings/secrets 副本已删除。

这正是修复前失败的那个环节，现通过。

## 能力边界（结论）

- **成立**：崩溃时 agent 会话在独立 guard 内保持 running；强杀 GUI 后 guard/spawn 不被带崩；**重开 GUI 复用同一个 guard、会话不中断**；spawn 全部改道 C++ SEH 服务；token 握手与 channel 重连修复均已上线并真机验证。
- **本就无法做到**：阻止 UniAccess 触发的 GUI abort（被 hook 的是引擎调用的 `GetWindowThreadProcessId`，不在我们的 `CreateProcessW`）；崩溃瞬间半句输出丢失；grace 到期空闲退出；复用路径忽略新 options；重置会丢弃崩溃瞬间未确认的旧输出（由 sessions 层恢复状态）。

## 交付状态

- 本轮改动：`resumable_channel.dart`、`guard_daemon.dart`、`guard_client.dart`（核心修复）；`guard_spawn_client_test.dart`、`resumable_channel_test.dart`、`guard_session_reattach_test.dart`（测试）；新增 `test/kernel/claude_code/guard_client_handshake_test.dart`（token 握手回归）；本报告。
- `08ed04bd` 仍未推送；本轮改动也未提交（按用户要求）。
- 备注：验证中 `flutter clean` 曾清掉 Release 产物与 WebView2 SDK；已从 NuGet 取回同哈希 SDK 并完整重建，四个产物时间戳均晚于源码。
