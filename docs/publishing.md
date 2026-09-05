# 开源发布与同步流程

## 结论先行

| 仓库 | 位置 | 用途 | 能否推送 |
|---|---|---|---|
| 开发仓库 | `~/ai/AiSSH`（本仓库） | 日常开发、完整提交历史 | **禁止推送到任何远程** |
| 公开仓库 | `~/ai/AiSSH-public` → `https://github.com/Rayden-Lei/AiSSH` | 对外展示、作品集 | 只由 `tools/sync-public.sh` 推送 |

两个仓库之间只做**文件树同步**，永远不做 merge、rebase、cherry-pick。

## 为什么

2026-09-05 之前，`build-profile.json5` 里写着 DevEco 生成的调试签名口令和证书的本机绝对路径，`docs/verification-m6.md` 与 `docs/environment-macos-api26.md` 里写着真机序列号，这些内容都进了提交历史。公开发布时没有改写本仓库历史（保留完整记录，避免不可逆操作），而是从当时的 HEAD 用 `git archive` 导出干净文件树，另建单提交仓库推到 GitHub。

因此：本仓库的旧提交仍含这些内容，一旦推送就会泄露；公开仓库与本仓库没有共同祖先，合并历史会把旧提交带过去。

## 日常同步步骤

1. 在本仓库完成开发并提交，保证 `git status` 干净。
2. 运行同步脚本：

   ```bash
   tools/sync-public.sh "M7-1 SFTP 目录浏览"          # 只同步并在公开仓库提交
   tools/sync-public.sh "M7-1 SFTP 目录浏览" --push   # 同步、提交并推送
   ```

   脚本会：清空 `../AiSSH-public` 中除 `.git` 外的全部内容 → 展开本仓库 HEAD 的文件树 → 自检是否含签名口令或证书路径 → 提交 → 按需推送。
3. 公开仓库的 README、LICENSE 与本仓库是同一份文件，改动直接在本仓库改，随同步带过去。

## 写代码和文档时的约束

- `build-profile.json5` 的 `signingConfigs` 保持 `[]`，`products` 中不写 `signingConfig` 字段。本机签名在 DevEco Studio 的 Project Structure > Signing Configs 勾选自动生成，生成的内容不要提交。
- 文档、脚本、注释里不写真机序列号（用 `<设备序列号>`）、本机用户目录下的证书路径、账号口令。
- 新增第三方源码时确认许可证并在 `LICENSE` 末尾补充说明。

## 硬约束

- `.git/hooks/pre-push`：本仓库任何 push 都会被拒绝并提示走同步脚本。钩子不随仓库传播，换机器克隆本仓库后要重新安装（内容见下）。
- `tools/sync-public.sh` 在同步前检查本仓库工作区是否干净、目标目录是否存在、导出内容是否含敏感字段，任一不满足即中止。

pre-push 钩子内容：

```bash
#!/usr/bin/env bash
echo "禁止推送：本仓库历史含签名口令与设备序列号。公开发布请用 tools/sync-public.sh 同步到 AiSSH-public。" >&2
exit 1
```

## 恢复与回退

- 发布前的完整备份：`~/ai/AiSSH-backup-2026-09-05.bundle`，`git clone AiSSH-backup-2026-09-05.bundle 目录名` 即可恢复。
- 公开仓库出问题时可以整个删掉 `~/ai/AiSSH-public` 重建：`git init -b main`、展开 `git archive HEAD`、提交、添加远程 `git@github.com:Rayden-Lei/AiSSH.git` 后强推。公开仓库没有需要保留的独有历史。
