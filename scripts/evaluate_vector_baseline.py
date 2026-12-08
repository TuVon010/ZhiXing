"""Small, independently worded synthetic keyword-vs-vector pilot.

This pilot is deliberately separate from the 200 templated regression cases. It
does not replace the larger, human-adjudicated holdout described in the V2 plan.
"""

import hashlib
import argparse
import json
import math
import os
import statistics
import sys
import platform
import shutil
from contextlib import nullcontext
from importlib.metadata import version as dependency_version
from datetime import datetime
from email.message import EmailMessage
from pathlib import Path
from time import perf_counter_ns
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
MODES = ("keyword", "vector", "fusion", "hybrid", "auto")
METRICS = (
    "candidate_hit_all",
    "precision_at_1",
    "complete_at_2",
    "complete_at_5",
    "recall_at_5",
    "recall_at_8",
    "latency_ms",
)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--fixture', type=Path, default=ROOT / 'tests/fixtures/rag_vector_baseline.jsonl')
    parser.add_argument('--modes', nargs='+', choices=MODES, default=MODES)
    parser.add_argument('--output-dir', type=Path, help='写入一个尚不存在的归档目录')
    parser.add_argument('--model-manifest', type=Path, help='仅在本次实验中使用的本地模型清单')
    parser.add_argument('--template-regression', action='store_true',
                        help='Replay the existing 200 template threads; not an independent holdout')
    options = parser.parse_args()
    options.modes = tuple(dict.fromkeys(options.modes))
    run(options)


def run(options):
    fixture = options.fixture
    sys.path.insert(0, str(ROOT))
    if options.template_regression:
        from scripts.evaluate_mail import cases as template_cases
        cases = [{'id':c['id'],'category':c['split']+'_template','subject':c['subject'],
                  'messages':c['messages'],'question':c['query'],'relevant_indices':[0,1]}
                 for c in template_cases()]
        fixture_bytes = ('\n'.join(json.dumps(c,ensure_ascii=False) for c in cases)+'\n').encode('utf-8')
    else:
        fixture_bytes = fixture.read_bytes()
        source = fixture_bytes.decode('utf-8')
        cases = json.loads(source) if fixture.suffix == '.json' else [json.loads(line) for line in source.splitlines() if line.strip()]
    if not cases:
        raise ValueError("评测题集不能为空")
    assert len({case["id"] for case in cases}) == len(cases)
    assert len({case["question"] for case in cases}) == len(cases)
    for case in cases:
        assert case['messages'] and case['relevant_indices'], f"Empty labels: {case['id']}"
        assert all(0 <= n < len(case['messages']) for n in case['relevant_indices']), case['id']
    output = options.output_dir or (
        ROOT / "artifacts" / "mail-evaluations" / f"vector-baseline-{datetime.now():%Y%m%d-%H%M%S}"
    )
    output = output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    source_files = ['backend/app/modules/mail/retrieval.py',
                    'backend/app/modules/mail/retrieval_ranking.py',
                    'backend/app/modules/mail/schemas.py', 'scripts/evaluate_vector_baseline.py']
    source_hashes = {}
    for relative in source_files:
        path = ROOT / relative
        if path.exists():
            target = output / 'source' / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(path, target)
            source_hashes[relative] = hashlib.sha256(path.read_bytes()).hexdigest()
    use_models = options.modes != ("keyword",)
    dependencies = ["numpy", "jieba", "SQLAlchemy"]
    if use_models:
        dependencies += ["qdrant-client", "sentence-transformers", "torch", "transformers"]
    command = {
        "argv": sys.argv,
        "python": sys.executable,
        "python_version": platform.python_version(),
        "dependencies": {name: dependency_version(name) for name in dependencies},
    }
    (output / "command.json").write_text(json.dumps(command, ensure_ascii=False, indent=2), encoding="utf-8")
    os.environ.update(
        ZHIXING_DATA_DIR=str(output / "data"),
        ZHIXING_MAIL_WORKER="1",
        ZHIXING_DISABLE_LOCAL_MODELS="0" if use_models else "1",
        ZHIXING_DISABLE_MAIL_NETWORK="1",
        ZHIXING_MODE="demo",
    )
    from backend.app.modules.mail import retrieval
    from backend.app.persistence.store import Store

    model_manifest = nullcontext()
    if options.model_manifest is not None:
        specs = json.loads(options.model_manifest.read_text(encoding="utf-8"))
        model_manifest = patch.object(retrieval, "model_manifest", return_value=specs)
    with model_manifest:
        db = Store(output / "data" / "benchmark.db")
        try:
            evaluate(db, output, options.modes, cases, fixture_bytes, source_hashes, use_models)
        finally:
            retrieval._close_vector_store(db)
            db.engine.dispose()


def evaluate(db, output, modes, cases, fixture_bytes, source_hashes, use_models):
    from sqlalchemy import text
    from backend.app.modules.mail.repository import initialize, save_account
    from backend.app.modules.mail.schemas import MailAccount
    from backend.app.modules.mail.ingestion import store_message
    from backend.app.modules.mail.retrieval import index_message, load_models, model_manifest, search
    from backend.app.modules.mail.filtering import DEFAULT_RULES

    if use_models:
        load_models()  # 模型缺失时退出，避免把降级指标记成向量结果。
    initialize(db)
    accounts = []
    for i in range(3):
        aid = save_account(db, MailAccount(name=f"评测账号{i}", address=f"pilot{i}@qq.com"))["id"]
        accounts.append(aid)
        db.insert("setting", {**DEFAULT_RULES, "whitelist_senders": ["synthetic@example.com"]}, id="mail-filter:" + aid)
    truth = {}
    all_ids = set()
    next_uid = 0
    with (output / "index.jsonl").open("w", encoding="utf-8") as log:
        for i, case in enumerate(cases):
            aid = accounts[i % len(accounts)]
            ids = []
            for j, body in enumerate(case["messages"]):
                msg = EmailMessage()
                msg["From"] = "synthetic@example.com"
                msg["To"] = f"pilot{i % len(accounts)}@qq.com"
                msg["Subject"] = case["subject"]
                msg["Message-ID"] = f"<{case['id']}-{j}@evaluation.local>"
                if j:
                    msg["In-Reply-To"] = f"<{case['id']}-0@evaluation.local>"
                msg.set_content(body)
                next_uid += 1
                mid = store_message(db, aid, "evaluation", next_uid, msg.as_bytes(), "2026-09-22T10:00:00+00:00")
                if mid in all_ids:
                    raise RuntimeError(f"Corpus identity collision: {case['id']} {mid}")
                all_ids.add(mid)
                indexed = index_message(db, mid)
                if indexed.get("degraded") and use_models:
                    raise RuntimeError(f"Index degraded: {case['id']} {indexed}")
                ids.append(mid)
                log.write(json.dumps({"case": case["id"], "message_id": mid, "index": indexed}, ensure_ascii=False) + "\n")
            truth[case["id"]] = {"account_id": aid, "relevant_ids": [ids[n] for n in case["relevant_indices"]]}
    with db.engine.connect() as connection:
        chunk_to_mail = dict(connection.execute(text("SELECT id, message_id FROM mail_chunks")).all())

    def retrieve(case, mode):
        account_id = truth[case["id"]]["account_id"]
        start = perf_counter_ns()
        result = search(db, {"account_ids": [account_id], "query": case["question"], "mode": mode})
        elapsed_ms = round((perf_counter_ns() - start) / 1_000_000, 3)
        if result.get("degraded") or result["mode"] != mode:
            raise RuntimeError(f"Search degraded: {case['id']} {mode} {result.get('reason')}")
        return result, elapsed_ms

    # 模型加载在计时之外，每种模式先跑一次预热。
    for mode in modes:
        retrieve(cases[0], mode)

    rows = []
    with (output / "rankings.jsonl").open("w", encoding="utf-8") as log:
        for i, case in enumerate(cases):
            start = i % len(modes)
            for mode in modes[start:] + modes[:start]:
                result, latency_ms = retrieve(case, mode)
                ranked = list(dict.fromkeys(e["message_id"] for e in result["evidence"]))
                relevant = set(truth[case["id"]]["relevant_ids"])
                # fusion 是混合候选在重排前的完整顺序，适用于 fusion、hybrid 和 auto。
                stage = mode if mode in {"keyword", "vector"} else "fusion"
                candidates = list(dict.fromkeys(chunk_to_mail[cid] for cid in result["rankings"][stage]))
                row = {"case": case["id"], "category": case["category"], "mode": mode,
                       "ranked_message_ids": ranked, "relevant_message_ids": sorted(relevant),
                       "candidate_message_ids": candidates,
                       "candidate_hit_all": relevant.issubset(candidates),
                       "recall_at_5": len(set(ranked[:5]) & relevant) / len(relevant),
                       "recall_at_8": len(set(ranked[:8]) & relevant) / len(relevant),
                       "precision_at_1": int(bool(ranked) and ranked[0] in relevant),
                       "complete_at_2": relevant.issubset(ranked[:2]),
                       "complete_at_5": relevant.issubset(ranked[:5]),
                       "latency_ms": latency_ms, "retrieval": result}
                rows.append(row)
                log.write(json.dumps(row, ensure_ascii=False) + "\n")
    metrics = {}
    for category in ("all", *sorted({case["category"] for case in cases})):
        metrics[category] = {}
        for mode in modes:
            group = [row for row in rows if row["mode"] == mode and (category == "all" or row["category"] == category)]
            summary = {key: round(statistics.mean(row[key] for row in group), 4) for key in METRICS}
            latency = sorted(row["latency_ms"] for row in group)
            summary["latency_p95_ms"] = latency[math.ceil(0.95 * len(latency)) - 1]
            summary["reranked_count"] = sum(row["retrieval"]["ranking_policy"]["rerank_applied"] for row in group)
            summary["n"] = len(group)
            metrics[category][mode] = summary
    manifest = {"status": "completed", "kind": "synthetic_pilot", "case_count": len(cases),
                'message_count':len(all_ids),'modes':modes,'source_sha256':source_hashes,
                "fixture_sha256": hashlib.sha256(fixture_bytes).hexdigest(),
                "models": model_manifest() if use_models else {},
                "index_kind": "shared_model_tokenizer" if use_models else "keyword_only",
                "timing": "search_wall_time_after_one_warmup_per_mode_with_rotating_mode_order",
                "metrics": metrics, "limitations": ["Small synthetic pilot, not the sealed V2 holdout",
                "Author-labelled messages, no independent human adjudication", "No answer-generation or memory metrics"]}
    (output / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    (output / "cases.json").write_text(json.dumps(cases, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps({"output": str(output), "metrics": metrics}, ensure_ascii=False, indent=2), flush=True)


if __name__ == "__main__":
    main()
