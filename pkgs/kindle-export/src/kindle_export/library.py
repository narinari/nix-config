"""calibre ライブラリ (metadata.db) の読み取り専用アクセスと分類。"""

from __future__ import annotations

import sqlite3
from pathlib import Path
from urllib.parse import quote

from kindle_export.model import (
    Asin,
    Book,
    Classification,
    Convertible,
    DrmFailed,
    Identity,
    NoAsin,
    OutOfScope,
)

ASIN_IDENTIFIER_TYPE = "mobi-asin"
KFX_FORMAT = "KFX"
KFX_ZIP_FORMAT = "KFX-ZIP"
METADATA_DB = "metadata.db"


def _connect_readonly(db_path: Path) -> sqlite3.Connection:
    uri = f"file:{quote(str(db_path))}?mode=ro"
    return sqlite3.connect(uri, uri=True)


def _authors(conn: sqlite3.Connection, book_id: int) -> tuple[str, ...]:
    rows = conn.execute(
        "SELECT a.name FROM books_authors_link l JOIN authors a ON a.id = l.author "
        "WHERE l.book = ? ORDER BY l.id",
        (book_id,),
    ).fetchall()
    return tuple(name.replace("|", ",") for (name,) in rows)


def _identity(conn: sqlite3.Connection, book_id: int) -> Identity:
    row = conn.execute(
        "SELECT val FROM identifiers WHERE book = ? AND type = ?",
        (book_id, ASIN_IDENTIFIER_TYPE),
    ).fetchone()
    return Asin(row[0]) if row else NoAsin()


def read_books(library: Path) -> list[Book]:
    conn = _connect_readonly(library / METADATA_DB)
    try:
        rows = conn.execute("SELECT id, title, path FROM books ORDER BY id").fetchall()
        return [
            Book(
                calibre_id=book_id,
                title=title,
                authors=_authors(conn, book_id),
                identity=_identity(conn, book_id),
                rel_path=path,
                formats=tuple(
                    (fmt.upper(), name)
                    for fmt, name in conn.execute(
                        "SELECT format, name FROM data WHERE book = ? ORDER BY id",
                        (book_id,),
                    )
                ),
            )
            for book_id, title, path in rows
        ]
    finally:
        conn.close()


def library_asins(library: Path) -> frozenset[str]:
    conn = _connect_readonly(library / METADATA_DB)
    try:
        rows = conn.execute(
            "SELECT val FROM identifiers WHERE type = ?", (ASIN_IDENTIFIER_TYPE,)
        ).fetchall()
        return frozenset(val for (val,) in rows)
    finally:
        conn.close()


def classify(library: Path, book: Book) -> Classification:
    names = dict(book.formats)
    if KFX_FORMAT in names:
        return Convertible(book, library / book.rel_path / f"{names[KFX_FORMAT]}.kfx")
    if KFX_ZIP_FORMAT in names:
        return DrmFailed(book)
    return OutOfScope(book)
