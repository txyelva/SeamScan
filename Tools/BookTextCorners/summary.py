"""Write the two quantitative Markdown reports from the captured evidence."""
from pathlib import Path
import json
import re
import subprocess
import sys

import numpy as np

from accuracy import BODY_BOTTOM, BODY_TOP, clean, score

USER_PAGES = {"scan-000": "用户页 1", "scan-001": "用户页 2", "scan-002": "用户页 3",
              "scan-007": "用户页 4", "scan-008": "用户页 5"}


def paired(before, after, key):
    def format_value(value):
        return "—" if value is None else f"{value:.3f}"
    return f"{format_value(before[key])} → {format_value(after[key])}"


def geometry_report(output):
    records = json.loads((output / "geometry.json").read_text())
    rows = [
        "# 版心几何实测",
        "",
        "改前为用户 Build 10 PDF 的内嵌显示图及历史真书成品或裁片。改后为离线版心原型的输出。正文基线由 Vision 文字框内的墨迹连通块拟合，改后重新识别并提取墨迹。没有测到的指标记为「—」。",
        "",
        "竖直误差为长行起止包络相对竖直的角度，带符号。弯曲为拟合基线相对拟合直线的最大偏离除以连通块中位字高。页眉以混合字号的字符中心拟合。少于五条可靠长行、复杂多栏或边缘不可靠时保留输入。",
        "",
        "| 样本 | 正文拟合行数 | 倾角中位 ° | 最大倾角 ° | 最大弯曲／字高 | 行首竖直误差 ° | 行尾竖直误差 ° | 页眉最大 ° | 页脚最大 ° | 原型结果 |",
        "|---|---:|---:|---:|---:|---:|---:|---:|---:|---|",
    ]
    fields = ("median_angle", "max_angle", "max_bend", "left_angle", "right_angle", "header_angle", "footer_angle")
    status = {"mesh applied": "校正", "insufficient text edge support": "长行证据不足",
              "adjacent traces overlap": "相邻轨迹重叠", "unreliable text rails": "行首行尾边界不可靠",
              "trace mesh would compress or stretch adjacent lines": "相邻行距形变过大",
              "edge safety guard": "保护窄页边"}
    for name, data in records.items():
        before, after = data["before"], data["after"]
        cells = [USER_PAGES.get(name, name), f"{before['body']} → {after['body']}",
                 *(paired(before, after, field) for field in fields), status[data["status"]]]
        rows.append("| " + " | ".join(cells) + " |")

    chosen = [records[name] for name in USER_PAGES]
    user_angles = sum(item["after"]["max_angle"] <= .3 for item in chosen)
    user_bends = sum(item["after"]["max_bend"] <= .15 for item in chosen)
    times = [item["prototype_warp_ms"] for item in chosen]
    rows += [
        "",
        f"用户样本中，最大残余倾角 ≤ 0.3° 的为 {user_angles}/5 页，最大弯曲 ≤ 0.15 的为 {user_bends}/5 页。",
        "历史样本里只有通过保护条件的页执行校正。无可靠水平正文的样本以及纸边保护回退，均不能计为达到目标。",
        "页脚在这批样本里没有稳定测量值。短页眉中罗马数字、装饰符和中文的墨迹高度不同，残余角度为估计值。",
        "",
        "## 位置与耗时",
        "",
        "| 用户页 | 独立 OCR 确认的同行数 | 行框边缘误差中位 / 最大 px | 原型重采样 ms |",
        "|---|---:|---:|---:|",
    ]
    for name, data in zip(USER_PAGES.values(), chosen):
        audit = data["coordinate_audit"]
        rows.append(f"| {name} | {audit['count']} | {audit['median_edge_error']:.2f} / "
                    f"{audit['max_edge_error']:.2f} | {data['prototype_warp_ms']:.0f} |")
    rows += [
        "",
        "行框误差比较压平图行框经反映射后的包络与未压平图上的独立识别包络，只统计同页唯一且两个结果逐字相同的行。此项包含 Vision 行框波动。",
        f"五张 2875 × 4140 页的 Python/OpenCV 重采样实测 {min(times):.0f}–{max(times):.0f} ms。"
        "该区间排除分析、OCR、解码、编解码和 PDF 生成。ScanKit Mac release 和现有内存门槛待测。",
        "像素级原始数据包括每页各行的倾角、弯曲、起止点、版心四角、回退原因和坐标审计，见 `geometry.json`。",
        "",
    ]
    (output / "metrics.md").write_text("\n".join(rows))


def candidate_pdf_score(output, name, page, expected):
    raw = subprocess.check_output([
        "pdftotext", "-raw", "-nopgbrk", "-f", str(page), "-l", str(page),
        str(output / f"{name}.pdf"), "-"
    ], text=True)
    initial = "我" if page == 1 else "问题时"
    start = raw.index(initial)
    body = re.sub(r"\n\s*[·•]\s*\d+\s*[·•]\s*$", "", raw[start:])
    return score(expected, clean(body))


def accuracy_report(output):
    records = json.loads((output / "accuracy.json").read_text())
    probe_path = output / "documents-cgimage.jsonl"
    docs = [json.loads(line) for line in probe_path.read_text().splitlines()]
    filters = [json.loads(line) for line in (output / "filter-probe.jsonl").read_text().splitlines()]
    refs = [(output / "reference" / f"page-{index}.txt").read_text().splitlines() for index in (1, 2)]
    for index, page in enumerate((1, 2)):
        baseline = records[str(page)]
        expected = clean("".join(refs[index]))
        for filename in ("scan-prototype-flattened", "reflow-prototype"):
            baseline[filename] = candidate_pdf_score(output, filename, page, expected)
        for row in docs:
            if row["file"][5:8] != f"{index:03d}":
                continue
            stage = "display" if row["file"].endswith(".jpg") else "flat"
            lines = sorted([item for item in row["lines"]
                            if BODY_TOP[index] <= item["centerY"] <= BODY_BOTTOM[index]],
                           key=lambda item: item["centerY"])
            value = score(expected, clean("".join(item["text"] for item in lines)))
            if len(lines) == len(refs[index]):
                first = 2 if page == 2 else 0
                value["clear"] = score(clean("".join(refs[index][first:])),
                                       clean("".join(item["text"] for item in lines[first:])))
            baseline[f"{stage}-{row['request']}"] = {**value, "seconds": row["seconds"]}
        for row in filters:
            if row["file"][5:8] != f"{index:03d}":
                continue
            lines = sorted([item for item in row["lines"]
                            if BODY_TOP[index] <= item["centerY"] <= BODY_BOTTOM[index]],
                           key=lambda item: item["centerY"])
            baseline[f"filter-{row['recognizer']}-{row['filter']}"] = score(
                expected, clean("".join(item["text"] for item in lines))
            )

    methods = [
        ("scan-original", "Build 10 扫描件 PDF 文字层"),
        ("reflow-ebook", "Build 10 重排 PDF 文字"),
        ("scan-prototype-flattened", "原型展平图 → 现有扫描件 PDF 导出器"),
        ("reflow-prototype", "原型展平图 → 现有重排 PDF 导出器"),
        ("display-color-hans-en", "原显示图彩色 · 简中 + 英语"),
        ("display-color-hans-hant-en", "原显示图彩色 · 简中 + 繁中 + 英语"),
        ("display-color-hans", "原显示图彩色 · 仅简中"),
        ("display-gray-hans", "原显示图灰度 · 全尺寸"),
        ("display-binary-hans", "原显示图灰度 · Otsu 硬二值"),
        ("display-half-hans", "原显示图灰度 · 宽高各减半"),
        ("flat-color-hans", "原型展平彩色 · 全尺寸"),
        ("flat-gray-hans", "原型展平灰度 · 全尺寸"),
        ("flat-gray-hans-retry", "原型展平灰度 · 加低置信行 2× 重识"),
        ("flat-gray-hans-body-region", "原型展平灰度 · 正文独立裁区"),
        ("display-RecognizeTextRequest", "原显示彩色 · Swift Text"),
        ("display-RecognizeDocumentsRequest", "原显示彩色 · Swift Documents"),
        ("display-VNRecognizeTextRequest", "原显示彩色 · Swift 调用旧 VNText"),
        ("flat-RecognizeTextRequest", "原型展平彩色 · Swift Text"),
        ("flat-RecognizeDocumentsRequest", "原型展平彩色 · Swift Documents"),
        ("flat-VNRecognizeTextRequest", "原型展平彩色 · Swift 调用旧 VNText"),
    ]
    rows = [
        "# 两页中文 OCR 准确率",
        "",
        "基准来自 PDF 内嵌扫描图的逐行目视转写。第 1、2 页正文分别 355、616 字符，已核对标点。"
        "第 2 页上方两行有可见运动模糊，清晰行另报后 21 行。去空白，保留所有标点及简繁差异。"
        "这份参考稿由本任务根据图像逐行转写，尚缺真人逐字复核。标题、边栏页眉和页码未计入正文 CER。",
        "",
        "Build 10 及候选 PDF 使用 Poppler 的原始提取顺序，包含 PDF 阅读顺序的影响。"
        "像素矩阵以本机 Vision 旧 API 的 revision 3 测试。Swift 两请求在同一个探针里读取相同 CGImage。"
        "像素对照未使用云端 OCR、生成式纠错或网络查询。",
        "",
        "| 路径 | 第 1 页 CER（错字 / 字符） | 第 2 页 CER（错字 / 字符） | 第 2 页清晰行 CER | 第 1 页「的」错漏 | 第 2 页「的」错漏 |",
        "|---|---:|---:|---:|---:|---:|",
    ]
    for name, label in methods:
        a, b = (records[str(page)][name] for page in (1, 2))
        cells = [label, *(f"{v['cer']:.2%}（{v['errors']}/{v['reference_characters']}）" for v in (a, b)),
                 f"{b['clear']['cer']:.2%}" if "clear" in b else "—",
                 *(f"{sum(v['de_errors'].values())}/{v['de_reference']}" for v in (a, b))]
        rows.append("| " + " | ".join(cells) + " |")
    rows += [
        "",
        "## 当前扫描滤镜和 JPEG 重放",
        "",
        "以 PDF 显示图为起点，用当前 `CoreImageEnhancer` 再应用滤镜，并按文库相同的默认质量 0.9 写入 JPEG。"
        "同一 JPEG 分别交给产品现有扫描和重排识别器。原色对照仅重新编码。原始照片和 Build 10 临时 JPEG 未提供。",
        "",
        "| 识别器 | 滤镜 | 第 1 页 CER | 第 2 页 CER | 第 2 页「的」错漏 |",
        "|---|---|---:|---:|---:|",
    ]
    filter_labels = {"original": "原色", "enhanced": "扫描件", "grayscale": "灰度", "blackWhite": "黑白"}
    for recognizer in ("ScanKit", "ReflowOCR"):
        for filter_name, label in filter_labels.items():
            a, b = (records[str(page)][f"filter-{recognizer}-{filter_name}"] for page in (1, 2))
            rows.append(f"| {recognizer} | {label} | {a['cer']:.2%} | {b['cer']:.2%} | "
                        f"{sum(b['de_errors'].values())}/{b['de_reference']} |")
    rows += [
        "",
        "## 观测",
        "",
        "- 在同一全尺寸彩色图上增减 `zh-Hant`，两页正文识别字符串逐字相同。Build 10 扫描件第 2 页含「約」；Swift 探针在仅用 `zh-Hans` 的候选图上也可产出「約」。因此语言列表的作用尚未证实。",
        "- 第 2 页灰度 3.08%，硬二值 6.98%，减半 2.76%。第 1 页两个变体均为 1.13%。说明过硬的二值化在模糊页的风险明显，减半并未一致变差。Build 10 端内识别的真实临时 JPEG 不在两份 PDF 里，因果归属仍缺原始输入。",
        "- 灰度展平后，对置信度低于 0.75 的单行放大 2×。仅当返回单行、置信度提高且长度变化在 25% 内才替换。第 2 页有替换且 CER 下降，但仍有「的」错漏。",
        "- 单独裁页眉重识保留为单独试验结果。重排 PDF 用现有布局器，将后四页的运行页眉留在 header，未进入 paragraphs。第 1 页的「推荐序一」被现有规则当作 header，章节标题与署名仍需要单独的版式验证。",
        "- Swift 两种请求在各自四次同图对照中正文一致。此结果来自 macOS，iOS 26 模拟器与真机均待补。具体耗时及全部行保留在 `documents-cgimage.jsonl`。",
        "- PDF 证据包括压平开关两份扫描件及一份重排产物。详细页眉角色、错漏和探针日志见 `reflow-roles.json`、`accuracy-complete.json`、`export-probe.log`。",
        "",
    ]
    (output / "accuracy-complete.json").write_text(json.dumps(records, ensure_ascii=False, indent=2))
    (output / "ocr-accuracy.md").write_text("\n".join(rows))


if __name__ == "__main__":
    destination = Path(sys.argv[1])
    geometry_report(destination)
    accuracy_report(destination)
