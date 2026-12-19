#!/usr/bin/env python3
"""Checks AppStore/listing.md against App Store Connect's length limits."""
import pathlib, re, sys

LIMITS = {"名称": 30, "Name": 30, "副标题": 30, "Subtitle": 30, "推广文本": 170,
          "Promotional text": 170, "关键词": 100, "Keywords": 100, "描述": 4000, "Description": 4000}
text = (pathlib.Path(__file__).parent.parent / "AppStore/listing.md").read_text()
failed = False
for section in re.split(r"\n## ", text)[1:]:
    lang = section.splitlines()[0]
    for m in re.finditer(r"\*\*([^*]+)\*\*\s*(?:[（(][^\n]*[)）])?\n(.*?)(?=\n\*\*|\n---|\Z)", section, re.S):
        field, body = m.group(1).strip(), m.group(2).strip()
        if field not in LIMITS:
            continue
        # Keywords are counted in bytes to be safe with CJK text.
        n = len(body.encode()) if field in ("关键词", "Keywords") else len(body)
        ok = n <= LIMITS[field]
        failed |= not ok
        print(f"{'ok ' if ok else 'TOO LONG'} {lang:<18} {field:<18} {n:>5} / {LIMITS[field]}")
sys.exit(1 if failed else 0)
