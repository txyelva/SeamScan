#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  cat <<'HELP'
用法
  scripts/eval-ai-restore.sh [--baseline 路径]
  scripts/eval-ai-restore.sh --negative-control
  scripts/eval-ai-restore.sh --live --providers 路径 [--baseline 路径]

默认使用本机 Mock，真实 AI 请求为零。
--negative-control 仅对中文书页注入一次坏响应，预期返回 1，另存反证报告。
--live 须同时提供供应商配置；测试图片和 OCR 会发送给配置中的供应商。
SCANSEW_EVAL_BUILD_ROOT 用于指定已获准的构建卷目录（CI 也可设置）。
HELP
}

live=0
negative=0
providers=''
baseline=''
while [[ $# -gt 0 ]]; do
  case "$1" in
    --help|-h) usage; exit 0 ;;
    --live) [[ "$live" == 0 ]] || { usage >&2; exit 2; }; live=1; shift ;;
    --negative-control) [[ "$negative" == 0 ]] || { usage >&2; exit 2; }; negative=1; shift ;;
    --providers|--baseline)
      [[ $# -ge 2 && -n "$2" && "$2" != --* && -r "$2" && -f "$2" ]] ||
        { printf '评测参数 %s 需要可读文件。\n' "$1" >&2; exit 2; }
      if [[ "$1" == --providers && -z "$providers" ]]; then
        providers="$2"
      elif [[ "$1" == --baseline && -z "$baseline" ]]; then
        baseline="$2"
      else
        usage >&2
        exit 2
      fi
      shift 2
      ;;
    *) printf '未知评测参数 %s\n' "$1" >&2; exit 2 ;;
  esac
done

if [[ ( "$live" == 0 && -n "$providers" ) || ( "$live" == 1 && -z "$providers" ) ||
      ( "$negative" == 1 && ( "$live" == 1 || -n "$baseline" ) ) ]]; then
  usage >&2
  exit 2
fi
if [[ "$(uname -s)" != Darwin ]]; then
  printf 'PDF 门禁需要 macOS WebKit / PDFKit。\n' >&2
  exit 2
fi

build_root="${SCANSEW_EVAL_BUILD_ROOT:-$PWD/build}"
if [[ -z "${SCANSEW_EVAL_BUILD_ROOT:-}" ]]; then mkdir -p "$build_root"; fi
if [[ ! -d "$build_root" || ! -w "$build_root" ]]; then
  printf '指定构建目录不可用：%s\n' "$build_root" >&2
  exit 2
fi

scratch="$(mktemp -d "$build_root/ScanSew-AIRestoreEval.XXXXXXXX")"
cleanup() {
  # Only delete this invocation's mktemp directory.
  /usr/bin/find "$scratch" -depth -delete
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

report_dir="$PWD/build/verification/ai-eval"
revision="$(git rev-parse --short=12 HEAD)"
if ! git diff --quiet HEAD; then revision="$revision-dirty"; fi
args=(--work "$scratch/work" --revision "$revision")
if [[ "$live" == 1 ]]; then
  args+=(--live --providers "$providers")
  report_dir="$report_dir/live"
elif [[ "$negative" == 1 ]]; then
  args+=(--negative-control)
  report_dir="$report_dir/counterexample"
fi
if [[ -n "$baseline" ]]; then args+=(--baseline "$baseline"); fi
mkdir -p "$scratch/work"
unset SCANSEW_AI_ACCEPTANCE
swift run --configuration debug --package-path Packages/ScanSewKit --scratch-path "$scratch/.build" \
  --jobs 2 AIRestoreEval "${args[@]}" --reports "$report_dir"
