"""Same-source controls for the original-color PDF and OCR.

The case file contains sample names and manually verified normalized scoring
windows. It is local evidence and is separate from these reusable transforms.
"""
import json
from pathlib import Path
import sys

import cv2
import numpy as np

from accuracy import clean, score
from vision import REFLOW_LANGUAGES, SCAN_LANGUAGES, SIMPLIFIED, cached

cv2.setNumThreads(1)


def write(directory, name, image):
    path = directory / f"{name}.png"
    if not cv2.imwrite(str(path), image):
        raise OSError(f"Cannot write {path}")
    return path


def reduce_faint_ink(image):
    gray = cv2.cvtColor(image, cv2.COLOR_BGR2GRAY)
    # Keep dark strokes and the immediately adjacent antialiased pixels.
    # Faint strokes far from that support may include both show-through and weak front ink.
    paper = cv2.morphologyEx(gray, cv2.MORPH_CLOSE, cv2.getStructuringElement(cv2.MORPH_RECT, (25, 25)))
    darkness = cv2.subtract(paper, gray)
    near_dark = cv2.dilate((darkness >= 50).astype(np.uint8),
                          cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (9, 9))) > 0
    faint = (~near_dark) & (darkness >= 5) & (darkness <= 32)
    rgb_boost = np.where(faint, darkness, 0)
    result = cv2.add(image, np.repeat(rgb_boost[..., None], 3, axis=2))
    return result, float(faint.mean())


def image_controls(output, page, geometry):
    raw = output / "pages" / f"{page}.jpg"
    images = output / "variants"
    images.mkdir(exist_ok=True)
    raster = cv2.imread(str(raw))
    h, w = raster.shape[:2]
    half = cv2.resize(raster, (w // 2, h // 2), interpolation=cv2.INTER_AREA)
    clean_paper, affected = reduce_faint_ink(raster)
    flat_paper, _ = reduce_faint_ink(cv2.imread(str(output / "candidate" / f"{page}.png")))
    angles = [row["angle"] for row in geometry["before"]["lines"] if row["kind"] == "body"]
    angle = float(np.median(angles))
    rotation = cv2.getRotationMatrix2D((w / 2, h / 2), angle, 1)
    leveled = cv2.warpAffine(raster, rotation, (w, h), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE)
    sources = {
        "raw": raw,
        "flat-prototype": output / "candidate" / f"{page}.png",
        "deskew": write(images, f"{page}-deskew", leveled),
        "gray-only": write(images, f"{page}-gray-only", cv2.cvtColor(raster, cv2.COLOR_BGR2GRAY)),
        "half": write(images, f"{page}-half", half),
        "half-restored": write(images, f"{page}-half-restored",
                               cv2.resize(half, (w, h), interpolation=cv2.INTER_CUBIC)),
        "faint-control": write(images, f"{page}-faint", clean_paper),
        "flat-faint-control": write(images, f"{page}-flat-faint", flat_paper),
    }
    if page == "raw-002":
        # Preserve the raster size and main page pixels. Only hide the obvious facing page.
        isolated = raster.copy()
        isolated[:, int(w * .84):] = 245
        sources["neighbor-masked"] = write(images, f"{page}-neighbor-masked", isolated)
    return sources, affected, angle


def box_center(line):
    return np.mean(line["quad"], axis=0)


def ghost_controls(source, reverse, directory, page):
    raster = cv2.imread(str(source))
    back = cv2.imread(str(reverse), cv2.IMREAD_GRAYSCALE)
    back = cv2.resize(cv2.flip(back, 1), raster.shape[1::-1], interpolation=cv2.INTER_AREA)
    ink = np.clip((225 - back.astype(np.float32)) / 175, 0, 1)
    ink = cv2.GaussianBlur(ink, (0, 0), sigmaX=1.8)
    front_gray = cv2.cvtColor(raster, cv2.COLOR_BGR2GRAY)
    light = np.clip((front_gray.astype(np.float32) - 165) / 70, 0, 1)
    # Both control and overlay are re-encoded losslessly from the same pixels.
    yield "ghost-0", write(directory, f"{page}-ghost-0", raster)
    for strength in (12, 24):
        shade = (ink * light * strength).round().astype(np.uint8)
        ghosted = cv2.subtract(raster, np.repeat(shade[..., None], 3, axis=2))
        label = f"ghost-{strength}"
        yield label, write(directory, f"{page}-{label}", ghosted)


def measured_window(lines, window):
    x0, x1, y0, y1 = window
    items = [(box_center(line), line) for line in lines]
    inside = [(center, line) for center, line in items
              if x0 <= center[0] <= x1 and y0 <= center[1] <= y1]
    # Use the observed page's vertical reading order. The range endpoints are
    # placed between printed source rows and held fixed within each transform family.
    return [line for _, line in sorted(inside, key=lambda pair: (pair[0][1], pair[0][0]))]


def evaluate(result, reference, window):
    selected = measured_window(result["lines"], window)
    text = clean("".join(line["text"] for line in selected))
    return {**score(reference, text), "observations": len(selected), "text": text,
            "seconds": result["seconds"]}


def run(base, output):
    cases = json.loads((output / "cases.json").read_text())
    geometry = json.loads((output / "geometry.json").read_text())
    metrics = {}
    controls = output / "control-boxes"
    controls.mkdir(exist_ok=True)
    for index, case in enumerate(cases, 1):
        page = case["raw"]
        reference = clean((output / "reference" / f"window-{index}.txt").read_text())
        sources, faint_fraction, deskew = image_controls(output, page, geometry[page])
        sources["paired-scan"] = base / "pages" / f"{case['scan']}.jpg"
        opposite = cases[index % len(cases)]
        reverse = base / "pages" / f"{opposite['scan']}.jpg"
        sources.update(ghost_controls(sources["paired-scan"], reverse, output / "variants", page))
        for label in ("enhanced", "gray", "bw", "native-flat", "enhanced-native-flat", "jpeg90"):
            ext = "jpg" if label == "jpeg90" else "png"
            path = output / "native" / f"{page}-{label}.{ext}"
            if path.exists():
                sources[label] = path
        variants = {key: (value, SIMPLIFIED, True) for key, value in sources.items()}
        for label, languages, correction in (
            ("raw-hans-en", SCAN_LANGUAGES, True),
            ("raw-hans-hant-en", REFLOW_LANGUAGES, True),
            ("raw-no-correction", SIMPLIFIED, False),
            ("raw-hant-en-no-correction", REFLOW_LANGUAGES, False),
        ):
            variants[label] = sources["raw"], languages, correction
        page_results = {}
        for name, (image, languages, correction) in variants.items():
            value = cached(image, languages, controls / f"{page}-{name}.json", correction)
            window = case["scan_window"] if name == "paired-scan" or name.startswith("ghost-") else case["raw_window"]
            override = case.get("windows", {}).get(name)
            page_results[name] = evaluate(value, reference, override or window)
        metrics[page] = {"variants": page_results, "faint_fraction": faint_fraction,
                         "deskew_angle": deskew, "geometry": geometry[page]["status"]}
        (output / "controls-metrics.json").write_text(json.dumps(metrics, ensure_ascii=False, indent=2))
        print(page, [(key, round(value["cer"] * 100, 2), value["observations"])
                     for key, value in page_results.items()], flush=True)


if __name__ == "__main__":
    run(Path(sys.argv[1]), Path(sys.argv[2]))
