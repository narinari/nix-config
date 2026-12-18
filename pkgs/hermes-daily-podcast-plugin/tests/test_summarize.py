"""Unit tests for per-candidate summarization.

We patch the LLM and extract layers so the tests stay hermetic. The behaviors
under test: the token budget leaves room for the model's thinking (a 600-token
budget was exhausted by reasoning alone and returned empty content), and an
LLM failure degrades to the raw candidate text instead of aborting.
"""

from __future__ import annotations

import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

import src.config as cfg  # noqa: E402
import src.llm as llm_mod  # noqa: E402
import src.summarize as summarize_mod  # noqa: E402

# thinking だけで 600〜1000 token を使う実測があるため、本文 (〜400 token) と合わせて
# これ未満の枠では空応答になる。
MIN_BUDGET_FOR_THINKING_PLUS_ANSWER = 2000


def _topic() -> cfg.TopicConfig:
    return cfg.TopicConfig.from_dict(
        {
            "slug": "local-llm",
            "title": "ローカル LLM",
            "description": "ローカル推論",
            "sources": [{"type": "hackernews", "query": "llm"}],
        }
    )


def _candidate() -> dict[str, Any]:
    return {
        "title": "Qwen4 released",
        "url": "https://example.com/qwen4",
        "source": "hackernews",
        "summary": "raw summary text",
    }


def test_summarize_budget_leaves_room_for_thinking(monkeypatch):
    captured: dict[str, Any] = {}

    def fake_chat_json(messages: list[dict[str, Any]], **kwargs: Any) -> dict[str, str]:
        captured.update(kwargs)
        return {"summary_ja": "要約です。", "takeaway_ja": "結論です。"}

    monkeypatch.setattr(summarize_mod.extract, "extract", lambda url: "body text")
    monkeypatch.setattr(summarize_mod.llm, "chat_json", fake_chat_json)

    out = summarize_mod.summarize_each([_candidate()], topic=_topic())

    assert captured["max_tokens"] == summarize_mod.SUMMARIZE_MAX_TOKENS
    assert summarize_mod.SUMMARIZE_MAX_TOKENS >= MIN_BUDGET_FOR_THINKING_PLUS_ANSWER
    assert out[0]["summary_ja"] == "要約です。"
    assert out[0]["takeaway_ja"] == "結論です。"


def test_summarize_falls_back_to_raw_summary_when_llm_fails(monkeypatch):
    def failing_chat_json(messages: list[dict[str, Any]], **kwargs: Any) -> dict[str, str]:
        raise llm_mod.LlmError("empty content")

    monkeypatch.setattr(summarize_mod.extract, "extract", lambda url: "body text")
    monkeypatch.setattr(summarize_mod.llm, "chat_json", failing_chat_json)

    out = summarize_mod.summarize_each([_candidate()], topic=_topic())

    assert out[0]["summary_ja"] == "raw summary text"
    assert out[0]["takeaway_ja"] == ""
