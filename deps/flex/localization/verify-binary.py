#!/usr/bin/env python3
"""Verify that the localized FLEX UI strings made it into the packaged dylib."""
import sys
from pathlib import Path

MARKERS = ("点选位置的视图控制器", "完整层级", "关闭全部", "文件管理")

if len(sys.argv) != 2:
    sys.exit("Usage: verify-binary.py libbhFLEX.dylib")
binary = Path(sys.argv[1])
content = binary.read_bytes()
missing = [
    marker for marker in MARKERS
    if not any(marker.encode(encoding) in content
               for encoding in ("utf-8", "utf-16-le", "utf-16-be"))
]
if missing:
    sys.exit(f"FLEX localization missing in {binary}: {', '.join(missing)}")
print(f"FLEX Simplified Chinese markers verified: {binary}")
