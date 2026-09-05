# AiSSH · 鸿蒙原生 SSH 终端

运行在 HarmonyOS Next 手机上的 SSH 终端客户端。ArkTS / ArkUI 原生开发，C++ 侧静态链接 libssh2 与 Mbed TLS 并通过 NAPI 桥接到 ArkTS，终端解析与渲染自研，不依赖任何 WebView 或第三方终端组件。

![HarmonyOS](https://img.shields.io/badge/HarmonyOS_Next-API_23-000000)
![ArkTS](https://img.shields.io/badge/ArkTS-ArkUI-1E88E5)
![C++17](https://img.shields.io/badge/C%2B%2B-17-00599C?logo=cplusplus&logoColor=white)
![libssh2](https://img.shields.io/badge/libssh2-1.11.1-555)
![mbedtls](https://img.shields.io/badge/Mbed_TLS-3.6.2-555)
![License](https://img.shields.io/badge/License-MIT-yellow)

**当前状态**：主机管理、指纹校验、密码与公钥认证、PTY 会话、终端渲染的完整链路已在真机（HUAWEI Pura 80）验证通过；SFTP 与端口转发尚未开始。

## 功能

- **主机管理**：新增、编辑、删除主机，多标签会话切换。
- **认证**：密码认证；公钥认证支持 Ed25519 与 RSA，私钥在系统密钥库 HUKS 中生成与签名，不可导出。
- **主机指纹校验**：首次连接记录指纹，指纹变更时红色阻断弹窗并要求二次确认。
- **终端模拟**：VT500 状态机解析，主屏与备用屏双缓冲（vim、htop、less 正常工作），ANSI 16 色，中日韩宽字符对齐。
- **安全存储**：主机元数据存 preferences，密码存 Asset Kit（不同步云端），私钥存 HUKS。
- **公钥导出**：导出 authorized_keys 单行格式与 ssh-keygen 风格的 SHA256 指纹。

## 架构

```
ArkUI 页面（views / components）
        │
core/ssh   SessionManager · SessionStateMachine · HostKeyVerifier
        │
core/napi  NativeSsh.ets  ←── 全仓唯一 import .so 的位置
        │  napi_async_work（一次性操作） / napi_threadsafe_function（流式数据）
cpp/core   SshSession：每会话一线程，poll(socket + wake pipe) 事件驱动
        │
libssh2 + Mbed TLS（源码 vendor，静态链接为单个 libsshnapi.so）

core/terminal  VtParser → VtDispatcher → ScreenBuffer → TerminalAtlas / TerminalCanvasRenderer
storage        HostRepository · CredentialVault · KeyStore(HUKS) · KnownHostsStore · OpenSshFormat
```

`core/ssh`、`core/terminal`、`storage` 三层不依赖 ArkUI，可以在宿主机脱离真机做单元测试。完整设计见 [docs/architecture.md](docs/architecture.md)。

## 技术要点

- **NAPI 双范式桥接**：一次性操作走 `napi_async_work`；SSH 数据流走 `napi_threadsafe_function`，阻塞入队加队列上限，JS 侧消费不及时会阻塞 worker 入队进而收缩 TCP 窗口，形成天然的反压。
- **事件驱动 SSH 内核**：每个会话独立线程持有 socket 与 `LIBSSH2_SESSION`，libssh2 跑非阻塞模式，worker 阻塞在 `poll(socket + wakePipe)` 上；出站命令入队后向 wake pipe 写一字节唤醒，按键到写入的延迟接近零。
- **私钥不出 TEE 的公钥认证**：libssh2 需要在认证过程中拿到签名，而 HUKS 私钥不可导出。采用两段式签名桥：先用拒签探针捕获待签名数据，经 TSFN 抛回 JS 侧调用 HUKS 签名，worker 在条件变量上等待，签名回传后带签名重试；签名算法从待签负载解析，按 RFC 8332 映射 rsa-sha2-256/512，拒绝 SHA-1 的 ssh-rsa。
- **VT500 解析与双屏缓冲**：按 Paul Williams 的 VT500 状态图实现字节级状态机，解析与渲染分离；`ScreenBuffer` 实现主备双缓冲、滚动区域、SGR 属性与 East Asian Width 宽度预计算。
- **字形图集渲染**：鸿蒙 Canvas 不识别 `registerFont` 注册的字体，改为用 `tools/bake_atlas.py` 离线把 Cascadia Mono 光栅化为等宽字形图集。初版运行时染色在真彩色主题下逐帧合成，真机整机卡顿；改为按 ANSI 16 色加默认前景色离线预染 34 张图集，运行时零合成，渲染后端可插拔。
- **OpenSSH 公钥格式编解码**：SPKI DER 到 SSH wire blob、authorized_keys、SHA256 指纹的转换是纯函数，18 条用例与真实 ssh-keygen 输出对齐。
- **发布混淆**：原生方法是属性访问，混淆规则必须 `-keep-property-name`，否则发布包运行时报 "is not a function"；路由设计为字符串解析、零反射。

## 目录结构

```
AiSSH/
├── AppScope/                      # 应用级配置
├── entry/
│   ├── src/main/ets/
│   │   ├── core/napi/             # NativeSsh：.so 的唯一入口
│   │   ├── core/ssh/              # 会话状态机、会话管理、指纹校验
│   │   ├── core/terminal/         # VT 解析、屏幕缓冲、宽度表
│   │   ├── core/errors/           # 统一错误
│   │   ├── storage/               # 主机、凭据、密钥、known_hosts、OpenSSH 格式
│   │   ├── views/                 # 主机列表、编辑、密钥管理、终端多标签、设置
│   │   └── components/terminal/   # 图集、渲染器、输入层
│   ├── src/main/cpp/
│   │   ├── napi/                  # NAPI 绑定
│   │   ├── core/                  # SshSession 事件驱动内核
│   │   ├── platform/              # 平台适配
│   │   └── thirdparty/            # libssh2、Mbed TLS 源码
│   ├── src/main/resources/rawfile/atlas/   # 预染字形图集
│   ├── src/test/                  # 宿主机单元测试
│   └── src/ohosTest/              # 真机插桩测试
├── tools/bake_atlas.py            # 字形图集烘焙脚本
└── docs/                          # 架构、验证清单、环境迁移记录
```

## 构建与运行

1. 安装 DevEco Studio（HarmonyOS Next SDK，API 23 及以上；本项目在 DevEco Studio 26 / API 26 环境下验证，兼容性结论见 [docs/environment-macos-api26.md](docs/environment-macos-api26.md)）。
2. 用 DevEco Studio 打开项目，在 **File > Project Structure > Signing Configs** 勾选 **Automatically generate signature**。仓库不包含任何签名配置。
3. 构建 `entry` 模块并安装到真机，仅支持 `arm64-v8a`。
4. 跨操作系统迁移项目后，先删除 `entry/.cxx` 再构建。

字形图集需要重新生成时：

```bash
cd tools
uv venv .venv-atlas && uv pip install --python .venv-atlas/bin/python pillow
.venv-atlas/bin/python bake_atlas.py
```

## 测试

- 宿主机单元测试（`entry/src/test/`）：会话状态机 20 条、OpenSSH 公钥格式 18 条，不依赖设备。
- 真机插桩测试（`entry/src/ohosTest/`）：HUKS 密钥生成、签名、导出探针与启动测试。
- 端到端验证步骤与预期输出见 [docs/verification-m6.md](docs/verification-m6.md)。

新增测试文件后需要在对应目录的 `List.test.ets` 中注册，测试不会被自动发现。

## 文档

| 文档 | 内容 |
|---|---|
| [docs/architecture.md](docs/architecture.md) | 目录划分、NAPI 接口契约、线程模型、渲染策略、存储分配、权限、里程碑、风险 |
| [docs/verification-m6.md](docs/verification-m6.md) | 可直接执行的验证命令清单与预期输出 |
| [docs/environment-macos-api26.md](docs/environment-macos-api26.md) | macOS + API 26 环境迁移记录与踩坑 |

## 路线

- [x] NAPI 打通、Socket 与 Promise 异步范式
- [x] libssh2 与 Mbed TLS 集成、事件驱动 SSH 内核
- [x] VT 解析与终端渲染
- [x] 持久化、公钥认证、Navigation 路由
- [ ] SFTP 文件传输
- [ ] 端口转发
- [ ] 多会话并发压测

## License

[MIT](LICENSE)。`entry/src/main/cpp/thirdparty` 下的 libssh2 与 Mbed TLS 分别遵循 BSD-3-Clause 与 Apache-2.0；字形图集由 Cascadia Mono 字体烘焙生成，该字体遵循 SIL Open Font License 1.1。
