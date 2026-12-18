import sqlite3

import pytest

from kindle_export import library
from kindle_export.cli import main
from kindle_export.model import Asin, Convertible, DrmFailed, OutOfScope

from helpers import BOTH_FAIL, CBZ_OK, NOT_FIXED, FakeConverter, make_library


@pytest.fixture(autouse=True)
def fake_calibre_on_path(tmp_path, monkeypatch):
    bindir = tmp_path / "bin"
    bindir.mkdir()
    exe = bindir / "calibre-debug"
    exe.write_text("#!/bin/sh\n")
    exe.chmod(0o755)
    monkeypatch.setenv("PATH", str(bindir))


def _env(tmp_path, books):
    lib = make_library(tmp_path / "lib", books)
    (tmp_path / "Books").mkdir()
    (tmp_path / "Comics").mkdir()
    (tmp_path / "archive").mkdir()
    return [
        "--library", str(lib),
        "--archive-dir", str(tmp_path / "archive"),
        "--books-dir", str(tmp_path / "Books"),
        "--comics-dir", str(tmp_path / "Comics"),
    ]


KFX = {"id": 1, "title": "漫画", "authors": ["著者|名"], "formats": ["KFX"], "asin": "B01"}


def test_classification_distinguishes_kfx_kfxzip_and_neither(tmp_path):
    lib = make_library(tmp_path / "l", [
        {"id": 1, "title": "a", "formats": ["KFX", "KFX-ZIP"]},
        {"id": 2, "title": "b", "formats": ["KFX-ZIP"]},
        {"id": 3, "title": "c", "formats": ["EPUB"]},
    ])
    got = [library.classify(lib, b) for b in library.read_books(lib)]
    assert [type(g) for g in got] == [Convertible, DrmFailed, OutOfScope]


def test_authors_keep_link_order_and_pipe_becomes_comma(tmp_path):
    lib = make_library(tmp_path / "l", [{"id": 1, "title": "t", "authors": ["山田|太郎", "B"], "formats": []}])
    assert library.read_books(lib)[0].authors == ("山田,太郎", "B")


def test_asin_is_read_from_identifiers(tmp_path):
    lib = make_library(tmp_path / "l", [{"id": 1, "title": "t", "formats": [], "asin": "B9"}])
    assert library.read_books(lib)[0].identity == Asin("B9")


def test_library_path_with_spaces_opens_read_only(tmp_path):
    lib = make_library(tmp_path / "calibre library", [{"id": 1, "title": "t", "formats": []}])
    assert len(library.read_books(lib)) == 1
    with pytest.raises(sqlite3.OperationalError):
        c = library._connect_readonly(lib / "metadata.db")
        c.execute("INSERT INTO books VALUES (9,'x','y')")


def test_cbz_success_goes_to_comics(tmp_path, capsys):
    args = _env(tmp_path, [KFX])
    rc = main(args, converter=FakeConverter(CBZ_OK))
    assert rc == 0
    assert (tmp_path / "Comics" / "[著者,名] 漫画.cbz").read_bytes() == b"data-cbz"
    assert "→ Comics" in capsys.readouterr().out


def test_not_fixed_layout_falls_back_to_epub_in_books(tmp_path):
    args = _env(tmp_path, [KFX])
    conv = FakeConverter(NOT_FIXED)
    rc = main(args, converter=conv)
    assert rc == 0
    assert [f.value for f in conv.calls] == ["cbz", "epub"]
    assert (tmp_path / "Books" / "[著者,名] 漫画.epub").exists()


def test_both_failing_records_failure_leaves_no_part_and_exits_1(tmp_path, capsys):
    args = _env(tmp_path, [KFX])
    rc = main(args, converter=FakeConverter(BOTH_FAIL))
    assert rc == 1
    assert list(tmp_path.rglob("*.part")) == []
    assert list((tmp_path / "Books").iterdir()) == []
    assert "boom" in capsys.readouterr().out


def test_other_cbz_failure_does_not_try_epub(tmp_path):
    args = _env(tmp_path, [KFX])
    conv = FakeConverter(lambda fmt: (False, "weird error", False))
    assert main(args, converter=conv) == 1
    assert [f.value for f in conv.calls] == ["cbz"]


def test_timeout_is_recorded_as_failure(tmp_path, capsys):
    args = _env(tmp_path, [KFX])
    rc = main(args, converter=FakeConverter(lambda fmt: (False, "", True)))
    assert rc == 1
    assert "タイムアウト" in capsys.readouterr().out


def test_existing_output_in_either_dir_is_skipped_and_not_overwritten(tmp_path):
    args = _env(tmp_path, [KFX])
    existing = tmp_path / "Books" / "[著者,名] 漫画.epub"
    existing.write_bytes(b"old")
    conv = FakeConverter(CBZ_OK)
    assert main(args, converter=conv) == 0
    assert conv.calls == []
    assert existing.read_bytes() == b"old"
    assert not (tmp_path / "Comics" / "[著者,名] 漫画.cbz").exists()


def test_colliding_stems_get_asin_suffix(tmp_path):
    books = [
        {"id": 1, "title": "同名", "formats": ["KFX"], "asin": "B01"},
        {"id": 2, "title": "同名", "formats": ["KFX"]},
    ]
    args = _env(tmp_path, books)
    main(args, converter=FakeConverter(CBZ_OK))
    names = sorted(p.name for p in (tmp_path / "Comics").iterdir())
    assert names == ["[不明] 同名 [B01].cbz", "[不明] 同名 [id2].cbz"]


def test_limit_counts_only_new_conversions_not_skips(tmp_path):
    books = [{"id": i, "title": f"t{i}", "formats": ["KFX"]} for i in (1, 2, 3, 4)]
    args = _env(tmp_path, books)
    (tmp_path / "Comics" / "[不明] t1.cbz").write_bytes(b"x")
    main(args + ["--limit", "2"], converter=FakeConverter(CBZ_OK))
    names = sorted(p.name for p in (tmp_path / "Comics").iterdir())
    assert names == ["[不明] t1.cbz", "[不明] t2.cbz", "[不明] t3.cbz"]


def test_dry_run_writes_nothing_and_calls_no_converter(tmp_path, capsys):
    args = _env(tmp_path, [KFX, {"id": 2, "title": "z", "formats": ["KFX-ZIP"]}])
    conv = FakeConverter(CBZ_OK)
    rc = main(args + ["--dry-run"], converter=conv)
    out = capsys.readouterr().out
    assert rc == 0
    assert conv.calls == []
    assert list((tmp_path / "Comics").iterdir()) == []
    assert "[著者,名] 漫画" in out and "DRM 解除失敗" in out


def test_drm_failed_book_gives_exit_1_and_is_reported(tmp_path, capsys):
    args = _env(tmp_path, [{"id": 1, "title": "鍵なし", "formats": ["KFX-ZIP"]}])
    assert main(args, converter=FakeConverter(CBZ_OK)) == 1
    assert "鍵なし" in capsys.readouterr().out


def test_uncollected_asins_are_reported(tmp_path, capsys):
    args = _env(tmp_path, [KFX])
    (tmp_path / "archive" / "B01_EBOK.kfx-zip").write_bytes(b"")
    (tmp_path / "archive" / "B99_EBOK.kfx-zip").write_bytes(b"")
    main(args, converter=FakeConverter(CBZ_OK))
    out = capsys.readouterr().out
    assert "B99" in out and "- B01" not in out


def test_missing_archive_dir_is_not_an_error(tmp_path):
    args = _env(tmp_path, [KFX])
    (tmp_path / "archive").rmdir()
    assert main(args, converter=FakeConverter(CBZ_OK)) == 0


def test_all_success_exits_0(tmp_path):
    assert main(_env(tmp_path, [KFX]), converter=FakeConverter(CBZ_OK)) == 0


def test_missing_nas_dir_exits_2_without_creating_it(tmp_path, capsys):
    args = _env(tmp_path, [KFX])
    (tmp_path / "Books").rmdir()
    assert main(args, converter=FakeConverter(CBZ_OK)) == 2
    assert not (tmp_path / "Books").exists()
    assert "NAS" in capsys.readouterr().err


def test_missing_metadata_db_exits_2(tmp_path):
    args = _env(tmp_path, [KFX])
    (tmp_path / "lib" / "metadata.db").unlink()
    assert main(args, converter=FakeConverter(CBZ_OK)) == 2


def test_missing_calibre_debug_exits_2(tmp_path, monkeypatch):
    args = _env(tmp_path, [KFX])
    monkeypatch.setenv("PATH", str(tmp_path / "nothing"))
    assert main(args, converter=FakeConverter(CBZ_OK)) == 2


def test_dry_run_honors_limit_for_new_conversions(tmp_path, capsys):
    books = [{"id": i, "title": f"t{i}", "formats": ["KFX"]} for i in (1, 2, 3)]
    args = _env(tmp_path, books)
    main(args + ["--dry-run", "--limit", "1"], converter=FakeConverter(CBZ_OK))
    out = capsys.readouterr().out
    assert "t1" in out and "t2" not in out
