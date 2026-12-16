# 真实拼缝回归样本

来自 M1-V 模拟器验收（iPhone 17 Pro / iOS 26.5），标准答案由 UIKit/AX 锚点的实际位移独立测得（容差 ±3 px），见同目录 json。

| 样本 | 来源 | 标准偏移（px） | 用途 |
|---|---|---|---|
| `repeated-list-00/01` | 20261207-011035 | 1228 | 每 810 px（5 行 × 162）完全重复的列表。旧算法选中 418，少 810 px |
| `settings-home-00…03` | 20261207-011035 | 618 / 625 / 213 | 负对照：真实对齐，前两条在旧算法下是低置信度，不能被改写 |
| `safari-article-00/01` | 20261207-011811 | 1176 | 旧算法找不到重叠（2589），修复后能找到 |

测试：`Packages/ScanSewKit/Tests/StitchKitTests/RealSeamRegressionTests.swift`。
