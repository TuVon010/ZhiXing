import json

import pytest

from backend.app.agent import model_client
from backend.app.core.config import settings
from backend.app.modules.mail.assistant import create_session, create_turn, run_turn
from backend.app.modules.mail.assistant_context import MAX_DECISIONS
from backend.app.modules.mail.schemas import SessionInput, TurnInput
from eval.rag_answers import seed_mail


def test_model_can_follow_visible_thread_to_corrected_mail(db, monkeypatch):
    fixture = [{
        "id": "thread-case",
        "mails": [
            {"id": "old", "subject": "星桥 ZQA-270 停电通知", "body": "原定周六上午。"},
            {"id": "new", "subject": "补充", "reply_to": "old", "body": "更新为周日凌晨三点。"},
            {"id": "other", "subject": "星桥 ZQA-270", "body": "其他账号的证据。",
             "account": "other"},
        ],
    }]
    account_id, mail_ids, _ = seed_mail(db, fixture)
    old_id, new_id = (mail_ids["thread-case", label] for label in ("old", "new"))
    thread_id = db.get(old_id)["body"]["thread_id"]
    session = create_session(db, SessionInput(account_ids=[account_id]))
    turn = create_turn(db, session["id"], TurnInput(text="星桥 ZQA-270 原定和改后的时间？"))

    def decide(_db, messages, *_args, **_kwargs):
        context = json.loads(messages[1]["content"])
        evidence = context["evidence"]
        steps = context["steps"]
        if not steps:
            return {"tool": "search", "args": {"query": "ZQA-270"}}
        if steps[-1]["tool"] == "search":
            hit = next(item for item in evidence if item["message_id"] == old_id)
            assert hit["thread_id"] == thread_id
            assert not any(item["message_id"] == new_id for item in evidence)
            return {"tool": "thread", "args": {"thread_id": hit["thread_id"]}}
        assert {item["message_id"] for item in evidence} == {old_id, new_id}
        return {"tool": "answer", "answer": "周六上午改为周日凌晨三点。",
                "citations": [old_id, new_id]}

    monkeypatch.setattr(settings, "mode", "live")
    monkeypatch.setattr(model_client, "model_json", decide)
    result = run_turn(db, turn["id"])
    assert db.get(turn["id"])["status"] == "completed"
    assert result["citations"] == [old_id, new_id]
    assert [step["tool"] for step in result["steps"]] == ["search", "thread", "answer"]


@pytest.mark.parametrize("invalid_count", [2, MAX_DECISIONS])
def test_invalid_model_decisions_have_bounded_recovery(db, monkeypatch, invalid_count):
    account_id, _, _ = seed_mail(db, [])
    session = create_session(db, SessionInput(account_ids=[account_id]))
    turn = create_turn(db, session["id"], TurnInput(text="哪个项目？"))
    calls = []

    def decide(_db, messages, *_args, **_kwargs):
        context = json.loads(messages[1]["content"])
        if calls:
            error_step = context["steps"][-1]
            assert error_step["tool"] == "model" and "无法解析" in error_step["result"]["error"]
        calls.append(context)
        if len(calls) == 1:
            raise json.JSONDecodeError("invalid response", "{", 1)
        if len(calls) <= invalid_count:
            return {"tool": "unknown_tool"}
        return {"tool": "clarify", "answer": "请指定项目。"}

    monkeypatch.setattr(settings, "mode", "live")
    monkeypatch.setattr(model_client, "model_json", decide)
    result = run_turn(db, turn["id"])
    assert len(calls) == len(result["steps"]) == min(invalid_count + 1, MAX_DECISIONS)
    if invalid_count == MAX_DECISIONS:
        assert db.get(turn["id"])["status"] == "budget_exceeded"
        assert result["stop_reason"] == "decision_limit"
    else:
        assert db.get(turn["id"])["status"] == "clarification"
        assert result["answer"] == "请指定项目。"
