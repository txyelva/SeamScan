# 天衣无缝 · SeamScan

用 iPhone 把一叠纸变成可搜索的 PDF，或把几张截图拼成一张长图。在 Mac 上也能完成扫描件整理、截屏、标注和导出。

**默认离线。** 扫描、OCR、拼接、校对与本地排版无需注册，不依赖开发者服务器。可选的 AI 版面还原使用你自行配置的 API。连接测试、获取模型列表会访问所选服务，确认还原后所选页图像及识别文字直达该供应商，可能产生费用。密钥保存在本机钥匙串。使用前请自行核对服务地址、数据处理规则及文档授权。

## 从哪里开始

| | iPhone · iOS 26+ | Mac · macOS 26+ |
| --- | --- | --- |
| 截图 | 启动进入「长图」。单张可加框、打码，多张自动去重。支持录屏和直播扩展 | 菜单栏区域和窗口截屏、长截图、贴图、标注，支持把图片或文件夹拖入工作台 |
| 拼缝 | 「调拼缝」选中橙线，按住一侧拖动，勾选确认 | 在检查器调整拼缝、侧栏、裁剪和外框，导出整图或切片 |
| 扫描 | 连续拍摄单页或跨页。保留原图，可调四角与中缝、去阴影、压平书页 | 导入图片、PDF 或文件夹，校正书页并对照处理前后效果 |
| 文库 | 搜索标题与 OCR 正文，导出可搜索 PDF、图片或文字 | 网格和列表浏览、批量导出、原页对照与校对 |

两端各自使用本地文库。长图独立导出，不会自动进文库。重叠不确定时优先保留内容，请复核橙色提示之后再分享。横向自动拼接尚未提供。

## 本地运行

使用能构建两个 26.0 部署目标的 Mac、完整 Xcode（Swift 6.2 或更新版本）、XcodeGen 和 Python 3。安装对应的 iOS 模拟器运行时。应用与核心包没有第三方代码依赖，仓库自带字体及许可见下文。

```bash
# 如尚未安装 XcodeGen 且本机使用 Homebrew
brew install xcodegen

scripts/gen.sh
open ScanSew.xcodeproj
```

- 选 `ScanSew` 和 iPhone 模拟器运行。无相机时从相册或文件导入。在 Debug 启动参数添加 `-ScanSewCameraDemo -ScanSewOpenCamera` 可用合成书页体验相机。
- 选 `ScanSewMac` 和“我的 Mac”运行原生应用。首次截屏需要系统屏幕录制权限。完整钥匙串和沙盒能力需要正确的本地签名。只做无签名编译可用下方验证脚本。
- 工程由 `project.yml` 生成。增加文件或改动 target 后重新运行生成脚本。不要直接修改生成工程。

### 配置自己的签名

默认标识 `org.example.seamscan` 仅供本地编译和模拟器使用。需要真机或签名运行时，首次执行下列命令，然后在本地文件中填写自己的团队和唯一标识。

```bash
cp -n XcodeConfig/Signing.example.xcconfig XcodeConfig/Signing.local.xcconfig
scripts/gen.sh
```

`DEVELOPMENT_TEAM` 填开发者团队标识，`SS_BUNDLE_ID_PREFIX` 填**完整主应用标识**。主应用和 Mac 使用该值，iOS 扩展追加 `.broadcast` 和 `.share`。为主应用与两个扩展启用同一个 `group.<主应用标识>`。Mac 需要匹配其权限的开发描述文件。请勿提交本地签名文件、证书或授权材料。

更换标识会改变应用容器、共享空间及钥匙串服务名。维护已有安装时先在本机恢复原标识与团队，并验证升级和密钥读取。新旧包使用相同的 `seamscan://`，并装时需验证链接归属。

## 验证

```bash
scripts/test.sh
python3 scripts/check-public-tree.py
```

第一条执行跨平台依赖检查、核心包单测、两项独立内存回归、iOS 模拟器编译、Mac 标准与 Direct 编译。第二条扫描 Git 暂存区。**宿主测试需要另外执行**，命令和真机验收范围见 [贡献指南](CONTRIBUTING.md)。没有私人样本也能运行核心套件，依赖外部样本的用例会跳过或提前返回。

[持续集成](.github/workflows/ci.yml) 在 `main` 的推送和以它为目标的拉取请求上检查跟踪文件，并在 macOS 26 上运行核心包。使用干净检出，保持本机样本目录为空，可按相同方式验证。

```bash
export SCANSEW_SCANLOOK_BOOK_FIXTURES="$PWD/build/user-fixtures"
python3 scripts/check-public-tree.py
swift test --package-path Packages/ScanSewKit --no-parallel
```

## 代码地图

- `App/` 与 `MacApp/` 分别包含 SwiftUI 页面、系统服务和 AppKit 工作台。`Extensions/` 接收分享和录屏关键帧。
- `Packages/ScanSewKit/` 包含 SharedKit（文件与共享交接）、StitchKit（检测、规划、渲染）、ScanKit（图像、OCR 与 PDF）、LibraryKit（SwiftData）、ScanSewAppCore（跨端状态与导出）、CaptureKit 与 MarkupKit（截屏和标注）。
- `SimAcceptance/`、`Tools/`、`scripts/` 提供合成样张、模拟器回放、离线评测与构建工具。详见[技术架构](docs/architecture.md)、[设备验收](docs/device-acceptance.md)和[开源前检查](docs/qa/scansew-open-source-audit-20261216.md)。

## 使用与许可

项目代码正式采用 [Apache License 2.0](LICENSE)。项目所有者已核准 8 张自有品牌图和 18 张模拟器截图随本项目分发。品牌图用于应用图标及界面标识，截图用于验证拼缝位置、短重叠和重复内容。来源和用途见 [NOTICE](NOTICE)。截图中第三方界面和商标的权利仍归原权利人。

2026-12-09 的 Build 17 曾在私有同步仓中采用 MIT。项目所有者确认该版本未公开，切换许可没有外部贡献者冲突。详见[许可变更记录](docs/qa/scansew-open-source-audit-20261216.md#开源定稿与同步边界)。

四个内嵌字体文件（两种正文子集及两种 PDF 破折号字形）遵循 [SIL OFL 1.1](Packages/ScanSewKit/Sources/ScanKit/Resources/Fonts/OFL.txt)，另见[字体来源及改动说明](Packages/ScanSewKit/Sources/ScanKit/Resources/Fonts/NOTICE.txt)。PDF 文字修复使用的 Unicode 数据遵循 [Unicode License v3](Packages/ScanSewKit/Sources/ScanKit/Resources/Unicode-LICENSE.txt)。
