#!/usr/bin/env bash
# 一键验证：跨端依赖、核心包单元测试、iOS 模拟器与 Mac 原生编译。
# 每次提交前、每张任务卡完成后都要跑通。
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p build

echo "▶ 1/6 跨端源码禁止导入 UIKit / AppKit"
for module in CaptureKit SharedKit StitchKit ScanKit LibraryKit MarkupKit ScanSewAppCore; do
  source_dir="Packages/ScanSewKit/Sources/$module"
  status=0
  grep -rEn --include='*.swift' '^[[:blank:]]*(@[^[:blank:]]+[[:blank:]]+|public[[:blank:]]+|package[[:blank:]]+|internal[[:blank:]]+|fileprivate[[:blank:]]+|private[[:blank:]]+)*import[[:blank:]]+((typealias|struct|class|enum|protocol|let|var|func)[[:blank:]]+)?(UIKit|AppKit)([^[:alnum:]_]|$)' "$source_dir" || status=$?
  case "$status" in
    0) echo "✘ $module 导入了平台 UI 框架"; exit 1 ;;
    1) ;;
    *) echo "✘ 无法检查 $source_dir"; exit "$status" ;;
  esac
done

echo "▶ 2/6 ScanSewKit 单元测试"
KIT_LOG=build/swift-test.log
if ! swift test --package-path Packages/ScanSewKit --scratch-path build/.build --no-parallel >"$KIT_LOG" 2>&1; then
  grep -E "✘|error:" "$KIT_LOG" || true
  echo "✘ 单元测试失败，完整日志：$KIT_LOG"; exit 1
fi
grep -E "✔ Suite|✔ Test run|➜|Test Suite .* passed" "$KIT_LOG" || true

echo "▶ 3/6 超长图内存测试（单独进程，避免其他测试干扰测量）"
MEMORY_LOG=build/swift-memory-test.log
if ! SCANSEW_MEMORY_TEST=1 swift test --package-path Packages/ScanSewKit --scratch-path build/.build --filter "MappedFileRendererTests/memoryPeak" >"$MEMORY_LOG" 2>&1; then
  grep -E "✘|error:" "$MEMORY_LOG" || true
  echo "✘ 内存测试失败，完整日志：$MEMORY_LOG"; exit 1
fi
grep -F "[memory]" "$MEMORY_LOG" || true
RAIL_MEMORY_LOG=build/swift-memory-rail-test.log
if ! SCANSEW_MEMORY_TEST=1 swift test --package-path Packages/ScanSewKit --scratch-path build/.build --filter "SideRailMemoryTests" >"$RAIL_MEMORY_LOG" 2>&1; then
  grep -E "✘|error:" "$RAIL_MEMORY_LOG" || true
  echo "✘ 单份侧栏内存测试失败，完整日志：$RAIL_MEMORY_LOG"; exit 1
fi
grep -F "[memory]" "$RAIL_MEMORY_LOG" || true

echo "▶ 4/6 编译 App（iOS 模拟器，不签名）"
scripts/gen.sh >/dev/null
LOG=build/xcodebuild.log
if ! xcodebuild build \
  -project ScanSew.xcodeproj -scheme ScanSew \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO >"$LOG" 2>&1; then
  grep -E "error:" "$LOG" | head -20
  echo "✘ App 编译失败，完整日志：$LOG"; exit 1
fi
grep -E "warning:" "$LOG" | grep -v appintentsmetadataprocessor | sort -u | head -20 || true
MAC_LOG=build/xcodebuild-mac.log
MAC_BUILD_ARGS=(
  -project ScanSew.xcodeproj -scheme ScanSewMac
  -destination 'platform=macOS' -derivedDataPath build/DerivedData
)
MAC_SIGNING_LABEL="不签名"
case "${SCANSEW_MAC_SIGNING:-unsigned}" in
  unsigned)
    MAC_BUILD_ARGS+=(CODE_SIGNING_ALLOWED=NO)
    ;;
  automatic)
    MAC_SIGNING_LABEL="自动签名"
    ;;
  *) echo "✘ SCANSEW_MAC_SIGNING 仅支持 unsigned 或 automatic"; exit 1 ;;
esac

echo "▶ 5/6 编译 ScanSewMac（${MAC_SIGNING_LABEL}）"
if ! xcodebuild "${MAC_BUILD_ARGS[@]}" build >"$MAC_LOG" 2>&1; then
  grep -E "error:" "$MAC_LOG" | head -20 || true
  echo "✘ Mac 编译失败，完整日志：$MAC_LOG"; exit 1
fi
echo "▶ 6/6 编译 ScanSewMac Direct（不签名）"
if ! xcodebuild "${MAC_BUILD_ARGS[@]}" -configuration Direct CODE_SIGNING_ALLOWED=NO build >build/xcodebuild-mac-direct.log 2>&1; then
  grep -E "error:" build/xcodebuild-mac-direct.log | head -20 || true
  exit 1
fi
echo "✔ 全部通过"
