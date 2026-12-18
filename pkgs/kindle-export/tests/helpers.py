from __future__ import annotations

import sqlite3
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

from kindle_export.model import CommandResult, OutputFormat

SCHEMA = """
CREATE TABLE books (id INTEGER PRIMARY KEY, title TEXT, path TEXT);
CREATE TABLE authors (id INTEGER PRIMARY KEY, name TEXT);
CREATE TABLE books_authors_link (id INTEGER PRIMARY KEY, book INTEGER, author INTEGER);
CREATE TABLE data (id INTEGER PRIMARY KEY, book INTEGER, format TEXT, name TEXT);
CREATE TABLE identifiers (id INTEGER PRIMARY KEY, book INTEGER, type TEXT, val TEXT);
"""


def make_library(root: Path, books: list[dict]) -> Path:
    """books: {id, title, authors: [..], formats: [..], asin?}"""
    root.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(root / "metadata.db")
    conn.executescript(SCHEMA)
    author_ids: dict[str, int] = {}
    for b in books:
        conn.execute("INSERT INTO books VALUES (?,?,?)", (b["id"], b["title"], f"A/{b['id']}"))
        for name in b.get("authors", []):
            aid = author_ids.setdefault(name, len(author_ids) + 1)
            conn.execute("INSERT OR IGNORE INTO authors VALUES (?,?)", (aid, name))
            conn.execute("INSERT INTO books_authors_link (book, author) VALUES (?,?)", (b["id"], aid))
        for fmt in b.get("formats", []):
            conn.execute("INSERT INTO data (book, format, name) VALUES (?,?,?)", (b["id"], fmt, "file"))
        if "asin" in b:
            conn.execute("INSERT INTO identifiers (book, type, val) VALUES (?,?,?)", (b["id"], "mobi-asin", b["asin"]))
    conn.commit()
    conn.close()
    return root


@dataclass
class FakeConverter:
    """behavior(fmt, target) -> (出力ファイルを作るか, 出力テキスト, タイムアウトか)"""

    behavior: Callable[[OutputFormat], tuple[bool, str, bool]]
    calls: list[OutputFormat] = field(default_factory=list)

    def convert(self, source: Path, target: Path, fmt: OutputFormat) -> CommandResult:
        self.calls.append(fmt)
        make, text, timed_out = self.behavior(fmt)
        if make:
            target.write_bytes(b"data-" + fmt.value.encode())
        return CommandResult(output=text, timed_out=timed_out)


CBZ_OK = lambda fmt: (True, "Converted book images to CBZ file", False)  # noqa: E731
NOT_FIXED = lambda fmt: (fmt.value == "epub", "ERROR: Book format does not support CBZ conversion - must be image based fixed-layout", False)  # noqa: E731
BOTH_FAIL = lambda fmt: (False, "ERROR: Book format does not support CBZ conversion\nboom", False)  # noqa: E731
