"""kindle-export の CLI。"""

from __future__ import annotations

import argparse
import shutil
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Sequence

from kindle_export import library
from kindle_export.converter import CALIBRE_DEBUG, CalibreConverter, Converter
from kindle_export.exporter import (
    OutputDirs,
    Report,
    already_exported,
    export_book,
    find_uncollected,
)
from kindle_export.model import (
    Book,
    Classification,
    ConversionFailed,
    Convertible,
    Destination,
    DrmFailed,
    Exported,
    OutOfScope,
    SkippedExisting,
)
from kindle_export.naming import assign_stems

DEFAULT_LIBRARY = Path("~/calibre library").expanduser()
DEFAULT_ARCHIVE_DIR = Path("~/kindle-work/archived_kfx").expanduser()
DEFAULT_BOOKS_DIR = Path("/mnt/tanabe-media/Books")
DEFAULT_COMICS_DIR = Path("/mnt/tanabe-media/Comics")

EXIT_OK = 0
EXIT_USAGE = 2


@dataclass(frozen=True)
class Options:
    library: Path
    archive_dir: Path
    dirs: OutputDirs
    limit: int | None
    dry_run: bool


def _parse(argv: Sequence[str] | None) -> Options:
    p = argparse.ArgumentParser(
        prog="kindle-export",
        description="calibre ライブラリの Kindle (KFX) 本を EPUB / CBZ に変換して NAS へ書き出す。",
    )
    p.add_argument("--library", type=Path, default=DEFAULT_LIBRARY, help=f"calibre ライブラリ (既定: {DEFAULT_LIBRARY})")
    p.add_argument("--archive-dir", type=Path, default=DEFAULT_ARCHIVE_DIR, help=f"kfx-zip のアーカイブ置き場 (既定: {DEFAULT_ARCHIVE_DIR})")
    p.add_argument("--books-dir", type=Path, default=DEFAULT_BOOKS_DIR, help=f"EPUB の出力先 (既定: {DEFAULT_BOOKS_DIR})")
    p.add_argument("--comics-dir", type=Path, default=DEFAULT_COMICS_DIR, help=f"CBZ の出力先 (既定: {DEFAULT_COMICS_DIR})")
    p.add_argument("--limit", type=int, default=None, metavar="N", help="新規に変換する冊数の上限 (スキップ分は数えない)")
    p.add_argument("--dry-run", action="store_true", help="変換も書き込みもせず、対象と出力予定の語幹だけを表示する")
    a = p.parse_args(argv)
    if a.limit is not None and a.limit < 0:
        p.error("--limit は 0 以上で指定する")
    return Options(a.library, a.archive_dir, OutputDirs(a.books_dir, a.comics_dir), a.limit, a.dry_run)


def validate(opts: Options) -> list[str]:
    errors: list[str] = []
    if not (opts.library / library.METADATA_DB).is_file():
        errors.append(f"ライブラリが見つからない: {opts.library / library.METADATA_DB}")
    for label, d in (("Books", opts.dirs.books), ("Comics", opts.dirs.comics)):
        if not d.is_dir():
            errors.append(f"{label} の出力先ディレクトリが無い (NAS 未マウントの可能性): {d}")
    if shutil.which(CALIBRE_DEBUG) is None:
        errors.append(f"{CALIBRE_DEBUG} が PATH に無い")
    return errors


def _reached_limit(limit: int | None, attempted: int) -> bool:
    return limit is not None and attempted >= limit


def _dry_run_line(n: int, total: int, stem: str, skipped: bool) -> str:
    state = "スキップ (既存)" if skipped else "変換対象 (Books / Comics は変換後に決まる)"
    return f"[{n}/{total}] {stem} → {state}"


def _run_dry(opts: Options, classified: list[Classification], stems: dict[int, str]) -> None:
    total = sum(1 for c in classified if isinstance(c, Convertible))
    n = 0
    planned = 0
    for c in classified:
        if isinstance(c, Convertible):
            n += 1
            stem = stems[c.book.calibre_id]
            skipped = already_exported(opts.dirs, stem)
            if not skipped:
                if _reached_limit(opts.limit, planned):
                    break
                planned += 1
            print(_dry_run_line(n, total, stem, skipped))
        elif isinstance(c, DrmFailed):
            print(f"[-] {c.book.title} → DRM 解除失敗 (KFX-ZIP のみ)")


def _run_export(
    opts: Options, items: list[Convertible], stems: dict[int, str], converter: Converter
) -> tuple[list[tuple[Book, Exported]], int, list[tuple[Book, ConversionFailed]]]:
    exported: list[tuple[Book, Exported]] = []
    failed: list[tuple[Book, ConversionFailed]] = []
    skipped = 0
    attempted = 0
    for n, item in enumerate(items, 1):
        stem = stems[item.book.calibre_id]
        if not already_exported(opts.dirs, stem):
            if _reached_limit(opts.limit, attempted):
                break
            attempted += 1
        result = export_book(item, stem, opts.dirs, converter)
        if isinstance(result, Exported):
            exported.append((item.book, result))
            print(f"[{n}/{len(items)}] {stem} → {result.destination.value}", flush=True)
        elif isinstance(result, SkippedExisting):
            skipped += 1
            print(f"[{n}/{len(items)}] {stem} → スキップ (既存)", flush=True)
        else:
            failed.append((item.book, result))
            print(f"[{n}/{len(items)}] {stem} → 変換失敗", flush=True)
    return exported, skipped, failed


def print_report(report: Report) -> None:
    books = sum(1 for _, e in report.exported if e.destination is Destination.BOOKS)
    comics = len(report.exported) - books
    print("\n== サマリ ==")
    print(f"書き出し: {len(report.exported)} 冊 (Books {books} / Comics {comics})")
    print(f"スキップ (既存): {report.skipped} 冊")
    print(f"対象外 (KFX なし): {report.out_of_scope} 冊")
    print(f"変換失敗: {len(report.failed)} 冊")
    for _, f in report.failed:
        reason = f.reason.replace("\n", "\n      ")
        print(f"  - {f.stem}\n      {reason}")
    print(f"DRM 解除失敗 (KFX-ZIP のみ): {len(report.drm_failed)} 冊")
    for d in report.drm_failed:
        print(f"  - {d.book.title}")
    print(f"未取り込み (アーカイブにあるがライブラリに無い ASIN): {len(report.uncollected)} 件")
    for asin in report.uncollected:
        print(f"  - {asin}")


def main(argv: Sequence[str] | None = None, converter: Converter | None = None) -> int:
    opts = _parse(argv)
    errors = validate(opts)
    if errors:
        for e in errors:
            print(f"エラー: {e}", file=sys.stderr)
        return EXIT_USAGE
    books = library.read_books(opts.library)
    classified = [library.classify(opts.library, b) for b in books]
    items = [c for c in classified if isinstance(c, Convertible)]
    stems = assign_stems([i.book for i in items])
    drm_failed = tuple(c for c in classified if isinstance(c, DrmFailed))
    out_of_scope = sum(1 for c in classified if isinstance(c, OutOfScope))
    uncollected = find_uncollected(opts.archive_dir, library.library_asins(opts.library))
    if opts.dry_run:
        _run_dry(opts, classified, stems)
        print(f"\n対象外: {out_of_scope} 冊 / 未取り込み: {len(uncollected)} 件")
        return EXIT_OK
    exported, skipped, failed = _run_export(opts, items, stems, converter or CalibreConverter())
    report = Report(tuple(exported), skipped, tuple(failed), drm_failed, out_of_scope, uncollected)
    print_report(report)
    return report.exit_code
