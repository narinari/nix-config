"""出力ファイル名 (語幹) の規則。"""

from __future__ import annotations

from collections import Counter

from kindle_export.model import Asin, Book

UNKNOWN_AUTHOR = "不明"
AUTHOR_SEPARATOR = " & "
MAX_STEM_LENGTH = 200

_FULLWIDTH = str.maketrans(
    {
        "/": "／",
        "\\": "＼",
        ":": "：",
        "*": "＊",
        "?": "？",
        '"': "＂",
        "<": "＜",
        ">": "＞",
        "|": "｜",
    }
)


def _is_control(ch: str) -> bool:
    return ord(ch) < 0x20 or 0x7F <= ord(ch) <= 0x9F


def sanitize(text: str) -> str:
    replaced = text.translate(_FULLWIDTH)
    cleaned = "".join(ch for ch in replaced if not _is_control(ch))
    return cleaned.strip().rstrip(".").strip()


def base_stem(book: Book) -> str:
    authors = AUTHOR_SEPARATOR.join(book.authors) if book.authors else UNKNOWN_AUTHOR
    return sanitize(f"[{authors}] {book.title}")[:MAX_STEM_LENGTH]


def _suffix(book: Book) -> str:
    if isinstance(book.identity, Asin):
        return f" [{book.identity.value}]"
    return f" [id{book.calibre_id}]"


def assign_stems(books: list[Book]) -> dict[int, str]:
    """calibre id -> 語幹。語幹が衝突する本は全冊に識別子を付ける。"""
    bases = {b.calibre_id: base_stem(b) for b in books}
    counts = Counter(bases.values())
    return {
        b.calibre_id: bases[b.calibre_id] + (_suffix(b) if counts[bases[b.calibre_id]] > 1 else "")
        for b in books
    }
