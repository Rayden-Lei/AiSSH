# M6 验证脚手架（t8 照单执行清单）

> t12（M6-12）交付。本文档把 t8（M6-8 全量构建与真机启动冒烟）的五条验收标准
> 展开成可直接复制执行的命令清单：每步含命令、预期输出、失败排查入口。
> 环境事实均在本机实测（2026-08-30，macOS + DevEco Studio 26 / SDK 26）。
> 陷阱详见 docs/environment-macos-api26.md《关键陷阱：跨平台迁移必须删 entry/.cxx》
> 与 docs/architecture.md §7（混淆规则）。

## 0. 环境事实（本机实测）

| 项 | 实测结果 |
| --- | --- |
| 设备 | HUAWEI Pura 80，序列号 <设备序列号>，USB 连接 |
| `devecocli device list` | 能看到设备（Name=HUAWEI Pura 80, Serial=<设备序列号>, Kind=device） |
| `hdc list targets` | 输出 <设备序列号> |
| hdc 二进制 | `/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc`（注意：t12 任务描述里的 `native/toolchains` 路径**不存在**，真实路径无 `native` 层；且 hdc 不在 PATH，直接敲 `hdc` 会 command not found，用绝对路径或 alias） |
| `hdc shell hilog` | 通路正常（可读设备日志；开头几行 Selinux PARAM 告警是 hilog 工具自身行为，非应用错误） |
| timeout/gtimeout | **本机都没有**（macOS 无 GNU coreutils）——60 秒窗口用 §4 的 sleep + `hilog -x` 回看方案，不要写 timeout |
| 构建 CLI | `devecocli build [--build-mode release]`、`devecocli run --device <serial> --module entry`（封装本机 DevEco 工具链；见环境文档《工具链备忘》） |

准备动作（每个 shell 会话一次，后续命令依赖）：

```zsh
source ~/.zshrc >/dev/null 2>&1
cd /Users/lei/ai/AiSSH
alias hdc=/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc
```

---

## 1. 验收①干净全量 debug 构建（非增量假过）

```zsh
rm -rf entry/.cxx entry/build && devecocli build
```

**预期输出**（关键行）：
- `BuildNativeWithCmake` 实际执行（ConfigureCmake + 全量 ninja，146 个 .o 重编，约 4 秒量级）
- `CompileArkTS ... Finished`（带毫秒数，**不能是 UP-TO-DATE**）
- `BUILD SUCCESSFUL`，产物 `entry/build/default/outputs/default/entry-default-signed.hap`

**失败排查**：
- 症状"构建异常快、CompileArkTS UP-TO-DATE"→ 增量缓存假过：确认 `rm -rf` 真的执行了（跨平台缓存陷阱，环境文档《关键陷阱》章节）；C++ 或 SDK 变更后这是强制步骤
- CMake configure 报 Windows 路径（D:/Software/...）→ `.cxx` 里有旧 CMakeCache：同样靠 §1 的 rm 解决
- 签名失败 → `devecocli signature generate` 重建（环境文档验证链第 2 步）

## 2. 验收②release 构建（混淆真实执行）

```zsh
rm -rf entry/build && devecocli build --build-mode release
```

**预期输出**：
- `CompileArkTS ... Finished` 实际执行 + 混淆 pass 运行
- `BUILD SUCCESSFUL`，产物在 `entry/build/release/outputs/...`

**失败排查**：
- 症状"几百毫秒完成、CompileArkTS UP-TO-DATE"→ release 复用了 debug 的 ArkTS 增量产物，混淆根本没跑（架构 §7 记录的陷阱）：release 前必须 clean，不允许增量
- ArkTS 混淆报错（属性名/顶层名）→ 看 `entry/obfuscation-rules.txt` 的 keep 列表是否覆盖新 NAPI 名与 DTO 字段；M6 新增了 `sshAuthPublicKey`/`sshSubmitSignature`（t4 已加）与 NavDestination 路由名（t6/t7 负责补）

## 3. 验收③debug 与 release 包部署真机

debug：
```zsh
devecocli run --device <设备序列号> --module entry
```
release：先确认 §2 产物存在，再：
```zsh
devecocli run --device <设备序列号> --module entry   # run 自动用最近构建模式？不——
```
> **注意**：`devecocli run` 部署的是当前构建产物；debug/release 交替时先按 §1/§2 重新
> build 出对应模式再 run。部署成功的判定：终端显示 install/launch 成功，手机亮起
> AiSSH 首页（M6 起为 Navigation 宿主 + HostList）。

**失败排查**：
- `device not found` → `devecocli device list` 复查；手机 USB 调试授权弹窗要点允许
- 安装签名错误 → `devecocli signature generate` + `devecocli auth status`
- 启动即闪退 → 直接进 §4 抓 hilog 看 crash 栈

## 4. 验收⑤hilog 60 秒窗口无 crash/fatal

本机无 timeout，用"运行 60 秒后回看缓冲区"方案（比实时流更可靠，不丢启动期日志）：

```zsh
# app 已在真机上启动（§3 的 run 会自动拉起）
sleep 60
hdc shell hilog -x | grep -iE 'aissh|crash|fatal'
```

**预期输出**：
- AiSSH 自身日志正常出现（storage 层 tag `AiSSH.Storage` / 会话层 tag `AiSSH.Session`，domain 0x0610/0x0620）——这是**好事**，证明日志通路在
- **无** `Cppcrash`/`Jscrash`/`appfreeze`/`FATAL` 行，无 C++ 栈回溯

**备选（实时流观察）**：
```zsh
hdc shell hilog | grep -iE 'aissh|crash|fatal' > /tmp/m6-hilog.txt &   # Ctrl-C 或 kill %1 结束
```

**失败排查**：
- 有 crash 栈 → 栈顶模块名 + 行号定位：C++ 栈查 `libsshnapi.so`（NAPI 层）、JS 栈查页面/组件名；崩溃日志同时看 `hdc shell hilog -x -t app | tail -100`
- 只想清掉旧日志再来一轮 → `hdc shell hilog -r`（清缓冲区）后重跑场景
- hilog 完全无输出 → 检查 alias（§0）与设备连接

## 5. 验收④release 包 Ping 返回 pong:hi（NAPI keep 名单有效性）

**操作步骤**（人工，需肉眼确认）：
1. §2 release 构建 + §3 release 部署后，手机打开 AiSSH
2. 若 M6 调试 UI（Ping 按钮）已迁入：直接点 **Ping** 按钮
   —— 若调试按钮已被 Navigation 改造移除，临时用 HostList 页任一入口触发一次
   NAPI 调用亦可（目的相同：证明 release 混淆没吃掉 NAPI 名）
3. **预期**：按钮返回 `pong:hi`（或等价 NAPI 往返成功）

**失败排查**（出现 `is not a function` / 按钮无响应）：
- 属性名混淆吃掉了 NAPI 方法名：`entry/obfuscation-rules.txt` 的 `-keep-property-name`
  必须含 `pingNative tcpEcho sshConnect sshAuthPassword sshExec sshDisconnect sshOpenShell
  sshChannelWrite sshResizePty sshChannelClose sshAuthPublicKey sshSubmitSignature
  addEventListener removeEventListener` 与 DTO 字段（`session hostKey type sha256Base64 raw
  output exitCode channelId sessionId kind data errorCode message requestId algo`）
- 修 keep 名单后：**必须重跑 §2 的 clean release**再部署（增量不重跑混淆 pass）
- 这是混淆破坏的最早暴露点，M1 起的惯例（架构 §7/§11 风险表）

## 6. t8 执行顺序建议（照单跑）

```zsh
# ①干净 debug 构建
rm -rf entry/.cxx entry/build && devecocli build
# ②clean release 构建
rm -rf entry/build && devecocli build --build-mode release
# ③deploy release（先验最险的混淆链路）
devecocli run --device <设备序列号> --module entry
# ④Ping 按钮 → pong:hi（§5）
# ⑤hilog 60 秒窗口（§4）
sleep 60 && hdc shell hilog -x | grep -iE 'aissh|crash|fatal'
# ⑥换 debug 包再来一遍 ③④⑤（debug 与 release 都要装过、启动过）
rm -rf entry/build && devecocli build
devecocli run --device <设备序列号> --module entry
```

每步把"命令 + 关键输出"（BUILD SUCCESSFUL 行 / device list / pong:hi 截图或文本 /
hilog 过滤结果）记进 t8 任务 output 作为证据。
