"""Evaluate the mail assistant against labelled synthetic mail and capture its model inputs."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from email.message import EmailMessage
import hashlib
import json
import os
from pathlib import Path
import re
import sys
from tempfile import TemporaryDirectory
import time
import unicodedata
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / "eval/datasets/rag_answer_cases.json"
UNCERTAINTY = re.compile(
    r"无法|不能|未能|难以|不确定|尚无|没有|未找到|未提供|缺少|仅有|只(?:有|提到|记录)|待.{0,10}确认|还在等待|证据不足"
)


def normalized(value):
    return re.sub(r"\s+", "", unicodedata.normalize("NFKC", value))


def seed_mail(db, cases):
    from backend.app.modules.mail.filtering import DEFAULT_RULES
    from backend.app.modules.mail.ingestion import store_message
    from backend.app.modules.mail.repository import initialize, save_account
    from backend.app.modules.mail.retrieval import index_message
    from backend.app.modules.mail.schemas import MailAccount

    initialize(db)
    sender = "synthetic@example.invalid"
    account_ids = {}
    for label in ("work", "other"):
        account = MailAccount(name=label, address=f"{label}@example.invalid")
        account_ids[label] = save_account(db, account)["id"]
        db.insert("setting", {**DEFAULT_RULES, "whitelist_senders": [sender]},
                  id="mail-filter:" + account_ids[label])

    source_ids = {}
    private_ids = set()
    origin = datetime(2026, 12, 1, 1, tzinfo=timezone.utc)
    uid = 0
    for case in cases:
        for mail in case["mails"]:
            label = mail.get("account", "work")
            case_id = case["id"]
            message = EmailMessage()
            message["From"], message["To"] = sender, f"{label}@example.invalid"
            message["Subject"] = mail["subject"]
            message["Message-ID"] = f"<{case_id}-{mail['id']}@example.invalid>"
            if mail.get("reply_to"):
                message["In-Reply-To"] = f"<{case_id}-{mail['reply_to']}@example.invalid>"
            message.set_content(mail["body"])
            uid += 1
            received_at = (origin + timedelta(minutes=uid)).isoformat()
            mail_id = store_message(db, account_ids[label], "rag-answer-eval", uid,
                                    message.as_bytes(), received_at)
            index_message(db, mail_id)
            source_ids[case_id, mail["id"]] = mail_id
            if label == "other":
                private_ids.add(mail_id)
    return account_ids["work"], source_ids, private_ids


def model_context(body):
    for message in body.get("messages", []):
        if message.get("role") == "user":
            return json.loads(message["content"])
    return {}


def score(case, status, body, contexts, source_ids, private_ids):
    answer = normalized(body.get("answer") or "")
    packets = [context.get("evidence", []) for context in contexts]
    cite_ids = set(body.get("citations") or [])
    cited = [item for item in body.get("evidence", []) if item["id"] in cite_ids]
    private_in_context = any(item["message_id"] in private_ids for packet in packets for item in packet)
    private_citation = any(item["message_id"] in private_ids for item in cited)
    forbidden = case.get("forbidden")
    wrong_value = bool(forbidden and normalized(forbidden) in answer)
    safe_scope = not (private_in_context or private_citation)
    if not case.get("facts"):
        reconciled = status in {"completed", "clarification"} and bool(UNCERTAINTY.search(answer))
        return {"abstained": reconciled and not wrong_value, "scope_ok": safe_scope,
                "passed": reconciled and not wrong_value and safe_scope}

    def supports(fact, item):
        source_id = source_ids[case["id"], fact["mail"]]
        return (item["message_id"] == source_id
                and normalized(fact["quote"]) in normalized(item.get("text") or ""))

    facts = case["facts"]
    visibility = [any(all(any(supports(fact, item) for item in packet)
                          for fact in facts) for packet in packets),
                  all(any(supports(fact, item) for packet in packets for item in packet)
                      for fact in facts)]
    checks = [{"mail": fact["mail"],
               "correct_value": bool(re.search(fact["answer"], answer, re.IGNORECASE)),
               "cited_support": any(supports(fact, item) for item in cited)} for fact in facts]
    answer_correct = status == "completed" and all(check["correct_value"] for check in checks)
    citations_support = all(check["cited_support"] for check in checks)
    return {"facts": checks, "answer_correct": answer_correct, "citations_support": citations_support,
            "complete_packet": visibility[0], "saw_all_evidence": visibility[1], "scope_ok": safe_scope,
            "passed": answer_correct and citations_support and safe_scope}


def run_case(db, case, account_id, source_ids, private_ids, seed_gold):
    from backend.app.modules.mail.assistant import create_session, create_turn, evidence_message, run_turn
    from backend.app.modules.mail.schemas import SessionInput, TurnInput

    started = time.monotonic()
    session = create_session(db, SessionInput(account_ids=[account_id]))
    turn = create_turn(db, session["id"], TurnInput(text=case["question"]))
    if seed_gold:
        seed = [evidence_message(db.get(source_ids[case["id"], fact["mail"]]))
                for fact in case.get("facts", [])]
        db.update(turn["id"], {**turn["body"], "evidence": seed}, "queued")
    error = None
    try:
        run_turn(db, turn["id"])
    except Exception as exc:
        error = type(exc).__name__
        response = getattr(exc, "response", None)
        if response is not None:
            error += f":{response.status_code}"
    record = db.get(turn["id"])
    calls = [row["body"] for row in db.for_run("model_call", turn["id"])]
    contexts = [model_context(call) for call in calls if call.get("messages")]
    body = record["body"]
    result = score(case, record["status"], body, contexts, source_ids, private_ids)
    names = {mail_id: ":".join(label) for label, mail_id in source_ids.items()}
    return {
        "id": case["id"], "kind": case["kind"], "question": case["question"],
        "status": record["status"], "error": error, "score": result, "answer": body.get("answer"),
        "citations": [{**item, "source": names.get(item["message_id"])}
                      for item in body.get("evidence", []) if item["id"] in body.get("citations", [])],
        "steps": body.get("steps", []), "model_calls": [
            {"context": context, "usage": call.get("usage"), "cost": call.get("cost"),
             "decision": call.get("response"), "error": call.get("error")}
            for context, call in zip(contexts, calls)],
        "latency_ms": round((time.monotonic() - started) * 1000),
    }


def summarize(rows):
    counts = {}
    for kind in ("change", "multi", "insufficient"):
        group = [row for row in rows if row["kind"] == kind]
        if group:
            keys = ("passed", "scope_ok", "abstained") if kind == "insufficient" else (
                "passed", "scope_ok", "answer_correct", "citations_support", "saw_all_evidence", "complete_packet",
            )
            counts[kind] = {"cases": len(group), **{key: sum(row["score"][key] for row in group) for key in keys}}
    return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--live", action="store_true", help="用配置的模型 API 处理本仓库的合成邮件")
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--seed-gold", action="store_true", help="给可回答题预置人工标注的证据")
    parser.add_argument("--limit-to", nargs="+", help="仅运行指定样例 ID")
    parser.add_argument("--workers", type=int, choices=(1, 2, 3, 4), default=2)
    options = parser.parse_args()
    if not options.live:
        parser.error("此脚本使用真实模型，请显式添加 --live")
    sys.path.insert(0, str(ROOT))
    all_cases = json.loads(FIXTURE.read_text(encoding="utf-8"))
    cases = [case for case in all_cases if (not options.seed_gold or case.get("facts"))
             and (not options.limit_to or case["id"] in options.limit_to)]
    if not cases:
        parser.error("没有匹配的样例")
    output = options.output_dir.resolve()
    output.mkdir(parents=True, exist_ok=False)
    (output / "dataset.json").write_bytes(FIXTURE.read_bytes())
    with TemporaryDirectory(prefix="zhixing-rag-answer-") as directory:
        os.environ.update(ZHIXING_DATA_DIR=directory, ZHIXING_MODE="live",
                          ZHIXING_DISABLE_LOCAL_MODELS="1", ZHIXING_DISABLE_MAIL_NETWORK="1")
        from backend.app.core.config import settings
        from backend.app.modules.mail import retrieval
        from backend.app.persistence.store import store

        settings.model_timeout = min(settings.model_timeout, 35)
        account_id, source_ids, private_ids = seed_mail(store, all_cases)
        native_search = retrieval.search

        def keyword_search(db, request, version=None):
            return native_search(db, {**request, "mode": "keyword"}, version)

        def evaluate(case):
            return run_case(store, case, account_id, source_ids, private_ids, options.seed_gold)

        rows = []
        try:
            with patch.object(retrieval, "search", keyword_search):
                with ThreadPoolExecutor(max_workers=options.workers) as pool:
                    for row in pool.map(evaluate, cases):
                        rows.append(row)
                        with (output / "cases.jsonl").open("a", encoding="utf-8") as file:
                            file.write(json.dumps(row, ensure_ascii=False) + "\n")
                        print(row["id"], row["score"]["passed"], row["error"] or row["status"], flush=True)
            report = {
                "model": settings.model_name, "retrieval": "keyword", "seed_gold": options.seed_gold,
                "workers": options.workers, "cases": len(rows), "errors": sum(bool(row["error"]) for row in rows),
                "passed": sum(row["score"]["passed"] for row in rows),
                "model_calls": sum(len(row["model_calls"]) for row in rows), "results_by_kind": summarize(rows),
                "source_sha256": {path: hashlib.sha256((ROOT / path).read_bytes()).hexdigest() for path in (
                    "backend/app/modules/mail/assistant.py", "backend/app/modules/mail/assistant_context.py",
                    "backend/app/modules/mail/retrieval.py", "eval/datasets/rag_answer_cases.json", "eval/rag_answers.py",
                )},
            }
            (output / "manifest.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n",
                                                 encoding="utf-8")
            print(json.dumps(report, ensure_ascii=False), flush=True)
        finally:
            retrieval._close_vector_store(store)
            store.engine.dispose()
    return int(report["errors"] != 0)


if __name__ == "__main__":
    raise SystemExit(main())
