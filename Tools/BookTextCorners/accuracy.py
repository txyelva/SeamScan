"""Compare PDF extraction and offline Vision variants to local visual transcripts."""
from collections import Counter
from pathlib import Path
import json
import re
import subprocess
import sys

import cv2
import numpy as np

from vision import REFLOW_LANGUAGES, SCAN_LANGUAGES, SIMPLIFIED, cached

cv2.setNumThreads(1)

# Body windows are annotated on the two source rasters for this evaluation.
# The prototype keeps the vertical anchors in their original bands.
BODY_TOP = (.40, .13)
BODY_BOTTOM = (.91, .91)
DESIGNATED_TRADITIONAL = set("約樓轄書飛經驗創領區資體處話識國進與為對裡網過連設強應現讓")


def clean(text):
    return "".join(text.split())


def score(expected, actual):
    table = np.zeros((len(expected) + 1, len(actual) + 1), dtype=np.int32)
    table[:, 0] = np.arange(len(expected) + 1)
    table[0, :] = np.arange(len(actual) + 1)
    for i, a in enumerate(expected, 1):
        for j, b in enumerate(actual, 1):
            table[i, j] = min(table[i - 1, j - 1] + (a != b), table[i - 1, j] + 1, table[i, j - 1] + 1)
    i, j = len(expected), len(actual)
    changes = Counter()
    while i or j:
        if i and j and table[i, j] == table[i-1, j-1] + (expected[i-1] != actual[j-1]):
            a, b = expected[i-1], actual[j-1]
            if a == "的" and a != b:
                changes[b] += 1
            i, j = i - 1, j - 1
        elif i and table[i, j] == table[i-1, j] + 1:
            if expected[i-1] == "的":
                changes["<deleted>"] += 1
            i -= 1
        else:
            j -= 1
    return {"errors": int(table[-1, -1]), "reference_characters": len(expected),
            "cer": float(table[-1, -1] / len(expected)), "de_errors": dict(changes),
            "de_reference": expected.count("的"),
            "traditional_samples": dict(Counter(c for c in actual if c in DESIGNATED_TRADITIONAL))}


def line_center(line):
    return np.mean(line["quad"], axis=0)


def body_lines(lines, index):
    return [line for line in sorted(lines, key=lambda line: line_center(line)[1])
            if BODY_TOP[index] <= line_center(line)[1] <= BODY_BOTTOM[index]]


def to_text(lines):
    return clean("".join(line["text"] for line in lines))


def score_lines(reference_lines, lines, page_index):
    result = score(clean("".join(reference_lines)), to_text(lines))
    # The first two rows on page 2 visibly blur at the left edge. Only compare
    # the corresponding clear rows when Vision returned all source rows.
    if len(lines) == len(reference_lines):
        first_clear = 2 if page_index == 1 else 0
        expected = clean("".join(reference_lines[first_clear:]))
        result["clear"] = score(expected, to_text(lines[first_clear:]))
    return result


def pdf_body(pdf, page, baseline):
    text = subprocess.check_output([
        "pdftotext", "-raw", "-nopgbrk", "-f", str(page), "-l", str(page), str(pdf), "-"
    ], text=True)
    if page == 1:
        return clean(text[text.index("我"):])
    if baseline == "scan-original":
        # Raw reading order may place pieces of row 2 before row 1. Preserve
        # those pieces and remove only the visible running head.
        text = re.sub(r"^Vill \*4 不拘\s*一\s*樓\s*", "", text, count=1)
    else:
        text = text[text.index("问题时"):]
    return clean(re.sub(r"\n\s*[·•]\s*\d+\s*[·•]\s*$", "", text))


def save_variant(folder, name, image):
    path = folder / f"{name}.png"
    cv2.imwrite(str(path), image)
    return path


def retry(lines, image, directory, tag):
    h, w = image.shape[:2]
    result = []
    changes = 0
    for i, line in enumerate(lines):
        if line["confidence"] >= .75:
            result.append(line)
            continue
        corners = np.array(line["quad"]) * [w, h]
        left, top = np.floor(corners.min(axis=0)).astype(int)
        right, bottom = np.ceil(corners.max(axis=0)).astype(int)
        padding = max(2, (bottom - top) // 6)
        crop = image[max(0, top-padding):min(h, bottom+padding),
                     max(0, left-padding):min(w, right+padding)]
        crop = cv2.resize(crop, None, fx=2, fy=2, interpolation=cv2.INTER_CUBIC)
        name = f"{tag}-retry-{i:02d}"
        path = save_variant(directory, name, crop)
        candidates = cached(path, SIMPLIFIED, directory / f"{name}.json")["lines"]
        if (len(candidates) == 1 and candidates[0]["confidence"] > line["confidence"]
                and .75 <= len(candidates[0]["text"]) / max(1, len(line["text"])) <= 1.25):
            result.append({**line, "text": candidates[0]["text"]})
            changes += 1
        else:
            result.append(line)
    return result, changes


def evaluate(output, fixture_dir):
    directory = output / "ocr-variants"
    directory.mkdir(exist_ok=True)
    result = {}
    for index, stem in enumerate(("scan-000", "scan-001")):
        page = index + 1
        reference_lines = (output / "reference" / f"page-{page}.txt").read_text().splitlines()
        reference = clean("".join(reference_lines))
        metrics = {}
        for name in ("scan-original", "reflow-ebook"):
            actual = pdf_body(fixture_dir / f"{name}.pdf", page, name)
            metrics[name] = score(reference, actual)
        original = output / "pages" / f"{stem}.jpg"
        flattened = output / "candidate" / f"{stem}.png"
        uncurved = cv2.imread(str(flattened))
        source = cv2.imread(str(original))
        gray = cv2.cvtColor(source, cv2.COLOR_BGR2GRAY)
        _, binary = cv2.threshold(gray, 0, 255, cv2.THRESH_BINARY | cv2.THRESH_OTSU)
        flatgray = cv2.cvtColor(uncurved, cv2.COLOR_BGR2GRAY)
        variants = [
            ("display-color-hans-en", original, SCAN_LANGUAGES),
            ("display-color-hans-hant-en", original, REFLOW_LANGUAGES),
            ("display-color-hans", original, SIMPLIFIED),
            ("display-gray-hans", save_variant(directory, f"{stem}-gray", gray), SIMPLIFIED),
            ("display-binary-hans", save_variant(directory, f"{stem}-binary", binary), SIMPLIFIED),
            ("display-half-hans", save_variant(directory, f"{stem}-half",
                cv2.resize(gray, None, fx=.5, fy=.5, interpolation=cv2.INTER_AREA)), SIMPLIFIED),
            ("flat-color-hans", flattened, SIMPLIFIED),
            ("flat-gray-hans", save_variant(directory, f"{stem}-flat-gray", flatgray), SIMPLIFIED),
        ]
        for name, path, languages in variants:
            tag = f"{stem}-{name}"
            recognized = cached(path, languages, directory / f"{tag}.json")
            lines = body_lines(recognized["lines"], index)
            metrics[name] = {**score_lines(reference_lines, lines, index), "seconds": recognized["seconds"],
                             "lines": len(lines)}
            if name == "flat-gray-hans":
                retried, count = retry(lines, flatgray, directory, tag)
                metrics["flat-gray-hans-retry"] = {
                    **score_lines(reference_lines, retried, index), "replacements": count
                }
        height = flatgray.shape[0]
        top = int(height * BODY_TOP[index])
        bottom = int(height * BODY_BOTTOM[index])
        body_path = save_variant(directory, f"{stem}-body", flatgray[top:bottom])
        body = cached(body_path, SIMPLIFIED, directory / f"{stem}-body.json")["lines"]
        metrics["flat-gray-hans-body-region"] = score(reference, to_text(sorted(body, key=lambda l: line_center(l)[1])))
        if index == 1:
            header_path = save_variant(directory, f"{stem}-header", flatgray[int(height*.075):top])
            header = cached(header_path, SIMPLIFIED, directory / f"{stem}-header.json")["lines"]
            metrics["header_separate"] = {"lines": [line["text"] for line in header]}
        result[str(page)] = metrics
        print("page", page, [(name, round(metric["cer"] * 100, 2)) for name, metric in metrics.items()
                             if "cer" in metric], flush=True)
    (output / "accuracy.json").write_text(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    evaluate(Path(sys.argv[1]), Path(sys.argv[2]))
