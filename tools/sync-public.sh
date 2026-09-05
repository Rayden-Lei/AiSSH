#!/usr/bin/env bash
# 把开发仓库 HEAD 的干净文件树同步到公开仓库 AiSSH-public 并提交（可选推送）。
# 开发仓库历史含签名口令与设备序列号，只能走文件树同步，禁止推送开发仓库或合并两边历史。
# 用法：tools/sync-public.sh "提交说明" [--push]
set -euo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd)"
DST="${AISSH_PUBLIC_DIR:-$SRC/../AiSSH-public}"
MSG="${1:-}"

if [ -z "$MSG" ]; then
  echo "用法: tools/sync-public.sh \"提交说明\" [--push]" >&2
  exit 2
fi
if [ ! -d "$DST/.git" ]; then
  echo "公开仓库不存在: $DST（见 docs/publishing.md 的恢复步骤）" >&2
  exit 1
fi
# 工作区不干净时 archive 出来的是 HEAD 而不是你眼前的代码，容易同步错版本
if [ -n "$(git -C "$SRC" status --porcelain)" ]; then
  echo "开发仓库有未提交改动，先提交再同步" >&2
  exit 1
fi

# 清空目标目录（保留 .git），再展开 HEAD 文件树，保证删除的文件也被同步
find "$DST" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
git -C "$SRC" archive HEAD | tar -x -C "$DST"

# 敏感内容自检：签名口令的真实赋值（字段名后跟冒号与引号，避免匹配到本脚本自身）、本机证书路径
SENSITIVE_PATTERN="(storePassword|keyPassword)[[:space:]]*:[[:space:]]*['\"]|/Users/[A-Za-z0-9_-]+/\.ohos/"
if grep -rIlE "$SENSITIVE_PATTERN" "$DST" --exclude-dir=.git >/dev/null 2>&1; then
  echo "检测到疑似签名口令或证书路径，已中止；请先清理开发仓库再同步" >&2
  grep -rIlE "$SENSITIVE_PATTERN" "$DST" --exclude-dir=.git >&2
  exit 1
fi

git -C "$DST" add -A
if git -C "$DST" diff --cached --quiet; then
  echo "公开仓库没有变化，无需提交"
  exit 0
fi
git -C "$DST" commit -q -m "$MSG"
git -C "$DST" log --oneline -1

if [ "${2:-}" = "--push" ]; then
  git -C "$DST" push origin main
else
  echo "未推送。确认无误后执行: git -C \"$DST\" push origin main"
fi
