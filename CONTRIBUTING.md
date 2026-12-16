# 参与开发

先读 [开发约定](AGENTS.md)、[产品方案](docs/PRD.md)、[技术架构](docs/architecture.md) 和[对应任务卡](docs/roadmap.md)。老规划含早期取舍，当前平台与启动流程以工程和 README 为准。

## 提交一个可复现的问题

写清平台、系统版本、机型、复现步骤、预期和实际结果。拼接问题附图像尺寸、相邻截图的已知偏移及是否出现橙线。扫描问题说明纸张、光线、模式和处理选项。优先用合成输入复现，先删除文件元数据和个人内容。涉及隐私或安全的问题请先私下联系维护者，只给出影响与最小复现，不要在公开讨论里上传原始文档、钥匙串、请求头或日志包。

## 实现与验证

1. 每张卡从当前集成基线建独立分支。区分修复、样式和产品规则变更，提交中说明取舍。不要提交生成工程、构建目录或本地配置。
2. 用系统框架，逻辑放到核心包。保持 Kit 对 UI 的隔离，避免在主线程解码大图。回调要明确并发边界，更新界面前回到 MainActor。改动拼接前确认 `StitchModels.swift` 的坐标约定和冻结接口。
3. 添加 Swift Testing 回归用例。拼接用 `SyntheticScreenshots` 和已知真值。保留原断言、阈值与测试条件。真机样本只放在忽略的 `build/user-fixtures/`，不得提交他人截图或书页。
4. 新增文件或改配置后运行 `scripts/gen.sh`，提交前执行 `scripts/test.sh`。性能失败时记录负载，按开发约定串行复测。不要以筛选测试代替全量结果。

### 宿主测试

使用自己空闲的模拟器。先运行 `xcrun simctl list devices available`，把所选设备的 UDID 赋给 `DEVICE`，按顺序执行。以下 Mac 命令用于无签名离线测试，不验证正式权限。

```bash
xcodebuild test -project ScanSew.xcodeproj -scheme ScanSewMac \
  -destination 'platform=macOS' -parallel-testing-enabled NO \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO

xcodebuild test -project ScanSew.xcodeproj -scheme ScanSew \
  -destination "platform=iOS Simulator,id=${DEVICE:?请先指定自用模拟器}" \
  -parallel-testing-enabled NO -derivedDataPath build/DerivedData

xcrun simctl shutdown "$DEVICE"
```

有 UI 改动时核对浅色、深色、辅助字号、VoiceOver 标签、触控区域及返回路径。使用 `AIRestoreAcceptance` 方案可运行隔离文库的 UI 用例。相机、相册、录屏与分享要实际触发回调，无法触发时验证回退入口并记录真机待办。没有真机签收只能标 🧪。AI 相关改动优先使用[离线评测](docs/ai-restore-eval.md)，不要默认运行付费请求。

## 公开前检查

将预期文件暂存后执行 `git diff --cached --check`、`git diff --cached --stat` 和 `python3 scripts/check-public-tree.py`。扫描器检查整个索引，使用 `git ls-files -s` 按输出的对象短 ID 定位文件。可通过本地环境变量 `SCANSEW_PRIVATE_TERMS` 传入逐行的项目别名或人名，勿填写密钥。命中时返回 1，不回显原文。

另用 `python3 scripts/check-public-tree.py --history` 统计本地引用可达的对象，提交者邮箱也会命中。两种模式都不能替代目检截图、核对字体与图标授权、检查未跟踪文件和审阅提交身份。忽略规则不会清除历史。公开范围、许可和同步方式须由维护者明确决定，见[审计报告](docs/qa/scansew-open-source-audit-20261216.md)。
