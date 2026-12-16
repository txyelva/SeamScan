# ScanSew 产品决策

## 已定

- 最低系统为 **iOS 26**，工程按 iOS 26.0 构建。
- 手动拆页不裁中缝：按分割线手动拆开时，两页保留全部像素，宽度加起来等于原图。自动拆页仍裁掉中缝两侧各 1.5% 单页宽度（`card/fix-manual-split-no-trim`）。

- 正式名称为「天衣无缝 / SeamScan」。简体中文桌面名和 App Store Connect 中已保存的简体中文 App 名称均为「天衣无缝」。英文桌面名为 `SeamScan`，英文商店标题为 `SeamScan - Seamless Scanner`。
- 正式图标采用「1 · 流光丝带」。先通过 **TestFlight 外部测试** 分发。
- 公开源码使用示例 Bundle ID。正式包由本地配置指定，App Group 为 `group.$(SS_BUNDLE_ID_PREFIX)`。URL Scheme 为 `seamscan://`。

## 待拍板

- 文库故障时的提示与保存。磁盘数据库打不开时，用户会看到空的临时文库，退出后新扫描记录无法找回。需要决定怎样提示临时状态，以及故障期间如何让用户保留或导出新扫描件。

## TestFlight 准备

- 默认 `scripts/archive-testflight.sh` 使用本机已有签名和描述文件归档并预检。`scripts/archive-testflight.sh --unsigned` 可离线验收设备归档内容。两种模式均保留在本地。
- 设备签名与扩展标识见 [README](../README.md)。分发前另行核准账号、版本、授权及审核资料。
- 主 App 的本地偏好和 OCR 重试记录对应 `UserDefaults / CA92.1`。三个 Release 二进制均链接 SharedKit 中使用文件创建及修改时间的清理代码，对应 `FileTimestamp / C617.1`。清理由主 App 启动时触发，作用于本机 App Group 的导出临时文件和废弃草稿。隐私清单声明无追踪、无数据收集。[Apple Required Reason API 原因表](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons)
