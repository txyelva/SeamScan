#!/usr/bin/env bash
# 生成 ScanSew.xcodeproj。新增/删除源码文件、修改 project.yml 后运行。
set -euo pipefail
cd "$(dirname "$0")/.."
command -v xcodegen >/dev/null || { echo "缺少 xcodegen：brew install xcodegen"; exit 1; }
xcodegen generate --quiet
echo "已生成 ScanSew.xcodeproj"
