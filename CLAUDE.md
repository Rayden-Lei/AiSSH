# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## 项目目标

AiSSH 是一款运行在华为手机（HarmonyOS Next）上的移动端 SSH 命令行客户端，使用 ArkTS / ArkUI 在 Stage 模型下原生开发。**实施进度见 `docs/architecture.md` §0/§10：M1–M4（NAPI + libssh2/mbedtls SSH 内核）已完成并真机验证，M5（VT 解析 + Canvas 终端渲染）代码已落地且真机渲染验证通过；M6/M7（持久化、公钥认证、SFTP、端口转发）待开发。** `pages/Index.ets` 目前是调试宿主（连接表单 + 按钮组 + 全屏终端），M6 起改造为 Navigation 宿主。环境迁移记录见 `docs/environment-macos-api26.md`。

## 开源发布与同步（必读）

- 本仓库（`~/ai/AiSSH`）的提交历史里含有签名口令与真机序列号，**禁止给本仓库添加任何远程或推送**。本地已安装 `.git/hooks/pre-push` 硬拦截，不要删除或绕过。
- 对外公开的仓库是 `https://github.com/Rayden-Lei/AiSSH`，对应本地目录 `../AiSSH-public`，只包含干净的文件树，没有本仓库的历史。
- 同步方式只有一种：本仓库提交后运行 `tools/sync-public.sh "提交说明" [--push]`，脚本用 `git archive HEAD` 覆盖公开仓库的文件树再提交。**不要**在两个仓库之间 merge、rebase、cherry-pick。
- `build-profile.json5` 的 `signingConfigs` 保持为空，本机签名由 DevEco 自动生成；文档里不写真机序列号和证书路径，一律用占位符。
- 完整流程、原因与恢复方式见 `docs/publishing.md`。

## 平台与工具链

- **HarmonyOS Next，API 23**：`build-profile.json5` 中 `compatibleSdkVersion` 与 `targetSdkVersion` 均为 `6.1.0(23)`。引入新 API 前如需更高 SDK，必须同步上调这两个字段；不要使用仅 OpenHarmony 提供的 API —— `runtimeOS` 为 `HarmonyOS`。
- **Stage 模型**，单一 `entry` HAP 模块，设备类型仅 `phone`（`entry/src/main/module.json5`）。
- **包名**：`com.aiSSH.app`（`AppScope/app.json5`）。
- **构建系统**：`hvigor`，由根目录及 `entry/` 下的 `hvigorfile.ts` 配置。仓库未提交 `hvigorw` 包装脚本，构建可通过 **DevEco Studio**、本地 `hvigor`/`ohpm` CLI 或 `devecocli`（DevEco CLI，`npm i -g @deveco/deveco-cli`）触发。请勿臆造 npm / gradle 构建命令——npm 只用于装 devecocli 这一个工具，项目依赖走 ohpm。开发环境为 macOS + DevEco Studio 26（SDK API 26），本项目 target 仍为 API 23，兼容性结论与陷阱见 `docs/environment-macos-api26.md`（跨 OS 迁移后必须删 `entry/.cxx` 再构建）。
- **包管理**：`ohpm`，配合 `oh-package.json5` 与 `oh-package-lock.json5`。依赖落地在 `oh_modules/`（已 gitignore，本地看到的是安装后的缓存）。
- `local.properties` 由 DevEco Studio 自动生成，不要手动修改。

## 测试

两套互相独立的测试目录，均基于 `@ohos/hypium`（同时也已安装 `@ohos/hamock`）：

- `entry/src/test/` —— **本地单元测试**（在宿主机执行，不依赖设备）。入口链：`List.test.ets` → `LocalUnit.test.ets`。
- `entry/src/ohosTest/` —— **设备/模拟器上运行的插桩测试**，作为独立的 `entry_test` feature 模块发布。入口链：`ets/test/List.test.ets` → `Ability.test.ets`。

新增测试文件后必须在对应的 `List.test.ets` 聚合入口中注册，测试**不会被自动发现**。

## 代码风格与构建约束

- 全部 UI 与业务逻辑使用 `.ets`（ArkTS）。`code-linter.json5` 仅校验 `**/*.ets`，并忽略 `ohosTest`、`test`、`mock`、`oh_modules`、`build`、`.preview`。
- `code-linter.json5` 启用了严格的**加密安全规则**（`@security/no-unsafe-aes`、`-hash`、`-rsa-*`、`-3des` 等均为 `error`）。后续实现 SSH 层时，所有密钥/密码学选择都必须走能通过这些规则的 API，**不要禁用规则**绕过。
- 应用级开启了 `strictMode.caseSensitiveCheck` 与 `useNormalizedOHMUrl`，`import` 路径必须与实际文件名大小写完全一致。
- **Release 构建混淆非常激进**（`entry/obfuscation-rules.txt`）：属性名、顶层名、文件名、导出名全部混淆。任何通过反射或字符串引用的内容（动态页面路由、原生回调、序列化字段等）必须在 `-keep-*` 中保留，否则 release 包会运行时报错。

## 架构现状（脚手架）

- `EntryAbility`（`entry/src/main/ets/entryability/EntryAbility.ets`）是唯一的 `UIAbility`，在 `onWindowStageCreate` 中加载 `pages/Index`，并通过 `setColorMode(COLOR_MODE_NOT_SET)` 跟随系统主题。
- `EntryBackupAbility` 是 `BackupExtensionAbility` 的占位实现，当前 `onBackup` / `onRestore` 均为空操作。
- 页面路由在 `entry/src/main/resources/base/profile/main_pages.json` 中声明，目前只注册了 `pages/Index`。
- 日志使用 `hilog`，脚手架统一用 `DOMAIN = 0x0000` 和标签 `'testTag'`。**新增功能时务必换成有意义的 domain / tag**，不要继续沿用占位值。

## 在脚手架上扩展 SSH 时需要注意

以下事项从当前代码看不出来，但实现 SSH 时一定会遇到：

- **网络权限尚未声明**：`entry/src/main/module.json5` 中没有任何 `requestPermissions`。开始 socket 工作前需要补 `ohos.permission.INTERNET`（必要时还需 `GET_NETWORK_INFO`）。
- HarmonyOS 没有内置 SSH 客户端。需要在两条路径里二选一：从 OHPM 引入合适的 `@ohos/...` HAR；或在 `entry/src/main/cpp/` 下通过 NAPI 接入原生 C/C++ 库（该目录目前不存在，新增意味着要同时改 `build-profile.json5` 和模块配置）。
- 持久化的主机、密钥应放进用户首选项 / 密钥库 Kit，**不要**写到 `rawfile` 之类的明文资源中。
