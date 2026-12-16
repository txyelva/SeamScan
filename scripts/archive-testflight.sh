#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  cat <<'EOF'
用法：scripts/archive-testflight.sh [--platform ios|macos] [--unsigned | --export | --upload]
默认使用本机签名归档 Release 并预检。
  --unsigned  创建仅供本地检查的未签名归档。
  --export    允许 Xcode 管理签名，归档并导出本地商店分发产物。
  --upload    仅 iOS。允许 Xcode 管理签名，归档并通过预检后上传至 App Store Connect。
环境变量：
  BUILD_NUMBER        可选，覆盖工程构建号。上传时使用尚未提交过的构建号。
  ARCHIVE_PATH        可选，指定新的 .xcarchive 路径。
  DERIVED_DATA_PATH   可选，指定构建缓存目录。
  ASC_KEY_PATH、ASC_KEY_ID、ASC_ISSUER_ID
                      可选，自动签名或导出时同时传入三项使用团队 API Key。省略时用 Xcode 登录账号。
签名团队从 XcodeConfig/Signing.local.xcconfig 的 DEVELOPMENT_TEAM 读取。
EOF
}

mode=archive
platform=ios
while [[ $# -gt 0 ]]; do
  case "$1" in
    --platform)
      if [[ $# -lt 2 ]]; then usage >&2; exit 2; fi
      platform=$2
      shift
      ;;
    --unsigned|--export|--upload)
      if [[ $mode != archive ]]; then usage >&2; exit 2; fi
      mode=${1#--}
      ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
  shift
done

case "$platform" in
  ios) scheme=ScanSew; archive_name=SeamScan; destination='generic/platform=iOS'; internal_only=false ;;
  macos) scheme=ScanSewMac; archive_name=SeamScan-macOS; destination='generic/platform=macOS'; internal_only=false ;;
  *) usage >&2; exit 2 ;;
esac
if [[ $platform == macos && $mode == upload ]]; then
  echo "macOS 请先用 --export 导出并预检 .pkg，再按 ASC 构建号与上传记录核验流程上传。" >&2
  exit 2
fi

provisioning=()
if [[ $mode == upload || $mode == export || ( $platform == macos && $mode != unsigned ) ]]; then
  provisioning=(-allowProvisioningUpdates)
  if [[ -n ${ASC_KEY_PATH:-}${ASC_KEY_ID:-}${ASC_ISSUER_ID:-} ]]; then
    if [[ ! -f ${ASC_KEY_PATH:-} || -z ${ASC_KEY_ID:-} || -z ${ASC_ISSUER_ID:-} ]]; then
      echo "使用 API Key 时须同时提供可读的 ASC_KEY_PATH、ASC_KEY_ID、ASC_ISSUER_ID。" >&2
      exit 2
    fi
    provisioning+=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID"
                   -authenticationKeyIssuerID "$ASC_ISSUER_ID")
  fi
fi
if [[ $mode != unsigned && ! -f XcodeConfig/Signing.local.xcconfig ]]; then
  echo "缺少 XcodeConfig/Signing.local.xcconfig。签名归档需要 DEVELOPMENT_TEAM，可用 --unsigned 做本地预检。" >&2
  exit 2
fi

settings=()
preflight=()
if [[ $mode == unsigned ]]; then
  settings+=(CODE_SIGNING_ALLOWED=NO)
  preflight+=(--allow-unsigned)
fi
if [[ -n ${BUILD_NUMBER:-} ]]; then
  if [[ ! $BUILD_NUMBER =~ ^[1-9][0-9]*(\.[0-9]+){0,2}$ ]]; then
    echo "BUILD_NUMBER 格式无效。" >&2
    exit 2
  fi
  settings+=("CURRENT_PROJECT_VERSION=$BUILD_NUMBER")
fi

mkdir -p build/testflight
archive=${ARCHIVE_PATH:-"$PWD/build/testflight/${archive_name}-$(date +%Y%m%d-%H%M%S).xcarchive"}
if [[ $archive != *.xcarchive || -e $archive ]]; then
  echo "请指定一个尚不存在的 .xcarchive 路径：$archive" >&2
  exit 2
fi

scripts/gen.sh
xcodebuild archive -project ScanSew.xcodeproj -scheme "$scheme" -configuration Release \
  -destination "$destination" -archivePath "$archive" \
  -derivedDataPath "${DERIVED_DATA_PATH:-build/testflight/DerivedData}" \
  ${provisioning[@]+"${provisioning[@]}"} ${settings[@]+"${settings[@]}"}
scripts/testflight-preflight.py --platform "$platform" "$archive" ${preflight[@]+"${preflight[@]}"}

echo "归档：$archive"
if [[ $mode != upload && $mode != export ]]; then exit 0; fi
export_destination=export
if [[ $mode == upload ]]; then export_destination=upload; fi

export_dir=$(mktemp -d "$(dirname "$archive")/export.XXXXXX")
cat > "$export_dir/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>app-store-connect</string>
    <key>destination</key>
    <string>$export_destination</string>
    <key>signingStyle</key>
    <string>automatic</string>
    <key>manageAppVersionAndBuildNumber</key>
    <false/>
    <key>testFlightInternalTestingOnly</key>
    <$internal_only/>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$export_dir/receipt" \
  -exportOptionsPlist "$export_dir/ExportOptions.plist" "${provisioning[@]}"
if [[ $platform == macos ]]; then
  packages=("$export_dir"/receipt/*.pkg)
  if [[ ${#packages[@]} != 1 || ! -f ${packages[0]} ]]; then
    echo "导出结果须包含一个 .pkg。" >&2
    exit 1
  fi
  scripts/testflight-preflight.py --platform macos "${packages[0]}"
  shasum -a 256 "${packages[0]}" | tee "$export_dir/package.sha256"
elif [[ $mode == upload ]]; then
  echo "Xcode 已完成上传。可在 App Store Connect 查看构建处理状态。"
else
  echo "导出产物：$export_dir/receipt"
fi
