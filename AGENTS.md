# AGENTS.md — ScanSew 开发规则

给参与开发的 AI 助手（ChatGPT / Codex / Claude）。开工前按顺序读：本文件 → `docs/PRD.md` → `docs/architecture.md` → `docs/roadmap.md` 中你要做的那张任务卡。

## 项目一句话
iPhone App，只做两件事：拍照扫描（参考 Scanner Pro）和截图拼长图（参考 Picsew）。全部在本机完成，不联网、不加第三方依赖。

## 常用命令
```bash
scripts/gen.sh                                  # 生成 ScanSew.xcodeproj（加或删文件、改 project.yml 之后运行）
scripts/test.sh                                 # 一键验证：包单元测试 + App 模拟器编译。每张卡完成都要通过
swift test --package-path Packages/ScanSewKit   # 只跑核心包测试（macOS 上直接跑，最快）
open ScanSew.xcodeproj                          # 真机调试（签名团队在 XcodeConfig/Signing.local.xcconfig）
```

## 模拟器与性能验收
- 同一台 Mac 上的模拟器验收错峰进行，每个任务一次最多启动一台。优先复用自己的验收设备，用完执行 `xcrun simctl shutdown <UDID>`。不要为每张卡新建模拟器，也不要关闭其他任务的设备。
- 判定卡片能否合入前，在集成工作区运行全量 `scripts/test.sh`。首次仅有性能断言失败时，先用 `uptime` 检查负载。若本机负载高，等负载回落后串行重跑一次全量测试，以重跑结果为准。记录两轮结果和负载，不放宽或跳过性能断言。
- 凡是调用 PhotoKit、VisionKit、ReplayKit 等系统回调的功能，合入前必须在模拟器从 App 入口实际操作并触发可用回调，确认操作完成且 App 没有崩溃。单测和编译通过不能替代这项验收。审查时核对 Swift 6 严格并发下回调实际运行的线程或 actor，更新界面前切回 MainActor。模拟器无法触发的回调，要实测可用入口及回退，并记录真机待验项。

## 分支与提交
- `main` 是唯一的集成分支，必须始终能通过 `scripts/test.sh`。**不推送，不添加远程仓库**（除非用户明确要求）。
- 每张任务卡从最新的 `main` 拉一个分支：`git switch main && git switch -c card/<卡号>-<英文简述>`（如 `card/M2-1-library-store`）。roadmap 中每张卡都写了建议的分支名。
- 在卡片分支上可以多次提交；最后一次提交信息以卡号开头，如 `M2-1: 文库存取`，正文列出改了什么、怎么验证的。
- 完成后：`scripts/test.sh` 全部通过 → 更新 `docs/roadmap.md` → 提交 → **停下来回报**。不要自己合入 main。
- 合入由派活方（规划伙伴或用户）检查后执行：`git switch main && git merge --no-ff card/<…> -m "合入 <卡号> …"`。
- 卡片做到一半需要中断时，把可编译的部分提交到卡片分支，roadmap 标 🟡 并写清楚剩下什么。不要留下未提交的工作区。

## 冻结接口（不允许修改）
以下接口已经由 M1-1/M1-2/M1-4 实现，并由测试锁定。**可以调用、可以新增，不能改签名、语义或删除**。确实需要改时，先停下来回报理由，等用户同意。
- `StitchModels.swift`：坐标约定；`FixedRegions`、`OverlapResult`、`SeamOverride`、`StitchSegment`、`SeamMarker`、`StitchPlan` 的字段和含义；`StitchOptions` 现有字段（可以新增字段，默认值不变）；`StitchError` 现有分支（可以新增）
- `OverlapResult` 的约定：找不到可信重叠时返回 `offset = 上一张可滚动区域高度`、`confidence = 0`（宁可重复，不丢内容）；`confidence < StitchOptions.lowConfidenceThreshold`（0.6）时编辑页必须标橙
- `StitchAnalysis`、`StitchPlanner.makePlan(_:overrides:lowConfidenceThreshold:)`
- `StitchPipeline.analyze(_:options:progress:)`、`StitchPipeline.plan(_:overrides:options:)`
- 协议：`FixedRegionDetecting`、`OverlapDetecting`、`StitchImageSource`、`StitchRendering`
- `LumaPlane` 的公开 API；`CoreGraphicsStitchRenderer`、`MappedFileStitchRenderer`
- 检测器参数（`RowSignatureFixedRegionDetector`、`RowSignatureOverlapDetector` 的阈值）：真机验收前不要调整
- 测试：`SyntheticScreenshots` 现有参数的行为、`PixelCompare`、所有已经打开的测试。可以加新测试和新参数，不能删除、关闭或放宽已有断言

**不冻结**（按卡片自由实现）：App 层全部代码，ScanKit、LibraryKit 中标了 TODO 的部分，`IncrementalStitcher` / `VideoFrameReader`（M3 可以调整其内部设计，但必须复用上面冻结的检测和规划接口）。

## 没有真机时
- 卡片状态最高只能标 🧪「单测 / 模拟器通过，等真机验收」，不能标 ✅。✅ 只能由用户在真机实测后标注。
- 「实测」中写清楚：在哪里测的、样本、结果，以及「真机待验」清单（如：扫描相机、相册删除确认、直播扩展内存、导出到相册）。
- 需要签名、真机、TestFlight 的步骤直接跳过，写进回报，不要尝试修改签名配置来绕过。

## 必须遵守
1. **一次只做一张任务卡**，按卡片写明的文件和验收标准做；超出范围的改动先在回复里说明理由。
2. **不要编辑或提交 `.xcodeproj`**：工程由 `project.yml` 生成。target、权限说明、编译设置都改 `project.yml`。
3. **不加第三方依赖**；如果确实需要，先说明理由，等待确认。
4. **遵守模块边界**：Kit 不依赖 App；StitchKit 不引入 UIKit 和 SwiftData（直播扩展要用）。
5. **先读坐标约定**（`StitchModels.swift` 顶部），StitchKit 中的所有像素计算都以它为准。
6. **核心逻辑必须有测试**：算法放进 ScanSewKit，用 Swift Testing（`@Test`）编写测试；拼接相关测试使用 `SyntheticScreenshots` 生成已知正确答案的数据。完成卡片时，把对应测试的 `.disabled("TODO(卡号)")` 删掉。
7. **占位清理**：完成后 `grep -rn "TODO(卡号)"` 应当没有结果；`StitchError/ScanError.notImplemented` 不应再从已完成的功能里抛出。
8. **界面文案用简体中文**，口吻简洁，不出现「点击此处」这类空话。错误要告诉用户怎么办。
9. **主线程不做重活**：App target 默认运行在 MainActor 上；图像处理放到 Kit 的 `@concurrent` 函数或 `Task.detached` 中执行。
10. **内存**：处理多张图时按需读取；直播扩展内存约 50 MB，不能保留整帧图片。
11. 完成后按上面「没有真机时」的规则更新 `docs/roadmap.md`。
12. 发现 PRD 或架构里的决定行不通、需要改产品口径时，先停下来回报，等用户决定。

## 目录
```
App/                      SwiftUI 主 App（Features/ 按功能分目录，Services/ 放系统服务封装）
Extensions/               直播扩展（滚动截长图）、分享扩展
Packages/ScanSewKit/      核心包：SharedKit / StitchKit / ScanKit / LibraryKit + Tests
docs/                     PRD、竞品分析、架构、任务卡
XcodeConfig/              签名（Signing.local.xcconfig 不入库）
scripts/                  gen.sh、test.sh
```
