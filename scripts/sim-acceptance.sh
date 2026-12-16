#!/usr/bin/env bash
# M1-V：采集实际模拟器画面，再用独立滚动量验收 StitchKit。需要 Xcode、XcodeGen、Python 3。
set -euo pipefail
cd "$(dirname "$0")/.."

ROOT="$PWD"
BASE="$ROOT/build/acceptance/m1-v"
RUN="$BASE/$(date +%Y%m%d-%H%M%S)-$$"
DEVICE=""
REPLAY=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --device) DEVICE="${2:?缺少模拟器 UDID}"; shift 2 ;;
        --replay) REPLAY="${2:?缺少 captures 目录}"; shift 2 ;;
        --help|-h)
            echo "用法：$0 [--device 专用模拟器UDID | --replay 已采集的captures目录]"
            echo "退出码：0 通过，1 采集或测量缺项，2 算法验收未通过。"
            exit 0 ;;
        *) echo "未知参数：$1" >&2; exit 1 ;;
    esac
done
if [[ -n "$REPLAY" && -n "$DEVICE" ]]; then
    echo "--device 和 --replay 只能选一项" >&2
    exit 1
fi
mkdir -p "$RUN"
echo "本次验收：$RUN"

analyze() {
    swift run --package-path Tools/SimAcceptance --scratch-path "$BASE/SwiftBuild" SimAcceptance "$1" "$RUN"
}

if [[ -n "$REPLAY" ]]; then
    [[ -d "$REPLAY" ]] || { echo "找不到已采集目录：$REPLAY" >&2; exit 1; }
    REPLAY="$(cd "$REPLAY" && pwd)"
    analyze "$REPLAY"
    exit
fi

if [[ -z "$DEVICE" ]]; then
    DEVICE="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
print(next((d["udid"] for rows in devices.values() for d in rows if d["name"] == "ScanSew M1-V Acceptance"), ""))')"
    if [[ -z "$DEVICE" ]]; then
        runtime="$(xcrun simctl list runtimes -j | python3 -c '
import json, sys
runtimes = json.load(sys.stdin)["runtimes"]
ios = [r for r in runtimes if r["isAvailable"] and ".iOS-" in r["identifier"] and int(r["version"].split(".")[0]) >= 26]
print(min(ios, key=lambda r: tuple(map(int, r["version"].split("."))))["identifier"] if ios else "")')"
        [[ -n "$runtime" ]] || { echo "需要可用的 iOS 26 或以上模拟器" >&2; exit 1; }
        DEVICE="$(xcrun simctl create 'ScanSew M1-V Acceptance' com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro "$runtime")"
    fi
fi
if [[ ! "$DEVICE" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]; then
    echo "请提供专用模拟器的 UDID" >&2
    exit 1
fi
xcrun simctl list devices -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
for runtime, rows in devices.items():
    for device in rows:
        if device["udid"] == sys.argv[1]:
            print(device["name"], runtime, device["udid"], sep="\n")
            sys.exit()
sys.exit("未找到指定模拟器")' "$DEVICE" >"$RUN/device.txt"
echo "模拟器：$DEVICE"
xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE" -b >"$RUN/boot.log" 2>&1
xcrun simctl ui "$DEVICE" appearance light
xcrun simctl status_bar "$DEVICE" override --time '9:41' --dataNetwork wifi --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState discharging --batteryLevel 100

# Safari 只访问回环地址，文章的文字、样式和脚本都在仓库里。
if curl --noproxy '*' --silent --max-time 1 http://127.0.0.1:18731/ >/dev/null; then
    echo "本机回环端口 18731 已被占用，请先释放它再运行验收。" >&2
    exit 1
fi
python3 -m http.server 18731 --bind 127.0.0.1 --directory scripts/fixtures/sim-acceptance >"$RUN/http.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
for _ in {1..10}; do
    if curl --noproxy '*' --fail --silent --max-time 1 http://127.0.0.1:18731/article.html >"$RUN/article.html"; then break; fi
    sleep 1
done
grep -q 'ScanSew Acceptance Article' "$RUN/article.html" || { echo "本地文章未启动" >&2; exit 1; }

scripts/gen.sh
DERIVED="$BASE/DerivedData"
echo "编译 UI 测试目标"
if ! xcodebuild build-for-testing -project ScanSew.xcodeproj -scheme SimAcceptance \
        -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DERIVED" \
        CODE_SIGNING_ALLOWED=NO >"$RUN/build.log" 2>&1; then
    tail -50 "$RUN/build.log" >&2
    exit 1
fi

runner="$(find "$DERIVED/Build/Products" -maxdepth 3 -name 'SimAcceptanceUITests-Runner.app' -print -quit)"
runner_id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$runner/Info.plist")"
old_container="$(xcrun simctl get_app_container "$DEVICE" "$runner_id" data 2>/dev/null || true)"
if [[ -n "$old_container" && -d "$old_container/Documents/acceptance-captures" ]]; then
    mv "$old_container/Documents/acceptance-captures" "$RUN/previous-captures"
fi

echo "采集设置、Safari、原生列表和三个带悬浮标签栏的系统 App"
test_status=0
xcodebuild test-without-building -project ScanSew.xcodeproj -scheme SimAcceptance \
    -destination "id=$DEVICE" -derivedDataPath "$DERIVED" -resultBundlePath "$RUN/Capture.xcresult" \
    -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO >"$RUN/capture.log" 2>&1 &
test_pid=$!
test_deadline=$((SECONDS + 600))
finalize_deadline=0
finalization_stalled=0
while kill -0 "$test_pid" 2>/dev/null; do
    if [[ $finalize_deadline -eq 0 ]] && grep -Eq "^Test Suite 'All tests' (passed|failed) at " "$RUN/capture.log"; then
        finalize_deadline=$((SECONDS + 30))
    fi
    if [[ $finalize_deadline -ne 0 && $SECONDS -ge $finalize_deadline ]]; then
        finalization_stalled=1
        kill "$test_pid" 2>/dev/null || true
        break
    fi
    if [[ $SECONDS -ge $test_deadline ]]; then
        echo "UI 测试超时，保留已采集的部分。" >&2
        kill "$test_pid" 2>/dev/null || true
        break
    fi
    sleep 2
done
wait "$test_pid" || test_status=$?
if [[ $finalization_stalled -eq 1 ]]; then
    printf '\nXcode 写入结果包超时，判定以完整 XCTest 日志及原始截图为准。\n' >>"$RUN/capture.log"
    if grep -q "^Test Suite 'All tests' passed at " "$RUN/capture.log" &&
       [[ "$(grep -c "^Test Case '.*CaptureUITests test.*' passed" "$RUN/capture.log")" -eq 7 ]]; then
        test_status=0
    fi
fi

mkdir -p "$RUN/captures"
container="$(xcrun simctl get_app_container "$DEVICE" "$runner_id" data 2>/dev/null || true)"
if [[ -n "$container" && -d "$container/Documents/acceptance-captures" ]]; then
    cp -R "$container/Documents/acceptance-captures/." "$RUN/captures/"
fi

analysis_status=0
analyze "$RUN/captures" || analysis_status=$?
if [[ $test_status -ne 0 ]]; then
    echo "UI 采集未完整通过；已保存可用截图和报告。日志：$RUN/capture.log" >&2
    exit 1
fi
exit "$analysis_status"
