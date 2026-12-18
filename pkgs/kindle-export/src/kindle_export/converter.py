"""変換コマンド (calibre-debug の KFX Input) の実行。差し替え可能にここへ閉じ込める。"""

from __future__ import annotations

import subprocess
from pathlib import Path
from typing import Protocol

from kindle_export.model import CommandResult, OutputFormat

CONVERT_TIMEOUT_SECONDS = 15 * 60
CALIBRE_DEBUG = "calibre-debug"
_FORMAT_FLAGS = {OutputFormat.CBZ: "-z", OutputFormat.EPUB: "-e"}


class Converter(Protocol):
    def convert(self, source: Path, target: Path, fmt: OutputFormat) -> CommandResult:
        """source (.kfx) を target へ変換する。成否は呼び出し側が出力ファイルで判定する。"""
        ...


class CalibreConverter:
    def convert(self, source: Path, target: Path, fmt: OutputFormat) -> CommandResult:
        cmd = [CALIBRE_DEBUG, "-r", "KFX Input", "--", _FORMAT_FLAGS[fmt], str(source), str(target)]
        try:
            proc = subprocess.run(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                errors="replace",
                timeout=CONVERT_TIMEOUT_SECONDS,
            )
        except subprocess.TimeoutExpired as exc:
            partial = exc.stdout if isinstance(exc.stdout, str) else ""
            return CommandResult(output=partial, timed_out=True)
        return CommandResult(output=proc.stdout, timed_out=False)
