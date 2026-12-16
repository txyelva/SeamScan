# 书页版心和 OCR 离线验收原型

这些工具在 macOS 上复查已经导出的 PDF 和真书裁片。它们在 App 构建之外运行，使用系统 Vision、Core Graphics 和现有 ScanKit 导出器。Python 侧使用本机 OpenCV、NumPy、Pillow 和 PyObjC Vision/Quartz，另需 Poppler 的 `pdfimages` 与 `pdftotext`。用户 PDF、转写及结果只在本地忽略目录保存。

1. 用 `pdfimages -j` 抽取扫描件内嵌的 JPEG，选择五张 2875 × 4140 的主图。按实际抽取编号命名为 `scan-000.jpg`、`scan-001.jpg`、`scan-002.jpg`、`scan-007.jpg` 和 `scan-008.jpg`。同一输入目录还可附加历史样本。
2. 执行 `python3 Tools/BookTextCorners/geometry.py "$out" "$out"/pages/scan-*.jpg`，并在命令末尾附加历史书页路径。该命令输出之前及校正后的指标、对比图和坐标映射框。
3. 在 `$out/reference` 放置逐行转写的 `page-1.txt` 及 `page-2.txt`，再执行 `python3 Tools/BookTextCorners/accuracy.py "$out" "$fixtures"`。`$fixtures` 是两份用户导出 PDF 所在的目录。
4. 执行下面两条识别探针。记录的 `seconds` 均为本机的单次 Vision 用时。
5. 生成导出探针的 JSON 清单。每个页项填 `original`、`flattened`、`lines`、`inverseLines` 和 `terms`。图像使用全路径。文字行取自 `boxes/<name>-after.json` 的 `lines`，反向框取自 `boxes/<name>-inverse.json`，搜索词可为空数组。
6. 运行导出探针和报告脚本。

```sh
swift Tools/BookTextCorners/DocumentsProbe.swift \
  "$out"/pages/scan-{000,001}.jpg "$out"/candidate/scan-{000,001}.png \
  > "$out/documents-cgimage.jsonl"

mkdir -p "$out/filter-probe"
bash Tools/BookTextCorners/run-scan-kit-probe.sh FilterProbe "$out" \
  "$out/filter-probe" "$out"/pages/scan-{000,001}.jpg > "$out/filter-probe.jsonl"

bash Tools/BookTextCorners/run-scan-kit-probe.sh ExportProbe "$out" \
  "$out/export-manifest.json" "$out" > "$out/export-probe.log"

python3 Tools/BookTextCorners/summary.py "$out"
```

几何原型测量文字墨迹，保留过窄或复杂样本的输入。识别文档的 Swift 探针需要 macOS 26 或更新版本。上述证据需要分别和 iOS App 回归、Mac release 与真机结果核对。

## 原色 PDF 的同图对照

按正文内容配对原色和扫描 PDF。把原色内页提取到 `$controls/pages`，用几何探针生成同目录的 `geometry.json`、`candidate` 和初始 Vision 行框。准备本地 `cases.json`，每页提供 `raw`、`scan` 文件名干和两组归一化评分窗口。以 `[左, 右, 上, 下]` 记录 `raw_window`、`scan_window`，对应 `reference/window-N.txt` 的相同印刷行。

```sh
mkdir -p "$controls/native"
bash Tools/BookTextCorners/run-scan-kit-probe.sh RawColorProbe "$controls"   "$controls/native" "$controls"/pages/raw-*.jpg
python3 Tools/BookTextCorners/raw_controls.py "$out" "$controls"
```

`RawColorProbe` 使用当前 ScanKit 滤镜和变形实现。`raw_controls.py` 再量同图的倾角校正、缩小后复原、弱墨迹处理、模拟透字、语言和纠错开关。原始载体、逐行参考稿和测量 JSON 保留在本地忽略目录。
