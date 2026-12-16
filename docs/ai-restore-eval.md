# AI 还原 PDF 离线验收

每次改 HTML 清洗、提示词、字体、PDF 排版或重试策略，用同一份 Golden Set 看扫描页是否仍能产出可搜索、无乱码、页数和页序正确的 PDF。采用 Anthropic 的固定样本、代码评分与结果验证方法。模型回复、页稿状态和最终 PDF 都有独立检查。[Anthropic 应用评估方法](https://www.anthropic.com/engineering/demystifying-evals-for-ai-agents)

## 日常运行

默认在仓库的 `build/` 下创建临时目录。可用 `SCANSEW_EVAL_BUILD_ROOT` 指定已有且可写的目录。

```bash
scripts/eval-ai-restore.sh
```

终端显示逐样本结果、维度均分和门禁结论。可留存的报告在 `build/verification/ai-eval/report.json` 和 `report.md`。返回码 0 表示全部样本均为 Pass 或 Warn，1 表示至少一项 Fail，2 表示配置、构建前置条件或报告写入有问题（SwiftPM 自身的构建错误保留原退出码）。非预期的样本执行错误在该样本的容错栏标记 Fail。报告中的「发现的问题」保留失败页、预期和实际结果，供复核主干问题。

默认走 macOS Debug 专用的 `VisionAPIClient(mockResponse:)`，合成回复经过实际 Chat Completions 解析。Mock 识别不了的请求会在内存返回传输错误。评测不会读取 App 的供应商配置或密钥。WebKit 使用生产代码的离线渲染配置及本地字体。脚本也会关闭 App 的验收诊断开关，避免写入共享诊断目录。

## 样本与真值

`Packages/ScanSewKit/Eval/AIRestore/Fixtures/golden-set.json` 含 20 组用例、15 份可复用页稿。内容为原创合成文档，测试扫描图由本机生成。覆盖中文书页与页眉净距、中英标点和编号、宽表和横页表单、双栏、引文、注释、围栏附带说明、脚本与事件属性、外链 CSS、CJK 字形、截断 HTML 自动闭合、插图裁切和溢出缩页。故障用例覆盖物理空页、空回复、供应商截断标记、超时、429、三路调度后串行重试、失败页回退、单页回收和跨实例缓存。四页整本另测页数、页序与每页文字层。

离线编排直接调用 `AIRestoration.start` 和 `open`。合成扫描图和固定 OCR 写入临时文库，走真实的 `AIRestorePipeline.restoreHTML`、`AIHTMLPage.parse`、`HTMLSanitizer`、`AIRestoreCache`、WKWebView、PDF 合并和 `PDFTextRepair`。最终评分针对重新打开的 PDF。三路调度还单独在生产 `AIRestoration.process` 入口观测同时在途数和重试前的排空行为。

### 六项门禁

| 项目 | Pass | Warn | Fail |
| --- | --- | --- | --- |
| 安全净化 | 100，模型片段和样式的危险标签、事件属性、资源引用及禁入说明计数均为 0 | 无 | 任一残留，或无法检查净化后的产物 |
| 结构完整 | 100，页稿验证及规范化片段格式检查通过，人工标记的标签与嵌套结构全部满足 | 80–不足 100 | 低于 80，或缺少合法 HTML |
| 矢量文本保真 | ≥99，PDF 实际绘制文字，PDFKit 按期望片段统计归一化字符召回 | ≥95 且低于 99 | 低于 95，或缺少绘制文字的 PDF 操作 |
| 零异常字形 | 100，PDFKit 原始抽取结果中 U+2F00–U+2FDF、CJK 部首补充 U+2E80–U+2EFF 和 U+FFFD 均为 0 | 无 | 任一异常码位，或无法检查最终页 |
| 版面和页数 | 100，所有版面检查通过 | ≥90 且低于 100，没有硬失败 | 低于 90，或页数、页框、页序、非空白性、字符越界、指定关键区域或图像保留缺失 |
| 容错和缓存 | 100，该场景所有请求、页状态、重试或缓存断言通过 | 无 | 任一断言不成立 |

文字先做 Unicode 兼容归一化、去空白与软连字符，保留标点。每个片段在本页找完整匹配，缺失时取与页内连续区段的最小编辑距离，每次插入、删除或替换扣一个字符。字形检查直接使用未归一化的 PDFKit 文本。PDF 布局用页框、文字位置及小图墨迹验证，中文书页另核对正文字框高度、起点、居中标题和页眉净距。表格和双栏有指定区域的文本探针。该口径适合检测文本和几何回归，完整视觉观感仍需抽样检查。

物理空页验证原图嵌入、无文字和零模型请求。空回复及供应商截断预期被拒绝，只计容错。维度不适用时省略 JSON 分数字段，均分只对有分数的样本计算。样本状态取最差维度。通过率按严格 Pass 计算，Warn 不计通过率。

## 基线与反证

默认逐样本显示相对于评分门槛的差异。首次测量可保存实际报告。后续用同一评分器、Golden Set、模式和相同评测组比较两个提交。评分器升级应提增报告版本并重建基线。实际基线的差异不改变硬门槛。

```bash
scripts/eval-ai-restore.sh
cp build/verification/ai-eval/report.json build/verification/ai-eval/baseline-main.json
scripts/eval-ai-restore.sh --baseline build/verification/ai-eval/baseline-main.json
```

```bash
scripts/eval-ai-restore.sh --negative-control
```

反证入口只跑中文书页，在 Mock 层把回复替换为含康熙部首和 U+FFFD 的错误页稿，同时移除标题、正文和页码。预期返回 1，查看 `counterexample/report.json`，确认 Fail 出自输出评分（例如结构、文字召回或版面），而非配置、构建或启动错误。反证报告独立保存在 `counterexample/`，常规样本和报告保持原样。

## 换模型或改提示词

真模型入口要求 `--live` 和 `--providers` 同时存在。它用相同质量样本及四页组合比较供应商，故障注入和缓存用例仍只通过离线门禁验证。真模型收到由规范排版生成的合成扫描图及固定 OCR，生成阶段使用真实视觉 API 协议和当前代码的提示词，随后使用相同的生产渲染器、PDF 合并和评分。每个供应商/模型占报告汇总表一行。当前是单次质量测量，可多跑几轮观察波动。

把下例写入 Git 忽略的 `build/verification/ai-eval/providers.json`，填入可用的模型 ID 和已配置的密钥环境变量名。配置文件只写环境变量名。

```json
[
  {"name":"Kimi","api":"openAI","baseURL":"https://api.moonshot.ai/v1","model":"<视觉模型 ID>","keyEnvironment":"KIMI_API_KEY"},
  {"name":"Gemini","api":"openAI","baseURL":"https://generativelanguage.googleapis.com/v1beta/openai","model":"<视觉模型 ID>","keyEnvironment":"GEMINI_API_KEY"},
  {"name":"Claude","api":"anthropic","baseURL":"https://api.anthropic.com","model":"<视觉模型 ID>","keyEnvironment":"ANTHROPIC_API_KEY"},
  {"name":"GPT","api":"openAI","baseURL":"https://api.openai.com/v1","model":"<视觉模型 ID>","keyEnvironment":"OPENAI_API_KEY"}
]
```

```bash
scripts/eval-ai-restore.sh --live --providers build/verification/ai-eval/providers.json
```

该命令会将合成图片和 OCR 发送给配置中的服务，可能产生费用。报告写入 `build/verification/ai-eval/live/`，记录模型名称、模型 ID、得分、耗时与失败明细。换提示词可将之前的真模型报告复制到独立路径，再用 `--baseline` 比较同一批模型。

## 新增回归样本

1. 在 `pages` 新增一份原创页稿，给出供应商原始 `reply`，并独立写下 `text` 真值。第一条真值应是本样本内唯一的页标题，Mock 通过 OCR 标题识别请求，整本样本还通过标题锁定页序。
2. 在 `tags` 写出预期的最小标签数。空格表示连续的祖先路径，例如 `table tbody tr td`。在 `anchors` 选取必须定位的文本，可给 `region` 写归一化区域 `[minX,minY,maxX,maxY]`，原点为左下角。禁止出现在结果里的说明放入 `forbiddenText`。
3. 用 `cases` 引用页面 ID。常规页标为 `quality`。如果真实模型应看到的原稿与带噪回复不同，填写 `sourceHTML`。需要覆盖新的失败流程时，增加明确的失败位置、请求次数和恢复断言。
4. 跑常规评测并保留报告。用一项有意变坏的输入确认相关评分能失败。样本内容改变后重新建立实测基线。

## 基线发现与导出修复

基线 `eb9fd3d` 的完整离线评测为 15 Pass、1 Warn、4 Fail。表格和书页抽出的「青」「门」「龜」分别落在 U+2ED8、U+2ED4、U+2EF1。思源宋体的统一汉字和部首共用 glyph ID，WebKit 生成的 ToUnicode 可能选中部首。修复在 PDF 文字映射层使用 Unicode 17 的 CJK 部首补充等价表，原有康熙部首仍用 NFKC。PDF 墨迹与页框由原内容流绘制。[Unicode 等价统一汉字数据](https://www.unicode.org/Public/17.0.0/ucd/EquivalentUnifiedIdeograph.txt)

中英混排的 U+2014 原先通过思源宋体的简中 `locl` 查找替换为 U+2015 的字形，ToUnicode 随后回读为 U+2015。PDF 用字体在 U+2014 的限定范围内沿用原字形轮廓和字宽，字符映射则只包含 U+2014。输入原本就是 U+2015 的文本保留其码位。
