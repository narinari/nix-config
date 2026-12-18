"""ドメイン型。状態は frozen dataclass と Enum の直和で表す。"""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
from pathlib import Path


@dataclass(frozen=True)
class Asin:
    value: str


@dataclass(frozen=True)
class NoAsin:
    pass


Identity = Asin | NoAsin


@dataclass(frozen=True)
class Book:
    calibre_id: int
    title: str
    authors: tuple[str, ...]
    identity: Identity
    rel_path: str
    formats: tuple[tuple[str, str], ...]  # (FORMAT 大文字, ファイル語幹)


@dataclass(frozen=True)
class Convertible:
    book: Book
    kfx_path: Path


@dataclass(frozen=True)
class DrmFailed:
    book: Book


@dataclass(frozen=True)
class OutOfScope:
    book: Book


Classification = Convertible | DrmFailed | OutOfScope


class Destination(Enum):
    BOOKS = "Books"
    COMICS = "Comics"


class OutputFormat(Enum):
    CBZ = "cbz"
    EPUB = "epub"


@dataclass(frozen=True)
class CommandResult:
    """変換コマンドの実行結果。終了コードは当てにならないので持たない。"""

    output: str
    timed_out: bool


# --- 1 冊ごとの処理結果 (直和型) ---


@dataclass(frozen=True)
class Exported:
    stem: str
    destination: Destination


@dataclass(frozen=True)
class SkippedExisting:
    stem: str


@dataclass(frozen=True)
class ConversionFailed:
    stem: str
    reason: str


BookResult = Exported | SkippedExisting | ConversionFailed
