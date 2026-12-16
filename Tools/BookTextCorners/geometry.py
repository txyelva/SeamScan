"""Prototype a text-derived inverse mesh without changing the App's scan path."""
from dataclasses import dataclass
from pathlib import Path
import json
import math
import sys
import time

import cv2
import numpy as np
from PIL import Image, ImageDraw

from vision import SCAN_LANGUAGES, cached

cv2.setNumThreads(1)
ANALYSIS_WIDTH = 1250


@dataclass
class Trace:
    sample_x: np.ndarray
    baseline: np.ndarray
    height: float
    span: tuple
    kind: str = "body"

    @property
    def y(self):
        return float(np.median(self.baseline))

    def at(self, x):
        return np.interp(x, self.sample_x, self.baseline)

    def metrics(self):
        slope, intercept = np.polyfit(self.sample_x, self.baseline, 1)
        residual = self.baseline - (slope * self.sample_x + intercept)
        return {
            "kind": self.kind,
            "angle": math.degrees(math.atan(slope)),
            "curvature": float(np.max(np.abs(residual)) / self.height),
            "left": self.span[0], "right": self.span[1], "y": self.y,
        }


def component_rectangles(image):
    gray = cv2.cvtColor(image, cv2.COLOR_BGR2GRAY)
    paper = cv2.GaussianBlur(gray, (0, 0), 8)
    ink = cv2.subtract(paper, gray) > 18
    _, _, stats, _ = cv2.connectedComponentsWithStats(ink.astype(np.uint8))
    x, y, w, h, area = stats[1:].T
    keep = (w >= 2) & (h >= 3) & (area >= 8) & (h <= 70) & (w <= h * 3)
    return np.stack((x[keep], y[keep], w[keep], h[keep]), axis=1)


def classify(lines, width, height):
    boxes = np.array([np.array(line["quad"]) * [width, height] for line in lines])
    if not len(boxes):
        return []
    widths = np.ptp(boxes[:, :, 0], axis=1)
    left = np.min(boxes[:, :, 0], axis=1)
    top = np.min(boxes[:, :, 1], axis=1)
    right = np.max(boxes[:, :, 0], axis=1)
    side_heights = (boxes[:, 3, 1] - boxes[:, 0, 1] + boxes[:, 2, 1] - boxes[:, 1, 1]) / 2
    typical = np.quantile(widths, .7)
    wide = (widths >= max(width * .28, typical * .75)) & (side_heights > width * .006)
    if np.count_nonzero(wide) < 5:
        return []
    body_height = np.median(side_heights[wide])
    x_left = np.quantile(left[wide], .25)
    x_right = np.quantile(right[wide], .75)
    first, last = np.min(top[wide]), np.max(top[wide])
    result = []
    for i, box in enumerate(boxes):
        in_block = first - body_height * .35 <= top[i] <= last + body_height * 2.7
        matches_column = left[i] >= x_left - typical * .15 and right[i] <= x_right + typical * .15
        kind = "other"
        if in_block and matches_column and side_heights[i] >= body_height * .58:
            kind = "body"
        # A slanted running head can have a tall axis-aligned Vision box.
        # Its small width and isolation at the outer rail provide separate evidence.
        near_rail = min(abs(left[i] - x_left), abs(right[i] - x_right)) < typical * .16
        separated = top[i] < first - body_height * 2.4 or top[i] > last + body_height * 3.2
        if not in_block and separated and widths[i] < typical * .44 and (
                side_heights[i] < body_height * .84 or near_rail):
            kind = "header" if top[i] < first else "footer"
        result.append((box, kind, max(5., side_heights[i])))
    return result


def fit_trace(rects, quad, kind, box_height):
    left, right = quad[:, 0].min(), quad[:, 0].max()
    if right - left < box_height * 1.45:
        return None
    center_x = rects[:, 0] + rects[:, 2] * .5
    center_y = rects[:, 1] + rects[:, 3] * .5
    left_mid, right_mid = (quad[0] + quad[3]) / 2, (quad[1] + quad[2]) / 2
    center = np.interp(center_x, [left_mid[0], right_mid[0]], [left_mid[1], right_mid[1]])
    is_margin = kind in ("header", "footer")
    minimum_height = box_height * (.27 if is_margin else .45)
    within = ((center_x >= left - box_height * .14) & (center_x <= right + box_height * .14)
              & (abs(center_y - center) <= box_height * .82)
              & (center_y >= quad[:, 1].min() - box_height * .16)
              & (center_y <= quad[:, 1].max() + box_height * .16)
              & (rects[:, 3] >= minimum_height) & (rects[:, 3] <= box_height * 1.34))
    if within.sum() < 4:
        return None
    glyphs = rects[within]
    cx = center_x[within]
    # Mixed Roman numerals and Chinese in a folio have different ink bottoms.
    # Fit the centers of the visible glyphs for those isolated bands.
    bottom = glyphs[:, 1] + glyphs[:, 3] * (.5 if is_margin else 1)
    points = np.column_stack((cx, bottom))
    if np.ptp(cx) < (right - left) * .49:
        return None
    degree = min(2 if is_margin else 3, len(points) // 4)
    for _ in range(3):
        fit = np.polynomial.Polynomial.fit(points[:, 0], points[:, 1], degree)
        residuals = np.abs(points[:, 1] - fit(points[:, 0]))
        good = residuals <= max(box_height * .14, np.median(residuals) * 2.8)
        if good.sum() < max(4, degree + 2) or good.all():
            break
        points = points[good]
    samples = np.linspace(max(left, min(points[:, 0])), min(right, max(points[:, 0])), 25)
    return Trace(samples, fit(samples), float(np.median(glyphs[:, 3])),
                 (float(np.min(glyphs[:, 0])), float(np.max(glyphs[:, 0] + glyphs[:, 2]))), kind)


def traces_for(image, lines):
    h, w = image.shape[:2]
    factor = min(1, ANALYSIS_WIDTH / w)
    sample = cv2.resize(image, None, fx=factor, fy=factor, interpolation=cv2.INTER_AREA)
    rects = component_rectangles(sample)
    return sorted((trace for quad, kind, height in classify(lines, sample.shape[1], sample.shape[0])
                   if (trace := fit_trace(rects, quad, kind, height)) is not None), key=lambda trace: trace.y), factor


def body_edges(body):
    if len(body) < 5:
        return None
    left, right = np.array([trace.span for trace in body]).T
    widths = right - left
    wide = widths >= np.quantile(widths, .75) * .88
    if np.count_nonzero(wide) < 5:
        return None
    ys = np.array([trace.y for trace in body])[wide]
    span = np.ptp(ys)
    if span <= 1:
        return None
    center = np.median(ys)

    def edge(values, anchor_quantile):
        values = values[wide]
        left_idx, right_idx = np.triu_indices(len(ys), k=1)
        dy = ys[right_idx] - ys[left_idx]
        dx = values[right_idx] - values[left_idx]
        distant = dy > span * .22
        slope = np.median(dx[distant] / dy[distant])
        intercept = np.quantile(values - slope * (ys - center), anchor_quantile)
        typical_height = np.median([row.height for row in body])
        inliers = np.abs(values - (slope * (ys - center) + intercept)) < typical_height * .7
        if inliers.sum() >= 4 and np.ptp(ys[inliers]) >= span * .5:
            slope, intercept = np.polyfit(ys[inliers] - center, values[inliers], 1)
            return float(slope), float(intercept)
        return float(slope), float(intercept)

    return center, edge(left, .18), edge(right, .80)


def flatten(image, traces, factor):
    h, w = image.shape[:2]
    body = [trace for trace in traces if trace.kind == "body"]
    rails = body_edges(body)
    if rails is None:
        return image, "insufficient text edge support", None
    body_height = np.median([trace.height for trace in body])
    anchors = [trace for trace in traces
               if trace.kind in ("body", "header", "footer") and trace.span[1] - trace.span[0] >= trace.height * 4]
    anchor_y = np.array([trace.y for trace in anchors])
    if len(anchor_y) < 5 or np.min(np.diff(anchor_y)) < body_height * .7:
        return image, "adjacent traces overlap", None
    x = np.arange(w, dtype=np.float32) * factor
    y = np.arange(h, dtype=np.float32) * factor
    center, (left_slope, left), (right_slope, right) = rails
    # Rails are extrapolated at most to the first and last body anchor. The
    # margins are pinned at the raster bounds so photographs are never cropped.
    level = np.clip(y, body[0].y, body[-1].y) - center
    source_left = left + left_slope * level
    source_right = right + right_slope * level
    width = right - left
    target_left = (x[-1] - width) / 2
    target_right = target_left + width
    if (np.min(source_left) < x[-1] * .02 or np.max(source_right) > x[-1] * .98
            or width < x[-1] * .27 or max(abs(left_slope), abs(right_slope)) > .16):
        return image, "unreliable text rails", None
    vertical_targets = np.r_[0, anchor_y, y[-1]]
    vertical_sources = np.vstack([np.zeros(w), *(trace.at(x) for trace in anchors),
                                  np.full(w, y[-1])])
    stretch = np.diff(vertical_sources, axis=0) / np.diff(vertical_targets)[:, None]
    if np.min(stretch) < .72 or np.max(stretch) > 1.28:
        return image, "trace mesh would compress or stretch adjacent lines", None
    if np.min(stretch[[0, -1]]) < .90:
        return image, "edge safety guard", None

    # Inverse mapping: expand X from the body rails, then sample the source Y
    # between adjacent measured baselines. Each header/footer has its own trace.
    xs = np.vstack([np.interp(x, [0, target_left, target_right, x[-1]],
                              [0, left_edge, right_edge, x[-1]])
                    for left_edge, right_edge in zip(source_left, source_right)]).astype(np.float32)
    ys = np.empty_like(xs)
    for i, (a, b) in enumerate(zip(vertical_targets, vertical_targets[1:])):
        indices = np.flatnonzero((y >= a) & ((y < b) if i + 2 < len(vertical_targets) else (y <= b)))
        for row in indices:
            blend = (y[row] - a) / (b - a)
            curve = vertical_sources[i] * (1 - blend) + vertical_sources[i + 1] * blend
            ys[row] = np.interp(xs[row], x, curve)
    xs /= factor
    ys /= factor
    output = cv2.remap(image, xs, ys, cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE)
    return output, "mesh applied", (xs, ys)


def source_quadrilateral(traces):
    body = [trace for trace in traces if trace.kind == "body"]
    rails = body_edges(body)
    if rails is None:
        return None
    center, left, right = rails
    points = []
    for row, (slope, intercept), top in ((body[0], left, True), (body[0], right, True),
                                         (body[-1], right, False), (body[-1], left, False)):
        x = intercept + slope * (row.y - center)
        points.append([x, float(row.at(x) - (row.height if top else 0))])
    return points


def bounds(points):
    return np.array([points.min(axis=0), points.max(axis=0)])


def map_line_boxes(lines, mesh):
    if mesh is None:
        return lines
    xs, ys = mesh
    height, width = xs.shape
    size = np.array([width, height])
    result = []
    for line in lines:
        quad = np.array(line["quad"])
        edges = np.vstack([np.linspace(a, b, 13) for a, b in zip(quad, np.roll(quad, -1, axis=0))])
        x_pixels, y_pixels = np.ascontiguousarray(edges * size, dtype=np.float32).T
        locations = [cv2.remap(grid, x_pixels.reshape(1, -1), y_pixels.reshape(1, -1),
                               cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE).ravel()
                     for grid in (xs, ys)]
        left_top, right_bottom = bounds(np.column_stack(locations) / size)
        left, top = left_top
        right, bottom = right_bottom
        result.append({**line, "quad": [[left, top], [right, top], [right, bottom], [left, bottom]]})
    return result


def match_line_boxes(original, mapped, size):
    # Match only independently recognized, unique strings on the same page.
    # The axis-aligned Vision envelopes themselves have measurement uncertainty.
    errors = []
    for line in mapped:
        if len(line["text"]) < 5:
            continue
        possible = [item for item in original if item["text"] == line["text"]]
        if len(possible) != 1:
            continue
        a, b = (bounds(np.array(item["quad"])) * size for item in (line, possible[0]))
        errors.append(float(np.max(np.abs(a - b))))
    return {"count": len(errors),
            "median_edge_error": float(np.median(errors)) if errors else None,
            "max_edge_error": max(errors, default=None)}


def summarize(traces):
    body = [trace for trace in traces if trace.kind == "body"]
    rows = [trace.metrics() for trace in traces]
    rails = body_edges(body)
    angles = [abs(row["angle"]) for row in rows if row["kind"] == "body"]
    return {
        "lines": rows, "body": len(body),
        "median_angle": float(np.median(angles)) if angles else None,
        "max_angle": max(angles, default=None),
        "max_bend": max((row["curvature"] for row in rows if row["kind"] == "body"), default=None),
        "left_angle": math.degrees(math.atan(rails[1][0])) if rails else None,
        "right_angle": math.degrees(math.atan(rails[2][0])) if rails else None,
        "header_angle": max((abs(row["angle"]) for row in rows if row["kind"] == "header"), default=None),
        "footer_angle": max((abs(row["angle"]) for row in rows if row["kind"] == "footer"), default=None),
    }


def compare(paths, output):
    row_width, cell_height = 1040, 420
    board = Image.new("RGB", (row_width, len(paths) * (cell_height + 28) + 38), "white")
    draw = ImageDraw.Draw(board)
    draw.text((24, 13), "SOURCE / TEXT BASELINE MESH PROTOTYPE", fill="black")
    results = {}
    for index, path in enumerate(paths):
        page_id = path.stem
        page = cv2.imread(str(path))
        lines = cached(path, SCAN_LANGUAGES, output / "boxes" / f"{page_id}.json")["lines"]
        before, factor = traces_for(page, lines)
        start = time.monotonic()
        candidate, status, mesh = flatten(page, before, factor)
        duration = time.monotonic() - start
        target = output / "candidate" / f"{page_id}.png"
        cv2.imwrite(str(target), candidate)
        if status == "mesh applied":
            new = cached(target, SCAN_LANGUAGES, output / "boxes" / f"{page_id}-after.json")["lines"]
            after, _ = traces_for(candidate, new)
        else:
            new = lines
            after = before
        mapped = map_line_boxes(new, mesh)
        (output / "boxes" / f"{page_id}-inverse.json").write_text(json.dumps(mapped, ensure_ascii=False))
        results[page_id] = {"status": status, "prototype_warp_ms": duration * 1000,
                            "before": summarize(before), "after": summarize(after),
                            "source_quad_analysis_px": source_quadrilateral(before),
                            "coordinate_audit": match_line_boxes(lines, mapped, page.shape[1::-1])}
        top = 37 + index * (cell_height + 28)
        draw.text((24, top), f"{page_id}  |  {status}", fill="black")
        for x_offset, raster, name in ((0, page, "Before"), (row_width//2, candidate, "After")):
            preview = Image.fromarray(cv2.cvtColor(raster, cv2.COLOR_BGR2RGB))
            preview.thumbnail((row_width//2 - 30, cell_height - 16))
            left = x_offset + (row_width//2 - preview.width)//2
            board.paste(preview, (left, top + 25))
            draw.text((x_offset + 24, top + 23), name, fill="black")
        print(page_id, status, summarize(before)["body"], summarize(after)["body"], flush=True)
        (output / "geometry.json").write_text(json.dumps(results, indent=2))
        board.crop((0, 0, row_width, top + cell_height + 27)).save(output / "compare-overview.jpg", quality=91)


if __name__ == "__main__":
    destination = Path(sys.argv[1])
    for directory in ("boxes", "candidate"):
        (destination / directory).mkdir(parents=True, exist_ok=True)
    compare([Path(path) for path in sys.argv[2:]], destination)
