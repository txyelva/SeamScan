"""Run local Vision revision 3 and cache line boxes for the book-page evaluation.

Run with the host's Python and PyObjC Vision/Quartz bindings. App targets have no
dependency on these bindings. Box points are normalized and use a top-left origin.
"""
import hashlib
import json
from pathlib import Path
import sys
import time

import objc
import Quartz
import Vision
from Foundation import NSArray, NSDictionary, NSURL

SIMPLIFIED = ("zh-Hans",)
SCAN_LANGUAGES = ("zh-Hans", "en-US")
REFLOW_LANGUAGES = ("zh-Hans", "zh-Hant", "en-US")


def recognize(path, languages, correction=True):
    with objc.autorelease_pool():
        url = NSURL.fileURLWithPath_(str(path.resolve()))
        source = Quartz.CGImageSourceCreateWithURL(url, None)
        image = Quartz.CGImageSourceCreateImageAtIndex(source, 0, None)
        if image is None:
            raise ValueError(f"Cannot open {path}")
        request = Vision.VNRecognizeTextRequest.alloc().init()
        request.setRevision_(3)
        request.setRecognitionLevel_(Vision.VNRequestTextRecognitionLevelAccurate)
        request.setRecognitionLanguages_(list(languages))
        request.setUsesLanguageCorrection_(correction)
        handler = Vision.VNImageRequestHandler.alloc().initWithCGImage_options_(
            image, NSDictionary.dictionary()
        )
        start = time.monotonic()
        success, error = handler.performRequests_error_(
            NSArray.arrayWithObject_(request), None
        )
        if not success:
            raise RuntimeError(str(error))
        duration = time.monotonic() - start
        lines = []
        for observation in request.results():
            candidates = observation.topCandidates_(1)
            if not candidates:
                continue
            candidate = candidates[0]
            corners = (
                observation.topLeft(), observation.topRight(),
                observation.bottomRight(), observation.bottomLeft()
            )
            lines.append({
                "text": str(candidate.string()),
                "confidence": float(candidate.confidence()),
                "quad": [[float(point.x), 1 - float(point.y)] for point in corners],
            })
        return {"seconds": duration, "lines": lines}


def cached(path, languages, output, correction=True):
    identity = {"sha256": hashlib.sha256(path.read_bytes()).hexdigest(), "languages": list(languages),
                "language_correction": correction}
    if output.exists():
        result = json.loads(output.read_text())
        if result.get("input") == identity:
            return result
    result = recognize(path, languages, correction)
    result["input"] = identity
    output.write_text(json.dumps(result, ensure_ascii=False, indent=2))
    return result


if __name__ == "__main__":
    output = Path(sys.argv[1])
    output.mkdir(parents=True, exist_ok=True)
    for filename in sys.argv[2:]:
        path = Path(filename)
        result = cached(path, SCAN_LANGUAGES, output / f"{path.stem}.json")
        print(path.stem, len(result["lines"]), round(result["seconds"], 2), flush=True)
