"""`python3 -m yt` 用エントリポイント。"""
import sys

sys.dont_write_bytecode = True

from yt.cli import main  # noqa: E402

if __name__ == "__main__":
    sys.exit(main())
