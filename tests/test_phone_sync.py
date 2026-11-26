import copy
from datetime import datetime, timedelta, timezone
import json
import sqlite3

from fastapi.testclient import TestClient

from sync_service.api import create_app
from sync_service.dev import example_batch
from sync_service.export_mac import project


def test_device_sync_privacy_and_followup(tmp_path):
    options = {k: {x: k + x + '-' * 32 for x in ('pair', 'adapter')} for k in ('a', 'b')}
    app = create_app(f'sqlite:///{tmp_path / "sync.db"}', options)
    cli = TestClient(app)
    auth = lambda token: {'Authorization': 'Bearer ' + token}
    def login(workspace, device):
        reply = cli.post('/v1/session', json={'pairing_code': options[workspace]['pair'], 'device_name': device})
        assert reply.status_code == 201
        return reply.json()
    phone = login('a', 'iPhone')
    ph, mac, other = auth(phone['token']), auth(login('a', 'Mac')['token']), auth(login('b', 'Other')['token'])
    adapter = auth(options['a']['adapter'])
    example = example_batch()
    draft = example['mailboxes'][0]
    rejected = cli.put('/v1/mailboxes', headers=ph, json={**draft, 'password': 'NEVER-ECHO-THIS'})
    assert rejected.status_code == 422 and 'NEVER-ECHO-THIS' not in rejected.text
    assert cli.put('/v1/mailboxes', headers=ph, json={**draft, 'imap_host': 'https://imap.example.com'}).status_code == 422
    config = cli.put('/v1/mailboxes', headers=ph, json=draft).json()
    snapshot = cli.get('/v1/snapshot', headers=mac).json()
    assert snapshot['mailboxes'] == [config]
    assert cli.get('/v1/snapshot', headers=other).json()['mailboxes'] == []
    edited = cli.put('/v1/mailboxes', headers=mac, json={**config, 'smtp_port': 8465}).json()
    assert edited['revision'] == 2
    assert cli.put('/v1/mailboxes', headers=ph, json={**config, 'smtp_port': 9443}).status_code == 409
    page = cli.get('/v1/changes', headers=ph, params={'epoch': snapshot['epoch'], 'after': snapshot['cursor']}).json()
    assert [x['value'] for x in page['changes']] == [edited]
    now = datetime.now(timezone.utc)
    mail = {'id': 'phone:' + 'a' * 32, 'mailbox_id': config['id'], 'thread_id': 'thread:' + 'b' * 32,
            'subject': '客户评审', 'sender': '客户', 'received_at': now.isoformat()}
    share = lambda h, msg: cli.post('/v1/mail/headers', headers=h, json={'messages': [msg]})
    assert share(other, mail).status_code == 422
    assert share(ph, {**mail, 'excerpt': 'not accepted here'}).status_code == 422
    assert share(ph, mail).json() == {'added': 1}
    assert share(ph, mail).json() == {'added': 0}
    assert cli.get('/v1/snapshot', headers=mac).json()['clips'][0]['perception_status'] == 'unprocessed'
    extended = copy.deepcopy(example)
    extended['clips'].append({**mail, 'summary': '会议安排', 'priority': 'high', 'perception_status': 'corrected', 'excerpt': '示例摘录'})
    assert cli.post('/v1/import', headers=ph, json=extended).status_code == 401
    receipt = cli.post('/v1/import', headers=adapter, json=extended).json()
    assert receipt == {'items': 3, 'clips': 2, 'clips_updated': 1, 'mailboxes': 0}
    assert cli.post('/v1/import', headers=adapter, json=extended).json()['clips_updated'] == 0
    snap = cli.get('/v1/snapshot', headers=ph).json()
    assert next(c for c in snap['clips'] if c['id'] == mail['id'])['perception_status'] == 'corrected'
    assert snap['mailboxes'][0]['smtp_port'] == 8465
    todo = next(item for item in snap['items'] if item['kind'] == 'todo')
    op = {'operation_id': 'complete', 'item_id': todo['id'], 'base_revision': todo['revision'], 'action': 'complete'}
    done = cli.post('/v1/operations', headers=ph, json=op).json()
    assert done['item']['status'] == 'done'
    assert cli.post('/v1/operations', headers=ph, json=op).json() == done
    assert cli.post('/v1/operations', headers=mac, json={**op, 'operation_id': 'other'}).status_code == 409
    cli.post('/v1/import', headers=adapter, json=extended).raise_for_status()
    assert next(i for i in cli.get('/v1/snapshot', headers=mac).json()['items'] if i['id'] == todo['id'])['status'] == 'done'
    cand = {'item_id': 'demo:waiting', 'clip_id': mail['id'], 'base_revision': 1}
    assert cli.post('/v1/candidates', headers=adapter, json=cand).status_code == 422
    cand['clip_id'] = 'demo:evidence'
    review = cli.post('/v1/candidates', headers=adapter, json=cand).json()
    assert review['status'] == 'review'
    ended = cli.post('/v1/operations', headers=mac, json={'operation_id': 'received', 'item_id': 'demo:waiting', 'base_revision': review['revision'], 'action': 'receive'}).json()
    assert ended['item']['status'] == 'received'
    assert cli.delete('/v1/devices/' + phone['device_id'], headers=mac).status_code == 204
    assert cli.get('/v1/snapshot', headers=ph).status_code == 401
    reopened = TestClient(create_app(f'sqlite:///{tmp_path / "sync.db"}', options))
    assert reopened.get('/v1/snapshot', headers=mac).json()['mailboxes'] == [edited]


def test_local_mac_projection_requires_opt_in_and_filters_fields(tmp_path):
    db = tmp_path / 'desktop.db'
    cfg = {**example_batch()['mailboxes'][0], 'provider': 'custom', 'imap_tls': 'ssl', 'smtp_tls': 'ssl',
           'credential_ref': 'secret-key', 'password': 'must-not-export'}
    now = datetime.now(timezone.utc)
    mail = {'subject': '样本', 'sender': 'tester@example.com', 'text': 'x' * 400, 'raw_text': 'not exported',
            'received_at': (now - timedelta(hours=1)).isoformat(), 'folder': 'INBOX', 'uid': '1', 'uidvalidity': '2',
            'perception': {'summary': '摘要', 'priority': 'high', 'category': 'work', 'reasons': ['有时间要求']},
            'perception_overrides': {'priority': 'high'}, 'attachments': ['not exported']}
    with sqlite3.connect(db) as c:
        c.execute('CREATE TABLE records (id,kind,status,scope,body,updated_at)')
        c.executemany('INSERT INTO records VALUES (?, ?, ?, ?, ?, ?)', [
            ('acc', 'mail_account', 'active', 'local', json.dumps(cfg), now.isoformat()),
            ('message', 'mail_message', 'active', 'acc', json.dumps(mail), now.isoformat()),
            ('other', 'mail_message', 'active', 'other', json.dumps(mail), now.isoformat()),
        ])
    assert not project(db, 'acc', 20, False).clips
    batch = project(db, 'acc', 20, True)
    assert len(batch.clips) == 1 and len(batch.clips[0].excerpt) == 300
    assert batch.clips[0].perception_status == 'corrected'
    assert 'must-not-export' not in batch.model_dump_json() and 'not exported' not in batch.model_dump_json()
