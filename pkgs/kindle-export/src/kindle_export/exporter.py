"""1 冊ごとの変換・配置と全体の実行。"""

from __future__ import annotations

import os
import shutil
import tempfile
from dataclasses import dataclass
from pathlib import Path

from kindle_export.converter import CONVERT_TIMEOUT_SECONDS, Converter
from kindle_export.model import (
    Book,
    BookResult,
    CommandResult,
    ConversionFailed,
    Convertible,
    Destination,
    DrmFailed,
    Exported,
    OutputFormat,
    SkippedExisting,
)

NOT_FIXED_LAYOUT_MARKER = "does not support CBZ conversion"
FAILURE_TAIL_LINES = 5
PART_SUFFIX = ".part"
EXIT_FAILURES = 1


@dataclass(frozen=True)
class OutputDirs:
    books: Path
    comics: Path

    def target(self, stem: str, destination: Destination) -> Path:
        if destination is Destination.COMICS:
            return self.comics / f"{stem}.cbz"
        return self.books / f"{stem}.epub"


def already_exported(dirs: OutputDirs, stem: str) -> bool:
    return any(dirs.target(stem, d).exists() for d in Destination)


def _tail(result: CommandResult) -> str:
    lines = [ln for ln in result.output.splitlines() if ln.strip()]
    return "\n".join(lines[-FAILURE_TAIL_LINES:])


def _failure_reason(result: CommandResult, label: str) -> str:
    if result.timed_out:
        return f"{label}: タイムアウト ({CONVERT_TIMEOUT_SECONDS // 60} 分)"
    return f"{label}: 出力ファイルができなかった\n{_tail(result)}"


def _produced(path: Path) -> bool:
    return path.is_file() and path.stat().st_size > 0


def place(produced: Path, final: Path) -> None:
    """`.part` にコピーしてから最終名へ rename する。失敗時は `.part` を残さない。"""
    if final.exists():
        raise FileExistsError(str(final))
    part = final.with_name(final.name + PART_SUFFIX)
    try:
        shutil.copyfile(produced, part)
        os.replace(part, final)
    except BaseException:
        part.unlink(missing_ok=True)
        raise


def _convert_in(work: Path, item: Convertible, converter: Converter) -> tuple[Destination, Path] | str:
    """変換して (配置先, 出力ファイル) を返す。失敗時は理由の文字列。"""
    cbz = work / "out.cbz"
    result = converter.convert(item.kfx_path, cbz, OutputFormat.CBZ)
    if _produced(cbz):
        return Destination.COMICS, cbz
    if result.timed_out or NOT_FIXED_LAYOUT_MARKER not in result.output:
        return _failure_reason(result, "CBZ 変換")
    epub = work / "out.epub"
    result = converter.convert(item.kfx_path, epub, OutputFormat.EPUB)
    if _produced(epub):
        return Destination.BOOKS, epub
    return _failure_reason(result, "EPUB 変換")


def export_book(item: Convertible, stem: str, dirs: OutputDirs, converter: Converter) -> BookResult:
    if already_exported(dirs, stem):
        return SkippedExisting(stem)
    with tempfile.TemporaryDirectory(prefix="kindle-export-") as tmp:
        outcome = _convert_in(Path(tmp), item, converter)
        if isinstance(outcome, str):
            return ConversionFailed(stem, outcome)
        destination, produced = outcome
        try:
            place(produced, dirs.target(stem, destination))
        except OSError as exc:
            return ConversionFailed(stem, f"NAS への配置に失敗: {exc}")
    return Exported(stem, destination)


def find_uncollected(archive_dir: Path, library_asins: frozenset[str]) -> tuple[str, ...]:
    """アーカイブにあるがライブラリに無い ASIN。archive_dir が無ければ空。"""
    if not archive_dir.is_dir():
        return ()
    suffix = "_EBOK.kfx-zip"
    found = {p.name[: -len(suffix)] for p in archive_dir.iterdir() if p.name.endswith(suffix)}
    return tuple(sorted(found - library_asins))


@dataclass(frozen=True)
class Report:
    exported: tuple[tuple[Book, Exported], ...]
    skipped: int
    failed: tuple[tuple[Book, ConversionFailed], ...]
    drm_failed: tuple[DrmFailed, ...]
    out_of_scope: int
    uncollected: tuple[str, ...]

    @property
    def exit_code(self) -> int:
        return EXIT_FAILURES if self.failed or self.drm_failed else 0
