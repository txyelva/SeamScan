#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
probe="$1"
output="$2"
shift 2
case "$probe" in
  ExportProbe|FilterProbe|RawColorProbe) ;;
  *) printf 'Unknown probe %s\n' "$probe" >&2; exit 2 ;;
esac
source_root=Packages/ScanSewKit/Sources
{
  for file in "$source_root"/SharedKit/{ImageFormat,ImageIO+Helpers}.swift "$source_root"/ScanKit/*.swift; do
    sed '/^import SharedKit$/d' "$file"
    printf '\n'
  done
  cat "Tools/BookTextCorners/$probe.swift"
} >"$output/$probe-combined.swift"
swift "$output/$probe-combined.swift" "$@"
