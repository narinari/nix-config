from kindle_export.model import Asin, Book, NoAsin
from kindle_export.naming import MAX_STEM_LENGTH, assign_stems, base_stem


def _book(i=1, title="T", authors=("A",), asin=None) -> Book:
    return Book(i, title, tuple(authors), Asin(asin) if asin else NoAsin(), "p", ())


def test_multiple_authors_are_joined_with_ampersand():
    assert base_stem(_book(authors=("甲", "乙"))) == "[甲 & 乙] T"


def test_missing_author_becomes_unknown():
    assert base_stem(_book(authors=())) == "[不明] T"


def test_forbidden_characters_become_fullwidth():
    assert base_stem(_book(title='a/b\\c:d*e?f"g<h>i|j')) == "[A] a／b＼c：d＊e？f＂g＜h＞i｜j"


def test_control_chars_removed_and_trailing_dot_and_space_stripped():
    assert base_stem(_book(title="x\ty\n. ")) == "[A] xy"


def test_stem_is_truncated():
    assert len(base_stem(_book(title="あ" * 500))) == MAX_STEM_LENGTH


def test_colliding_stems_get_asin_or_id_suffix_on_all():
    stems = assign_stems([_book(1, asin="B01"), _book(2), _book(3, title="other")])
    assert stems == {1: "[A] T [B01]", 2: "[A] T [id2]", 3: "[A] other"}
