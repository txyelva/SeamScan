# 24 px 短重叠复现

iPhone 17 Pro / iOS 26.5 模拟器原生列表的两张系统画面。UIKit 实测可滚动视口高度 2,178 px，向上推进 2,154 px，只有 24 px 重叠，小于 40 px 的配置。当前结果标橙，但用 1,344 px 偏移进行合成，比实际偏移少 810 px。冻结约定要求无法找到可信重叠时保留整屏。

运行 `swift test --package-path Packages/ScanSewKit --filter realShortOverlapDoesNotDropRows`。这张分支只收集复现与失败断言。
