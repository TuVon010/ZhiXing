"""Launch a private loopback sync service with synthetic data by default."""
import argparse
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import secrets

import uvicorn
from fastapi.testclient import TestClient

from .api import create_app, mailbox_id

ROOT = Path(__file__).resolve().parents[1]
DEV = ROOT / '.local' / 'sync'


def example_batch():
    now = datetime.now(timezone.utc)
    stamp = lambda delta: (now + delta).isoformat()
    address = 'team@example.com'
    mb = mailbox_id(address)
    return {
        'mailboxes': [{'address': address, 'provider': 'imap', 'imap_host': 'imap.example.com',
                       'imap_port': 993, 'imap_tls': 'tls', 'smtp_host': 'smtp.example.com',
                       'smtp_port': 465, 'smtp_tls': 'tls'}],
        'items': [
            {'id': 'demo:review', 'kind': 'event', 'status': 'open', 'title': '星桥项目评审',
             'starts_at': stamp(timedelta(hours=1)), 'ends_at': stamp(timedelta(hours=2)), 'location': '会议室 A'},
            {'id': 'demo:todo', 'kind': 'todo', 'status': 'open', 'title': '整理评审材料',
             'due_at': stamp(timedelta(hours=3))},
            {'id': 'demo:waiting', 'kind': 'waiting', 'status': 'waiting', 'title': '等林然发评审材料完整版',
             'person': '林然', 'due_at': stamp(timedelta(days=1)), 'source_id': 'demo:source',
             'mailbox_id': mb, 'thread_id': 'demo:review-thread'},
        ],
        'clips': [
            {'id': 'demo:source', 'mailbox_id': mb, 'thread_id': 'demo:review-thread',
             'subject': '请发送评审材料完整版', 'sender': '我 → 林然', 'excerpt': '请补上项目里程碑及风险清单。',
             'summary': '向林然索要完整版材料。', 'perception_status': 'analyzed',
             'category': 'work', 'priority': 'normal', 'received_at': stamp(-timedelta(hours=3))},
            {'id': 'demo:evidence', 'mailbox_id': mb, 'thread_id': 'demo:review-thread',
             'subject': 'Re: 评审材料完整版', 'sender': '林然', 'excerpt': '完整版已附，请查收项目里程碑及风险清单。',
             'summary': '对方说明材料已补齐，仍需核对。', 'perception_status': 'corrected',
             'category': 'work', 'perception_reason': '含明确交付与核对动作。', 'priority': 'high',
             'needs_reply': True, 'received_at': stamp(-timedelta(hours=1))},
        ],
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--port', type=int, default=8765)
    ap.add_argument('--empty', action='store_true', help='dedicated database without generated records')
    args = ap.parse_args()
    dirname = DEV / ('private' if args.empty else 'demo')
    dirname.mkdir(mode=0o700, parents=True, exist_ok=True)
    keyfile = dirname / 'keys.json'
    try:
        fd = os.open(keyfile, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    except FileExistsError:
        pass
    else:
        with os.fdopen(fd, 'w') as dest:
            json.dump({'pair': secrets.token_urlsafe(32), 'adapter': secrets.token_urlsafe(32)}, dest)
    keys = json.loads(keyfile.read_text())
    app = create_app(f'sqlite:///{dirname / "sync.db"}', {dirname.name: keys})
    if not args.empty and not (dirname / 'initialized').exists():
        with TestClient(app) as client:
            headers = {'Authorization': 'Bearer ' + keys['adapter']}
            client.post('/v1/import', json=example_batch(), headers=headers).raise_for_status()
            response = client.post('/v1/candidates', json={'item_id': 'demo:waiting', 'clip_id': 'demo:evidence', 'base_revision': 1}, headers=headers)
            if response.status_code != 409:
                response.raise_for_status()
            (dirname / 'initialized').touch()
    print(f'知行同步： http://127.0.0.1:{args.port} | 本机配对码：{keys["pair"]}', flush=True)
    uvicorn.run(app, host='127.0.0.1', port=args.port)


if __name__ == '__main__':
    main()
