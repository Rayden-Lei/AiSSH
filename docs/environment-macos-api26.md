# macOS + DevEco Studio 26 (API 26) 环境迁移与验证记录

> 2026-08-30 实测。项目原在 Windows（D:/VS_project/harmony/AiSSH）用 API 23 SDK 开发，
> 迁移到 macOS 后本地仅有 DevEco Studio 26.0.0 + HarmonyOS SDK 26.0.0（apiVersion 26）。
> 本文档记录"API 26 环境能否继续开发这个 API 23 项目"的完整验证结论与过程中的坑。

## 结论

**API 26 环境完全可用，全链路真机验证通过**（HUAWEI Pura 80）。

## 为什么能用：版本字段约束

HarmonyOS 三个版本字段的关系是 compatibleSdkVersion <= targetSdkVersion <= compileSdkVersion：

| 字段 | 值 | 说明 |
|---|---|---|
| compileSdkVersion | 26（本机 DevEco 自带，未显式写） | 默认等于 DevEco Studio 自带 SDK |
| targetSdkVersion | 6.1.0(23) | 运行时按 API 23 行为隔离 |
| compatibleSdkVersion | 6.1.0(23) | 最低安装版本不变 |

23 <= 23 <= 26 满足约束，**无需下载 API 23 SDK**。UX 类 API 变更受 targetSdkVersion
行为隔离，target=23 时不会对 app 生效。

- DevEco 26 内置 hvigor 6.26.4，兼容项目 modelVersion: 6.1.0。
- API 26 NDK 的 clang 仍是 15.0.4（与 API 23 相同版本号，host 换成 mac arm64），
  --target=aarch64-linux-ohos 交叉编译，产物 ELF。**本机无需安装 gcc/Xcode CLT**。

## 验证链

1. **API 兼容性静态扫描**

   devecocli check compat --source-version "HarmonyOS_6.1.0(23)_Release" --target-version "HarmonyOS_26.0.0(26)_Release"

   77 条记录全部为提示性/UX 视觉类（ArkUI Stage 模型约束 60 条、文本样式/触摸热区/
   沉浸式材质 17 条），**无 API 移除或签名破坏**。涉及 Index.ets / TerminalInputLayer.ets /
   TerminalView.ets / TerminalCanvas.ets。

2. **签名重建**（替换 Windows 路径的旧配置）

   devecocli auth login          # 华为账号浏览器授权
   devecocli signature generate  # 生成 p12/cer/csr/p7b 到 ~/.ohos/config/，写回 build-profile.json5

3. **干净全量构建**
   - 先删 entry/.cxx 与 entry/build（原因见下节陷阱）
   - devecocli build：146 个 .o 全量重编（mbedtls 113 + libssh2 26 + sshnapi 5），
     M 系芯片 33 并行约 4 秒；libsshnapi.so 4.3MB / strip 后 1.4MB（符合架构文档 <1.5MB 预估）
   - 产物：entry/build/default/outputs/default/entry-default-signed.hap（4.1MB）

4. **真机部署与运行验证**（Pura 80，用户操作全部通过）

   devecocli run --device <设备序列号> --module entry

   - Ping → pong:hi
   - TCP Echo → 回包正常
   - SSH Connect → exec（真实云 sshd）→ 正确输出 + host key 指纹
   - Open Shell 全屏终端
   - 终端内 ls / top 渲染正常，ANSI 颜色与 CJK 对齐无乱码

   —— **M1–M5 终端渲染层在 API 26 真机上工作正常**。

## 关键陷阱：跨平台迁移必须删 entry/.cxx

从 Windows 整体拷来的项目，entry/.cxx 里带着 Windows 时代的 CMake configure 产物
（CMakeCache.txt 记录 D:/Software/.../ninja.exe）与全部旧 .o。不清掉时构建会
**假装成功**：ninja 判定源码未变 → 只重放链接步骤（2 秒"完成"），so 实际由旧 .o 拼出。

- 判定方法：看 entry/.cxx/**/CMakeCache.txt 的 CMAKE_MAKE_PROGRAM 是否本机路径；
  抽查 .o 文件时间戳是否为构建当天。
- 修复：rm -rf entry/.cxx entry/build 后全量重编。
- 这是架构文档"release 必须 clean + no-incremental"惯例的又一实证；**跨 OS 迁移时为强制步骤**。

## 工具链备忘（DevEco CLI）

- 安装：npm install -g @deveco/deveco-cli@latest（当前 1.3.1；node>=22）。
  它封装本机 DevEco Studio 工具链（ohpm/hvigor/hdc/hilog），**不独立携带 SDK**。
- npm 11 默认拦截其 postinstall（仅后台预下载 devecocli docs 所需本地文档，
  不影响 build/run/check/signature 核心功能）。
- 常用命令：

  devecocli build [--build-mode release] [--modules entry]
  devecocli run --device <serial> --module entry
  devecocli device list
  devecocli check compat --source-version ... --target-version ...
  devecocli check lint
  devecocli signature generate
  devecocli auth login / status
  devecocli log          # 设备日志
  devecocli docs search <关键词>

## 遗留事项

- 3 条 registerFont deprecated WARN（EntryAbility.ets:15,16、TerminalView.ets:46,47），
  API 26 的提示，M5 收尾时替换为新 API。
- 混淆链路（release + obfuscation）尚未在 macOS 环境跑过 smoke——按架构文档惯例，
  合入主干前需 devecocli build --build-mode release 真机回归一次。
