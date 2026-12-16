#!/usr/bin/env python3
"""Scan the Git index, or all locally reachable history. Never echo matching text."""
import argparse
import collections
import os
import re
import subprocess
import sys
import zlib
from pathlib import Path


def git(*args):
    return subprocess.check_output(["git", *args])


def rules():
    patterns = {
        "email": r"[\w.+-]{1,64}@[a-z0-9.-]+\.[a-z]{2,}\b",
        "local-path": r"/(?:Users|home|Volumes)/[^/\s]+/|/private/var/[f]olders/|[a-z]:\\Users\\",
        "private-ip": r"(?<![.\d])(?:192\.168|10\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01]))(?:\.\d{1,3}){2}\b",
        "signing": r"\bDEVELOPMENT_TEAM\b[\s:=\"']+[a-z\d]{10}\b|Apple (?:Development|Distribution): [^\n]+?\([A-Z0-9]{10}\)",
        "private-link": r"gist\.github(?:usercontent)?\.com/|https?://[^\s/\"<>]+:[^\s/\"<>]+@|https?://[^\s]+[?&](?:access_token|api_key|signature|auth_token|token|x-amz-signature)=[^\s&]{6,}",
        "credential": (
            r"-----BEGIN [^-\n]*PRIVATE KEY-----|\b(?:sk-[a-z0-9_-]{18,}|AIza[\w-]{30,}|gh[pousr]_[a-z0-9]{20,}|"
            r"github_pat_\w{19,}|AKIA[A-Z0-9]{16}|xox[bp]-[\w-]{20,}|eyJ[\w-]+\.[\w-]{12,}\.[\w-]{8,})|"
            r"(?:api[_-]?key|token|password|secret|bearer)[\"']?\s*[:= ]\s*[\"']?[a-z\d+/_=-]{22,}"
        ),
    }
    terms = [s.strip() for s in os.environ.get("SCANSEW_PRIVATE_TERMS", "").splitlines() if s.strip()]
    if terms:
        patterns["local-identifier"] = "|".join(map(re.escape, terms))
    return {k: re.compile(v, re.I | re.ASCII) for k, v in patterns.items()}


def objects(history):
    if history:
        for line in git("rev-list", "--objects", "--all").splitlines():
            oid, _, path = line.partition(b" ")
            yield oid, path
    else:
        for item in git("ls-files", "--stage", "-z").split(b"\0"):
            if item:
                meta, path = item.split(b"\t", 1)
                mode, oid, stage = meta.split()
                if stage != b"0" or mode == b"160000":
                    raise SystemExit("请先解决索引冲突，子模块需单独检查。")
                yield oid, path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--history", action="store_true", help="只汇总本地可达历史，含提交身份")
    args = parser.parse_args()
    os.chdir(Path(__file__).resolve().parents[1])
    patterns = rules()
    hits = collections.Counter()
    counts = collections.Counter()
    with subprocess.Popen(["git", "cat-file", "--batch"], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        for oid, path in objects(args.history):
            proc.stdin.write(oid + b"\n")
            proc.stdin.flush()
            _, kind, size = proc.stdout.readline().split()
            raw = proc.stdout.read(int(size))
            if proc.stdout.read(1) != b"\n":
                raise RuntimeError("Git 对象读取不完整")
            if kind not in (b"blob", b"commit", b"tag"):
                continue
            counts[kind.decode()] += 1
            name = path.decode(errors="replace")
            if re.search(r"(^|/)(Signing\.local\.xcconfig|\.env(?:\..+)?|[^/]+\.(p8|p12|mobileprovision|provisionprofile|cer|pem|key|keychain(?:-db)?))$", name, re.I):
                hits["private-file"] += 1
            if path.endswith(b".ttf.deflate"):
                raw = zlib.decompress(raw[4:], -15)
            text = raw.decode("utf-8", errors="replace")
            if b"\0" in raw[:1024]:
                text = text.replace("\0", "")
            for category, pattern in patterns.items():
                match = pattern.search(name + "\n" + text)
                if match:
                    hits[category] += 1
                    if not args.history:
                        line = text.count("\n", 0, max(0, match.start() - len(name) - 1)) + 1
                        print(f"{oid[:10].decode()} L{line} {category}")
        proc.stdin.close()
        if proc.wait():
            raise RuntimeError("Git 对象扫描未完成")
    print("历史" if args.history else "索引", dict(counts), "命中", dict(hits))
    return int(bool(hits))


if __name__ == "__main__":
    sys.exit(main())
