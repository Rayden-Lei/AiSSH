# AiSSH 项目架构设计

## Context

仓库 `D:\VS_project\harmony\AiSSH` 当前是 DevEco Studio 生成的初始脚手架（HarmonyOS Next API 23，单 `entry` HAP，`pages/Index.ets` 仅有 Hello World，未声明任何权限，未引入任何 SSH 库，也没有 `cpp/` 目录与 CMakeLists）。目标是把它演化成华为手机上的原生 SSH 客户端。

本设计文档解决"在写下第一行业务代码之前，必须先定下来的结构性决策"，覆盖目录划分、NAPI 边界、线程模型、终端渲染策略、凭据存储分工、路由与权限、混淆与发布、里程碑和需要在 M1/M2 就验证掉的高风险项。

用户已确定的范围（本文不再质疑）：
- SSH 协议层：NAPI + libssh2 + mbedtls
- 首版功能：密码认证 + 公钥认证（RSA/Ed25519） + 多会话/多标签 + SFTP + 端口转发
- 终端 UI：自研 ArkUI 终端，自写 VT100/xterm 子集解析器，Canvas 渲染
- 凭据存储：Asset Kit + HUKS，主机元数据进 preferences

---

## 0. 实施状态（2026-05-25）

**本文档原是 M1 前的规划。M1–M5 已完成并落地真机；M6 完成（代码层全交付 + debug/release 双通道真机冒烟通过；公钥免密真机闭环由 t10 验证）；M7 仍按本文规划推进。** 阅读本文时请把 §1–§9 当作"目标架构"，结合下面这张当前快照与 §10 的里程碑实绩看：

### 已建立的基础设施（M1–M4）
- **原生模块** `libsshnapi.so` 可用：包含 mbedtls 3.6.2 + libssh2 1.11.1 vendored 静态链接（`cpp/thirdparty/`，46 MB 源码），编出后 .so 约 1.x MB
- **Promise NAPI 范式**已落地：M2 `napi_async_work` 模板（一次性操作）+ M4 `napi_threadsafe_function` 模板（持续流）
- **事件驱动 SSH 内核**：per-Session `std::thread` + libssh2 非阻塞 + `poll(socket + wakePipe)` + 命令队列；全局 TSFN 单例承载 Promise resolve 与 channel data 事件
- **可用 NAPI**：`pingNative` `tcpEcho`（探针）；`sshConnect` `sshAuthPassword` `sshExec` `sshOpenShell` `sshChannelWrite` `sshResizePty` `sshChannelClose` `sshDisconnect` `addEventListener` `removeEventListener`；M6 增 `sshAuthPublicKey` `sshSubmitSignature`（公钥认证两段式签名桥，App 层用 core/napi 的 signer 形包装）
- **release 混淆链路**通：M1 起 `obfuscation.enable=true`，所有 NAPI 名走 `-keep-property-name` + `-keep-global-name`
- **真机已验证**：连真实云 sshd 跑 exec、Open Shell 后实时回显 `ls` / `top`

### M5 已完成（真机渲染验证通过）
- **VT 解析 + Canvas 终端渲染**（§4）：VtParser / VtDispatcher / ScreenBuffer / Canvas 渲染 / KeyMap / IME 桥，xterm 语料库通过

### M6 代码层完成
- **持久化层**（§5）：HostRepository（单 key 全量 JSON，懒加载常驻内存，零 N+1）/ CredentialVault（Asset Kit，alias `pwd.<hostId>`，SYNC_TYPE=NEVER）/ KnownHostsStore（`host:port` 粒度 TOFU 存档）/ PrefKeys（storage/ 四文件）
- **会话管理层**（§3）：SessionStateMachine 纯函数状态矩阵（8 态 × 18 事件）+ Session（native 句柄 + 注入式回调）+ SessionManager 模块级单例 + HostKeyVerifier（TOFU 三分支，宁阻断不放过）
- **Navigation 路由**（§6）：Index 改 Navigation 宿主，pageMap 字符串解析 HostList / EditHost / TerminalTabs / KeyManager / Settings / About（零反射，不用 routerMap）
- **TOFU 指纹验证**：首见存档 / 匹配静默通过 / 变更弹 FingerprintDialog 决议（Abort 默认，Replace 需重输 alias）
- **公钥认证 NAPI 签名桥**（§2）：native 两段式（probe 拒签捕获待签负载 → TSFN `sign` 事件 → 带签名重试），App 层 `sshAuthPublicKey(session, user, publicKeyOpenSsh, signer)` 包装，私钥不出 HUKS；签名算法从待签负载解析防 libssh2 rsa-sha2 升级名偏差
- **KeyStore / HUKS 密钥生命周期**（§5，M6-5）：KeyStore.ets（generate / hasKeyItem 前置幂等 remove / 孤儿私钥回滚，RFC 8332 签名映射 ssh-ed25519=NONE、rsa-sha2-256/512=PKCS1_V15+SHA256/512）+ OpenSshFormat.ets 纯编解码层（SSH wire blob → authorized_keys 单行，18 用例已知答案测试对齐真实 ssh-keygen 向量）+ Asset 公钥存储（`pub.<ref>`）+ SessionManager publickey 分支接入签名桥
- **配置收尾（M6-7）**：混淆名单补齐 M6 NAPI / DTO / 路由名；`module.json5` 加 `GET_NETWORK_INFO`

### 仍按 §1–§9 规划等开发
- **SFTP + 端口转发**（§2/§5/§9）：M7
- **后台保活与通知**（§3 / §11 风险 #8）：M7

### 风险闸关闭情况
§11 中 #1（libssh2 NDK 可移植）、#2（HUKS Ed25519）、#4（release 混淆吃 NAPI 名）三条已实证。其余按各自里程碑验。

---

## 1. 模块与目录结构

**v1 保持单 HAP（`entry`）**。HSP/HAR 拆分会拖慢 hvigor 冷构建 1.5–2x，并把 .so 打包契约复杂化，没有相应收益。但 `core/terminal/` 与 `core/ssh/` 必须保持"零 ArkUI import"，未来可零成本切成 HAR。

`entry/src/main/ets/` 划分（`✅` = M1-M4 已建；其余 M5/M6/M7 视里程碑创建）：

```
✅ entryability/      EntryAbility.ets（M6 后构造 LifecycleBridge；当前仅默认实现）
✅ entrybackupability/ EntryBackupAbility.ets（M6 后导出主机元数据；当前空实现）
✅ pages/             Index.ets（M5/M6 前临时承载所有 demo UI；M6 改造为 <Navigation> 宿主）
   views/             HostListPage / EditHostPage / TerminalTabsPage /
                      SftpBrowserPage / KeyManagerPage / SettingsPage / AboutPage  [M6/M7]
   components/        terminal/* sftp/* common/*（PasswordPrompt、FingerprintDialog 等）[M5/M6]
   viewmodels/        @Observed VM，桥接 Session 事件 -> @State  [M5/M6]
   core/ssh/          SessionManager（单例）、Session、SessionStateMachine（纯函数）、
                      ChannelStream、SftpClient、PortForwarder、KeepAlive、HostKeyVerifier  [M6/M7]
   core/terminal/     VtParser、VtDispatcher、ScreenBuffer、Cell、CharsetTable、
                      UnicodeWidth、KeyMap   ← 不能 import 任何 @ohos/arkui  [M5]
✅ core/napi/         NativeSsh.ets（唯一 import .so 的文件）；NativeTypes.ets [M6 拆出]
   core/errors/       AppError、ErrorCode（统一错误折射）[M5/M6]
   storage/           HostRepository、CredentialVault、KeyStore、KnownHostsStore、PrefKeys  [M6]
   services/          LifecycleBridge、BackgroundKeepAlive、ThemeService  [M6/M7]
   utils/             Bytes、Logger（包装 hilog）、Debounce、Result<T,E>  [M5/M6 按需]
   types/             Host、Credential、PortForwardRule、SessionEvents  [M6/M7]
```

`pages/` 故意只留 `Index.ets`，所有真实页面是 NavDestination，路由名通过 builder 解析——避开 `-enable-filename-obfuscation` 与 `@Entry` 反射的冲突。（M5 之前 Index.ets 还兼做调试 UI；M6 重构为路由宿主。）

---

## 2. NAPI / 原生模块

### 目录

实际结构（截至 M4，✅ = 已建）：

```
entry/src/main/cpp/
✅ CMakeLists.txt                          # 含 CMAKE_CXX_STANDARD 17、install/export 命令覆盖为 no-op
✅ types/libsshnapi/Index.d.ts             # 含 oh-package.json5 (name=libsshnapi.so)
✅ napi/   module_init.cpp                 # 仅 Init + register
✅         probe_bindings.cpp              # pingNative + tcpEcho（M1/M2）
✅         ssh_bindings.cpp                # ssh* + addEventListener/removeEventListener；arg 助手内联
✅         bindings.h                      # Register{Probe,Ssh}Bindings 声明
           sftp_bindings.cpp、forward_bindings.cpp     [M7]
✅ core/   SshSession.{h,cpp}              # 已内含 worker thread + TSFN 单例 + listener registry +
                                           # base64 + 简易错误辅助，没有拆出独立的 WorkerThread/
                                           # EventQueue/HostKey/TsfnDispatcher 文件（M5+ 视复杂度再拆）
           SftpSession、Forwarder         [M7]
✅ platform/ SocketPosix.{h,cpp}          # M2 tcpEcho 用
           PollSelect                     [可能并入 SshSession，按需建]
✅ thirdparty/ libssh2/、mbedtls/         # 整目录 vendor，去 .git；不用 prebuilt 缓存目录
```

### 第三方库构建策略

**vendor 源码 + CMake `add_subdirectory`**，在 `CMakeLists.txt` 加一个开关检测 `thirdparty/prebuilt/<abi>/` 命中时跳过编译。
- 静态链接进 `libsshnapi.so`：`CRYPTO_BACKEND=mbedtls`、`BUILD_SHARED_LIBS=OFF`、关闭 examples/testing/zlib。
- Release 加 `-fvisibility=hidden -ffunction-sections -fdata-sections -Wl,--gc-sections -flto`，目标 .so < 1.5 MB。

### ABI

**v1 仅 `arm64-v8a`**。HarmonyOS Next 手机全 64 位。等团队要在 DevEco 模拟器上日常调试时，再加 `x86_64`，且用 `buildOptionSet` 名为 `emulator` 圈住，永远不进 release。

### NAPI 接口面

**实际命名约定**：与 SSH 直接相关的方法统一加 `ssh` 前缀（避免与未来可能的其他子系统命名冲突，也让混淆 keep 列表一眼看出范围）。`pingNative`/`tcpEcho` 为基础设施探针，无前缀。

M1–M4 已落地（`✅`）：

```ts
// 探针（M1/M2）
✅ pingNative: (input: string) => string;
✅ tcpEcho:    (host, port, payload: ArrayBuffer) => Promise<ArrayBuffer>;

// SSH 会话（M3/M4）— 句柄是不透明 number，由 native 侧的 g_sessions 持
✅ sshConnect:        (host, port) => Promise<{ session: number, hostKey: HostKeyInfo }>;
✅ sshAuthPassword:   (session, user, password) => Promise<void>;
✅ sshExec:           (session, cmd) => Promise<{ output: ArrayBuffer, exitCode: number }>;
✅ sshOpenShell:      (session, term, cols, rows) => Promise<{ channelId: number }>;
✅ sshChannelWrite:   (session, channelId, data: ArrayBuffer) => Promise<number>;
✅ sshResizePty:      (session, channelId, cols, rows) => Promise<void>;
✅ sshChannelClose:   (session, channelId) => Promise<void>;
✅ sshDisconnect:     (session) => Promise<void>;
✅ addEventListener:    (cb: (e: NativeEvent) => void) => number;
✅ removeEventListener: (id: number) => void;
```

M6/M7 待补：

```ts
// 公钥认证 — 私钥不出 HUKS，native 把签名负载抛回 JS，JS 调 huks.sign 后回签名
sshAuthPublicKey: (
  session, user, publicKeyOpenSsh: string,
  signer: (data: ArrayBuffer, algo: 'rsa-sha2-256'|'rsa-sha2-512'|'ssh-ed25519')
    => Promise<ArrayBuffer>
) => Promise<void>;                                                              [M6]

// SFTP
sshSftpOpen / sftpReadDir / sftpStat / sftpRead / sftpWrite / sftpRename / sftpRemove  [M7]
// 端口转发
sshForwardLocal / sshForwardRemote / sshForwardCancel                                  [M7]
```

两个关键约定：
- 公钥认证用 `signer` 回调，私钥永不离开 HUKS，避开 linter 的 `@security/no-unsafe-rsa-sign`。
- shell 出站数据走**单一全局** TSFN（`addEventListener`），由 sessionId/channelId 在 ArkTS 侧分发，避免 TSFN 数量爆炸与 backpressure 难管理。

### 线程模型（M4 已落地）

- **每个 Session 一条 `std::thread`**（直接是 `SshSession` 的成员，未拆 `WorkerThread` 类——实测复杂度不需要），持有 socket fd 与 `LIBSSH2_SESSION*`，跑 `poll()` 事件循环。
- 出站调用入 `std::queue<unique_ptr<Command>>` + `std::mutex`（M4 用普通队列而非 SPSC——单生产者单消费者优化收益小，可读性优先）；worker 通过全局 `napi_threadsafe_function` 回主线程 resolve Promise。
- **wake pipe**：worker 在 `poll(socket + wakeRead, ...)` 阻塞，`Post()` 入队后向 `wakeWrite` 写一字节，把 worker 从 poll 唤醒——按键到 `channelWrite` 延迟接近零。
- 入站数据通过全局 TSFN（`napi_tsfn_blocking` + 队列上限 1024）天然反压——JS 排空不了时直接阻塞 worker 入队。
- **不**用 `uv_async_t`。**不**用 ArkTS 侧 TaskPool 包一层（无意义二次跳线程）。**不**用 `@ohos.net.socket`（libssh2 必须自己持 fd 配合 `libssh2_session_block_directions`）。
- TaskPool 用在它真正合适的地方：纯 TS 重 CPU——大段粘贴时的 VT 解析（>64 KiB）、大 SFTP buffer 的 base64。

---

## 3. ArkTS 运行时模型

**当前实施状态注**：M1-M4 **没有**实现 ArkTS 端的 SessionManager——session 的生命周期、worker 线程、libssh2 句柄全在 C++ 侧（`ssh_bindings.cpp` 的 `g_sessions: unordered_map<int, unique_ptr<SshSession>>`），ArkTS 只持有不透明的 `session: number`。这意味着：M5/M6 才会引入下面的 TS 层（VM、eventBus 转发等），M1-M4 期 Index.ets 是直接调 NAPI 并自管 listener id。下面的设计 M6 开始按计划落地。

- **SessionManager 是普通 TS 模块单例**（`export const sessionManager = new SessionManager()`），**不**进 AppStorage——AppStorage 适合原子 UI 状态，Map 装 Session 会触发昂贵的 diff。它是 native `session: number` 句柄之上的薄包装：持有元数据（host 别名、连接时间、当前 channel 列表）、订阅全局 `addEventListener` 后按 sessionId 分发到 per-Session 的 EventEmitter。
- `Session` 用纯函数状态机 `SessionStateMachine.ets`：`(state, event) => state`，可在本地单测覆盖。
- UI 反应性由 `@Observed` 的 ViewModel 订阅 `Session.eventBus` 后转 `@State` 实现。
- `EntryAbility.onCreate` 构造 `LifecycleBridge`，把 `onForeground/onBackground` 转发给 SessionManager。
- 后台策略：前台 keep-alive 60s、后台降到 30s 并暂停渲染；后台超 **5 分钟**优雅断开。**只有**进行中的 SFTP 传输调用 `backgroundTaskManager.startBackgroundRunning(DATA_TRANSFER, ...)` 并挂常驻通知，结束立即释放。闲置 shell 不申请后台。
- `@Sendable` 边界：`Cell` 与 `KeyMap` 输出需要 `@Sendable`（>64 KiB 解析跳 TaskPool 时用）；`ScreenBuffer` 不 Sendable；`signer` 回调函数不能跨 Worker，认证流程留在主 TS 线程。

---

## 4. 终端渲染层

- **解析与渲染拆分**：`VtParser` 实现 Paul Williams VT500 状态机，输出 `VtAction`；`VtDispatcher` 消费 action 改 `ScreenBuffer`。这样解析器可脱机用 xterm 一致性语料库做单测。
- `ScreenBuffer` 含 primary/alternate 双 buffer、scrollback ring（默认 5000 行）、cursor、DECSC saved cursor、tab stops、当前 SGR。
- **渲染走 Canvas + 脏行追踪**，**不**用 `LazyForEach`。
  - 每帧 `requestAnimationFrame`：`dirtyRows` 空就跳；否则 `clearRect` 单行后按 SGR 连续段批 `fillText`。
  - 光标单独一层叠绘，blink 不污染脏行。
  - 字节流 16 KiB/微任务进入解析器；队列超 1 MiB 时进入"fast-path"（合并 SGR-only 更新、关 blink）防止 OOM。
- **输入层**：`TerminalInputLayer.ets` 用一个透明 1px 的 `TextInput` 吃 IME 与软键盘事件，硬件键走 `onKeyEvent` 经 `KeyMap` 转 VT 字节。
  - IME composition 期间**不**转发；commit 后取 `diff(newValue, lastCommitted)`，UTF-8 编码写入 channel，随后 `controller.setText('')`。
  - 软键盘上方必须有 Esc/Tab/Ctrl/方向/`|`/`/` 的修饰条。
- **字体**：rawfile 内置 JetBrains Mono Regular+Bold subset，`font.registerFont` 注册；CJK 回退 `HarmonyOS Sans SC`；EastAsianWidth + Emoji-Presentation 走预计算表 `UnicodeWidth.ets`，**不要**运行时 `Canvas.measureText`。

---

## 5. 数据与存储

### Asset Kit vs HUKS 分工

- **HUKS（`@kit.UniversalKeystoreKit`）**：生成与持有非对称私钥（RSA-2048/3072、Ed25519），key non-extractable，签名在 HUKS 内完成。公钥认证流程的 `signer` 回调走它。
- **Asset Kit（`@kit.AssetStoreKit`）**：存"需要明文取出"的 secret——SSH 登录密码、公钥字节、key comment。所有写入强制 `Asset.Tag.SYNC_TYPE = NEVER`、`ACCESSIBILITY = DEVICE_FIRST_UNLOCKED`。

### 存储分配表

| 数据 | 落点 |
| --- | --- |
| Host / Port / User / TerminalType / keepAlive | `preferences:hosts.v1` |
| Known host 指纹 | `preferences:knownHosts.v1`（非 secret） |
| 端口转发规则 | `preferences:forwards.v1` |
| 应用设置 | `preferences:settings.v1` |
| SSH 密码 | Asset Kit，alias=`pwd.<hostId>` |
| 私钥 | HUKS，alias=`key.<credentialRef>` |
| 公钥 + comment | Asset Kit，alias=`pub.<credentialRef>` |

### TOFU 流程

`HostKeyVerifier.verify`：首见 → `FingerprintDialog` 展示类型 + SHA-256 → 用户确认后存。指纹变更 → 红色阻塞弹窗，默认 "Abort"，"Replace and continue" 需要重输 host alias 二次确认，并把变更写入审计 row。

---

## 6. 路由

用 **`Navigation` + `NavPathStack`**（旧 `router` 在 Next 上已废弃，且与文件名混淆不友好）。

`pages/Index.ets` 持 `@State NavPathStack`，注册一个 builder 按名解析：
`HostList | EditHost | TerminalTabs | SftpBrowser | KeyManager | Settings | About`。

`entry/src/main/resources/base/profile/main_pages.json` 保持：
```json
{ "src": ["pages/Index"] }
```

---

## 7. 权限与平台配置

### `entry/src/main/module.json5` 补 `requestPermissions`

| Permission | 等级 | 用途 |
| --- | --- | --- |
| `ohos.permission.INTERNET` | system_grant | socket，不加 libssh2 `connect()` 直接 EACCES |
| `ohos.permission.GET_NETWORK_INFO` | system_grant | 网络切换检测 → 触发重连 |
| `ohos.permission.KEEP_BACKGROUND_RUNNING` | system_grant | 仅 SFTP 传输期间用 |
| `ohos.permission.PUBLISH_NOTIFICATION` | system_grant | 后台任务必需的常驻通知 |

**不申请** 定位 / 联系人 / 存储 / 麦克风 / 相机——会被华为审核驳。

M6 实际落库（module.json5 `requestPermissions`）：`INTERNET` + `GET_NETWORK_INFO` 两条；后两条 M7 随 SFTP/后台任务再加。

### 混淆规则 `entry/obfuscation-rules.txt`

release 的 `obfuscation.ruleOptions.enable` **已翻到 `true`**（M1 起）。**`-keep-property-name` 才是 NAPI 真正需要的**——`nativeSsh.pingNative` 是 property access，property-obfuscation 会改写访问名导致 `is not a function`。`-keep-global-name` 保留作双保险。

M6 后实际内容（与 `entry/obfuscation-rules.txt` 一致，截录）：

```
-keep-property-name
  pingNative tcpEcho
  sshConnect sshAuthPassword sshExec
  sshOpenShell sshChannelWrite sshResizePty sshChannelClose sshDisconnect
  sshAuthPublicKey sshSubmitSignature
  addEventListener removeEventListener
  # DTO 字段名（native ↔ JS 按 string key 互访）
  session hostKey type sha256Base64 raw
  output exitCode channelId sessionId kind data errorCode message
  # M6-4 签名桥事件/参数字段 + Credential 公钥字段 + KeyStore 身份字段
  requestId algo signature publicKeyOpenSsh signer userIdentity
  # M6 Navigation 路由名（pushPathByName / pageMap 字符串解析，双保险）
  HostList EditHost TerminalTabs KeyManager Settings About

-keep-global-name
  pingNative tcpEcho
  sshConnect sshAuthPassword sshExec
  sshOpenShell sshChannelWrite sshResizePty sshChannelClose sshDisconnect
  sshAuthPublicKey sshSubmitSignature
  addEventListener removeEventListener
```

M6 已加：`sshAuthPublicKey` `sshSubmitSignature`（两名单都进）、签名桥字段（`requestId algo signature publicKeyOpenSsh signer userIdentity`）、NavDestination 路由名（`HostList EditHost TerminalTabs KeyManager Settings About`）。M7 加 SFTP / 转发方法名。

**每次改 NAPI 签名后必须 smoke 一次 release HAP**——否则 release 包会神秘崩。M3 起的实践：`hvigorw clean` + `--no-incremental` 跑一次 release，验通过再合。

---

## 8. 错误折射

`core/errors/AppError.ets`：

```
class AppError extends Error {
  code: ErrorCode                  // NET_*, SSH_*, AUTH_*, SFTP_*, STORE_*
  origin: 'libssh2'|'socket'|'asset'|'huks'|'app'
  cause?: unknown
  retryable: boolean
}
```

libssh2 `LIBSSH2_ERROR_*` 在 `core/napi/NativeSsh.ets` 查表翻译；Asset/HUKS 在 `storage/` 层包装；socket errno 从 native event 上来在 TS 折射。**UI 只见 AppError**。

---

## 9. 测试

| 测试树 | 覆盖（✅=已有，其他视里程碑加） |
| --- | --- |
| `entry/src/test/`（本地） | `VtParser` 一致性语料（xterm fixtures，放 `entry/src/test/resources/vt-fixtures/`）[M5]、`SessionStateMachine` 转换 [M6]、`KeyMap` 不同 DECCKM 模式 [M5]、DTO 序列化 [M6]、`Bytes`/`Result` [按需] |
| `entry/src/ohosTest/`（设备） | ✅ `HuksProbe.test.ets`（M2 期落地，4 用例验 Ed25519/RSA-3072 PSS-SHA256 生成-签名-导出）；`EntryAbility` 启动 + Navigation 推栈 [M6]、`CredentialVault` 真 Asset 往返 [M6]、`HostRepository` 真 preferences [M6]、connect→auth→openShell→write→assert 集成场景 [M7] |

**Mock SSH**：当前用真实云 sshd（用户自有），M3 起用，凭据手输不入库。CI 阶段（M7+）再补容器化 OpenSSH，配置进 `entry/src/mock/mock-config.json5`。

**Mock NAPI**：`core/napi/NativeSsh.mock.ets` 与 `.d.ts` 同构，hypium 测试里 `hamock.mockImport` 替换；**全仓只有 `core/napi/NativeSsh.ets` 一处 import .so**，是这条 mock 路径成立的前提（当前已满足）。

---

## 10. 落地里程碑

| # | 目标 | 估时 | 可验证标准 |
| --- | --- | --- | --- |
| ~~M1~~ | **✅ 完成（2026-05-25）** — `cpp/CMakeLists.txt`（含 `CMAKE_CXX_STANDARD 17`）、`napi/module_init.cpp`（`pingNative`）、`types/libsshnapi/{Index.d.ts, oh-package.json5}`、`ets/core/napi/NativeSsh.ets`、`pages/Index.ets` 按钮全部就位；`build-profile.json5` 接好 `externalNativeOptions`（arm64-v8a only）+ release 段 `obfuscation.enable = true`；`obfuscation-rules.txt` 加 `-keep-property-name pingNative`。debug + release HAP 真机均返回 `pong:hi`。 |
| ~~M2~~ | **✅ 完成（2026-05-25）** — `cpp/platform/SocketPosix.{h,cpp}`（getaddrinfo + connect + send + shutdown(SHUT_WR) + poll/recv，10s 读超时）；`module_init.cpp` 加 `tcpEcho` Promise 方法；`module.json5` 加 `INTERNET` 权限；UI 双按钮验证。debug + release HAP 真机连 `tcpbin.com:4242` 收到回包。**关键：定下了 Promise async-NAPI 范式**（`napi_async_work` + heap Context + Execute/Complete + `napi_create_promise` / `resolve_deferred` / `reject_deferred`），M3 的 connect/auth/exec/disconnect 全部复用这套模板；M4 的 per-session `std::thread` + TSFN 是叠在这上面给长生命周期 Session 用，不替代它。 |
| ~~M3~~ | **✅ 完成（2026-05-25）** — mbedtls 3.6.2 + libssh2 1.11.1 整目录 vendor 进 `cpp/thirdparty/`（去 .git，46 MB）；`CMakeLists.txt` 用 `add_subdirectory` 一次性整合两库，cache 变量把 libssh2 的 `FindMbedTLS` 短路到 in-tree 静态 target；`core/SshSession.{h,cpp}` 包装 connect/getHostKey/authPassword/exec/disconnect（blocking 模式，stderr 合并入 stdout）；`napi/ssh_bindings.cpp` 实现 4 个 Promise NAPI（沿用 M2 范式 + `unordered_map<int, unique_ptr<Session>>` + mutex 句柄表）；`napi/module_init.cpp` 瘦身为分发，probe/ssh bindings 分文件；UI 加 host/port/user/password/cmd 输入。真机 debug + release 对真实云 sshd 跑 `uname -a` 出正确输出，含 host key 类型与 SHA256 指纹。**关键集成坑**：libssh2 1.11.1 的 `install(EXPORT libssh2-targets)` 在 add_subdirectory 模式下会要求 `mbedcrypto` 也在同一 export set，CMake configure 阶段直接 fail。处理：在 `add_subdirectory` 之前用 `function(install)\nendfunction()` 把 `install`/`export` 命令覆盖为 no-op——HAP 构建本来就不跑 `cmake --install`，install 规则全部用不上。 |
| ~~M4~~ | **✅ 完成（2026-05-25）** — `SshSession` 重写为持有 `std::thread` + libssh2 非阻塞模式 + `poll(socket + wakePipe)` 事件循环 + 命令队列；引入全局 TSFN 单例（`napi_tsfn_blocking`，队列 1024，反压上限）；`TsfnEvent` 统一承载 PromiseResolve/Reject 与 ChannelData/Eof/Closed；新增 `sshOpenShell / sshChannelWrite / sshResizePty / sshChannelClose / addEventListener / removeEventListener`，M3 的 connect/auth/exec/disconnect 全部改走 worker 模型；UI 加 Open Shell + 输入行 + Send + Disconnect 按钮，listener 把入站字节直接 append 到 Text。debug + release 真机：M3 的 Connect→exec 路径继续工作，Open Shell 后能实时回显 `ls`、`top` 输出（top 的 ANSI 序列显示为乱码——这是 M5 VT 解析器的工作）。 |
| M5 | VtParser + VtDispatcher + ScreenBuffer + Canvas 渲染 + KeyMap + IME 桥。xterm 语料库通过。 | 5–7 天 | mock 上跑 `vim` / `htop` 渲染与参考截图对得上 |
| M6 | HostRepository、CredentialVault、KeyStore、KnownHostsStore；HostList/EditHost/KeyManager 页；HUKS 签名公钥认证；TOFU 流程。 | 4–5 天 | 应用内生成 RSA → 装到 mock → 仅用 key 登录成功 |
| M7 | TerminalTabs 多会话、SFTP 浏览与上传下载、本地/远程端口转发、LifecycleBridge、SFTP 期间后台任务与通知。 | 5–7 天 | 同时 3 会话（tail + SFTP 上传 + 闲置），切后台 2 分钟无掉线 |

---

## 11. 风险与"先验证"动作

| 风险 | 先验证 |
| --- | --- |
| ~~libssh2 + mbedtls 在 HarmonyOS NDK 上的可移植性（与 Android NDK 不完全等价）~~ | **✅ 已验证（2026-05-25）** — spike 在 `D:\VS_project\harmony\spike-libssh2\`，用 NDK API 23（OHOS clang 15.0.4）零 patch 编出 mbedtls 3.6.2 + libssh2 1.11.1，链 smoke.elf 通过为 aarch64 OHOS ELF。落地要点：①vendor mbedtls 必须**同时带 `framework` 子模块**（CMake 主流程依赖，不是只 testing 用）；②`pthread_cancel`/`explicit_bzero`/`memset_s` 在 OHOS sysroot 缺失但 libssh2 走 fallback，无需处理；③静态 .a 合计约 2.5 MB（`libmbedcrypto 1.3M + libmbedtls 0.6M + libmbedx509 0.14M + libssh2 0.48M`），加 `-flto -ffunction-sections -Wl,--gc-sections` 后预计 `libsshnapi.so` < 1.5 MB；④可用 CMake 参数与脚本固化在 `spike-libssh2\build.ps1`，M3 直接搬到 `entry/src/main/cpp/CMakeLists.txt` |
| ~~HUKS 是否在目标机型上支持 Ed25519~~ | **✅ 已验证（2026-05-25）** — 通过 `entry/src/ohosTest/ets/test/HuksProbe.test.ets` 在真机 API 23 上跑通 4 条用例（324 ms 全 pass）：Ed25519 生成 + 签名（64 字节）+ 公钥导出全 OK；RSA-3072 + PSS-SHA256 生成 + 签名（384 字节）+ 公钥导出全 OK。结论：§5 不动，**Ed25519 仍作首选默认**，RSA-3072 作可选；M6 实现 `KeyStore.ets` 时无需 capability probe 兜底。注：RSA-3072 生成耗时 226 ms 显著慢于 Ed25519 的 23 ms，UI 应给生成进度提示。 |
| Asset Kit 跨端同步可能把密码漂走 | 每次写入强制 `SYNC_TYPE = NEVER`，加单测读回断言 |
| ~~Release 混淆吃掉 NAPI 方法名 / preferences key~~ | **✅ 已验证（2026-05-25）** — M1 release HAP（混淆开启，含 property + toplevel + filename + export 四项）安装到真机调 `nativeSsh.pingNative('hi')` 返回 `pong:hi`，链路通。落地要点：①**`-keep-property-name` 才是 NAPI 真正需要的**（不是 `-keep-global-name`）——ArkTS `nativeSsh.pingNative` 是 property access，property-obfuscation 会改写访问名导致 `is not a function`；②release 首次跑必须 `hvigorw clean` + `--no-incremental`，否则增量缓存会复用 debug 的 ArkTS 产物，假装编了 release 实际没跑混淆 pass（症状：CompileArkTS UP-TO-DATE、整个 build 几百 ms 异常快）；③后续每次新增 NAPI 方法都要把名字加进 §7 的 keep 表后再 release smoke 一次 |
| Canvas 60fps 在低端鸿蒙手机上压不住 | M5 在最便宜的 HarmonyOS Next 机型跑 `yes "$(seq 1 80)" \| head -n 5000` 看 Profiler，<30fps 就上行合并 + SGR 字形缓存 |
| IME composition 与 PTY 字节流冲突（搜狗/百度/小艺各家行为不同） | M4 在真机三家 IME 上做最小 echo 试验，不通就把方案从 `TextInput` 桥换成 `inputMethod` 直接订阅 |
| TSFN 大数据洪流下 OOM | M4 跑 100MB 随机流穿 shell，监 native 堆，调 `max_queue_size`、确认 `napi_queue_full` 反推到 socket 读阻塞而不是崩 |
| `DATA_TRANSFER` 后台通知是否过华为审核 | M7 前用 AppGallery sandbox 申请确认；驳了就改用前台进度页 + 用户感知拉起的方式 |

---

## 12. 关键文件清单

### 已落地（M1–M4）

| 路径 | 作用 |
| --- | --- |
| `entry/src/main/module.json5` | 已加 `requestPermissions: [INTERNET]`（M2） |
| `entry/build-profile.json5` | `externalNativeOptions` 接 cpp CMake、release 段 `obfuscation.enable=true`（M1） |
| `entry/obfuscation-rules.txt` | `-keep-property-name` / `-keep-global-name` 列出全部 NAPI 名 + DTO 字段（M1/M2/M3/M4） |
| `entry/src/main/cpp/CMakeLists.txt` | mbedtls + libssh2 整合构建、`CMAKE_CXX_STANDARD 17`、install/export no-op 覆盖 |
| `entry/src/main/cpp/napi/{module_init,probe_bindings,ssh_bindings}.cpp` + `bindings.h` | NAPI 分发与方法实现 |
| `entry/src/main/cpp/core/SshSession.{h,cpp}` | 含 worker thread、TSFN 单例、listener registry |
| `entry/src/main/cpp/platform/SocketPosix.{h,cpp}` | tcpEcho 用 |
| `entry/src/main/cpp/thirdparty/{libssh2,mbedtls}/` | vendored，46 MB |
| `entry/src/main/cpp/types/libsshnapi/{Index.d.ts, oh-package.json5}` | ArkTS 类型契约 + so 包名 |
| `entry/src/main/ets/core/napi/NativeSsh.ets` | 唯一 `import .so` 的 ArkTS 文件 |
| `entry/src/main/ets/pages/Index.ets` | 当前承载所有 demo UI（M5/M6 改造为 Navigation 宿主） |
| `entry/src/ohosTest/ets/test/HuksProbe.test.ets` | HUKS 算法可用性探针（M2 期落地） |
| `entry/src/main/resources/base/profile/main_pages.json` | 保持只登记 `pages/Index` |

### 仍待新建（M5+）

| 路径 | 里程碑 | 改/建 |
| --- | --- | --- |
| `entry/src/main/ets/core/terminal/{VtParser, VtDispatcher, ScreenBuffer, Cell, CharsetTable, UnicodeWidth, KeyMap}.ets` | M5 | **新** |
| `entry/src/main/ets/components/terminal/{TerminalView, TerminalCanvas, TerminalInputLayer, TerminalScrollBar, TerminalTheme}.ets` | M5 | **新** |
| `entry/src/main/ets/core/ssh/{SessionManager, Session, SessionStateMachine, ChannelStream, HostKeyVerifier, KeepAlive}.ets` | M6 | **新** |
| `entry/src/main/ets/storage/{HostRepository, CredentialVault, KeyStore, KnownHostsStore, PrefKeys}.ets` | M6 | **新** |
| `entry/src/main/ets/core/errors/{AppError, ErrorCode}.ets` | M5/M6 | **新** |
| `entry/src/main/ets/services/{LifecycleBridge, BackgroundKeepAlive, ThemeService}.ets` | M6/M7 | **新** |
| `entry/src/main/ets/views/{HostListPage, EditHostPage, TerminalTabsPage, SftpBrowserPage, KeyManagerPage, SettingsPage, AboutPage}.ets` | M6/M7 | **新** |
| `entry/src/main/ets/types/{Host, Credential, PortForwardRule, SessionEvents}.ets` | M6/M7 | **新** |
| `entry/src/main/ets/entryability/EntryAbility.ets` | M6 | 改：构造 `LifecycleBridge` |
| `entry/src/main/ets/pages/Index.ets` | M6 | 改：替成 `<Navigation>` 宿主，demo UI 拆到 views/ |
| `entry/src/main/cpp/napi/{sftp_bindings, forward_bindings}.cpp` | M7 | **新** |
| `entry/src/main/cpp/core/{SftpSession, Forwarder}.{h,cpp}` | M7 | **新** |
| `entry/src/main/ets/core/ssh/{SftpClient, PortForwarder}.ets` | M7 | **新** |
| `entry/obfuscation-rules.txt` | M6/M7 | 追加 `sshAuthPublicKey`、SFTP/forward 方法名、Navigation 路由名、Asset Kit 字段 |
| `entry/src/main/module.json5` | M7 | 追加 `GET_NETWORK_INFO`、`KEEP_BACKGROUND_RUNNING`、`PUBLISH_NOTIFICATION` |
| `entry/src/test/` | M5/M6 | 加 VtParser 一致性、SessionStateMachine、DTO 序列化 |
| `entry/src/ohosTest/` | M6/M7 | 加 CredentialVault/KeyStore 真机、Navigation 启动、connect-exec 集成 |
| `entry/src/mock/mock-config.json5` | M7（CI 化时） | 填测试 sshd 地址 |

---

## 13. 验证（端到端如何确认架构跑通）

1. **每个里程碑都必须出 release HAP**，不只是 debug——混淆问题越晚发现越贵。
2. **M3 后**：本地起一个 OpenSSH 容器，端口 22222，固定 key + 测试用户 `aiSSH/aiSSH`。`entry/src/mock/mock-config.json5` 写死该地址。
3. **集成场景脚本**（写成 `entry/src/ohosTest/ets/test/IntegrationFlow.test.ets`）：
   - 连接 mock → 期待 hostKey 事件 → 接受指纹 → password auth →  openShell（80×24, `xterm-256color`）→ write `echo aissh-ok\n` → 在 1s 内 assert 收到包含 `aissh-ok` 的数据事件 → channelClose → disconnect → SessionManager 中无残留。
4. **VT 一致性**：把 xterm 的 `vttest`/`esctest` 中相关用例转成 `entry/src/test/resources/vt-fixtures/*.bin` + 期望 ScreenBuffer 快照，本地单测全过。
5. **公钥流程真机验证**（M6）：app 内 `huks.generateKeyItem` 出 RSA-3072 → 导出公钥 OpenSSH 格式 → 手动复制到 mock 的 `authorized_keys` → app 内切到公钥认证再连，无密码登录成功。
6. **后台稳定性**（M7）：三会话场景压 2 分钟切前后台多次、Wi-Fi 关开一次，回到前台所有 session 仍 Ready 或自动 Reconnecting 后 Ready。
7. **release 混淆 smoke**：每次合到主干前，构 release HAP 跑集成脚本——任一 NAPI 调用挂 = 立刻补 `-keep-*`。
