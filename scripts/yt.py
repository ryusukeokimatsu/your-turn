#!/usr/bin/env python3
"""YOUR TURN!!! 統合 CLI エントリポイント（Python 3.9+ 標準ライブラリ専用）。"""
import os
import sys

sys.dont_write_bytecode = True

_SCRIPTS_DIR = os.path.dirname(os.path.realpath(__file__))
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from yt.cli import main  # noqa: E402

if __name__ == "__main__":
    sys.exit(main())
