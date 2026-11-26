"""Preview or explicitly share a scoped projection from the Mac database (read-only)."""
import argparse
from datetime import datetime
import json
from pathlib import Path
import re
import sqlite3
from urllib.parse import urlsplit
from urllib.request import Request, urlopen

from .api import digest, mailbox_id
from .models import Clip, ImportBatch, ItemInput, MailboxConfig


def stable(prefix, tag):
    return prefix + ':' + digest(tag)[:32]


def flat(value, length, default=''):
    return ' '.join(str(value or '').split())[:length] or default


def when(value):
    if not value:
        return None
    date = datetime.fromisoformat(value)
    return date if date.utcoffset() is not None else None


def project(database, scope, limit, include_clips):
    uri = Path(database).resolve().as_uri() + '?mode=ro'
    with sqlite3.connect(uri, uri=True) as db:
        db.execute('PRAGMA query_only=ON')
        db.execute('BEGIN')
        found = db.execute("SELECT body FROM records WHERE kind='mail_account' AND id=?", (scope,)).fetchone()
        if not found:
            raise ValueError('未找到指定账号 ID')
        account = json.loads(found[0])
        mailbox = mailbox_id(account['address'])
        keys = ('address', 'provider', 'imap_host', 'imap_port', 'imap_tls', 'smtp_host', 'smtp_port', 'smtp_tls')
        safe = {key: account[key] for key in keys}
        safe['provider'] = 'imap' if safe['provider'] == 'custom' else safe['provider']
        for key in ('imap_tls', 'smtp_tls'):
            safe[key] = 'tls' if safe[key] == 'ssl' else safe[key]
        config = MailboxConfig(**safe)
        items, clips = [], []
        for key, kind, status, text in db.execute("""SELECT id, kind, status, body FROM records
            WHERE scope=? AND ((kind='todo' AND status IN ('active','completed')) OR (kind='calendar' AND status='active'))
            ORDER BY updated_at DESC LIMIT ?""", ('web:mail:' + scope, limit)):
            value = json.loads(text)
            fields = {'id': stable('mac', key), 'title': flat(value.get('title'), 240, '（无标题）'),
                      'mailbox_id': mailbox}
            if kind == 'todo':
                items.append(ItemInput(**fields, kind='todo', status='done' if status == 'completed' else 'open',
                                       due_at=when(value.get('deadline'))))
            elif (start := when(value.get('start'))) is not None:
                end = when(value.get('end'))
                items.append(ItemInput(**fields, kind='event', status='open', starts_at=start,
                                       ends_at=end if end and end > start else None, location=flat(value.get('location'), 240)))
        if include_clips:
            for key, text in db.execute("""SELECT id, body FROM records WHERE kind='mail_message' AND scope=?
                AND status IN ('active','review') ORDER BY updated_at DESC LIMIT ?""", (scope, limit)):
                value = json.loads(text)
                stamp = when(value.get('received_at')) or when(value.get('fetched_at'))
                if stamp is None:
                    continue
                uid, validity = str(value.get('uid', '')), str(value.get('uidvalidity', ''))
                inbox = value.get('folder', '').upper() == 'INBOX' and uid.isdigit() and validity.isdigit()
                ident = stable('phone', f'{mailbox}:{validity}:{uid}') if inbox else stable('mac', key)
                refs = [x for x in value.get('references', []) if re.fullmatch(r'<[^<>\s]+>', x)]
                msg = value.get('message_id') or ''
                ref = (refs + ([msg] if re.fullmatch(r'<[^<>\s]+>', msg) else []))[:1]
                thread = stable('thread', f'{mailbox}:{ref[0] if ref else f"{validity}:{uid}" if inbox else value.get("thread_id") or key}')
                perception = value.get('perception') or {}
                clips.append(Clip(id=ident, mailbox_id=mailbox, thread_id=thread,
                                  subject=flat(value.get('subject'), 180, '（无主题）'), sender=flat(value.get('sender_display') or value.get('sender'), 100),
                                  excerpt=flat(value.get('text'), 300), received_at=stamp,
                                  summary=flat(perception.get('summary'), 500), category=flat(perception.get('category'), 60),
                                  perception_reason=flat('；'.join(perception.get('reasons', [])), 500),
                                  perception_status='corrected' if value.get('perception_overrides') else 'analyzed' if perception else 'unprocessed',
                                  needs_reply=bool(perception.get('needs_reply')), priority=perception.get('priority')))
    return ImportBatch(mailboxes=[config], items=items, clips=clips)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--db', required=True)
    ap.add_argument('--account', required=True, help='Mac mailbox record ID')
    ap.add_argument('--limit', type=int, choices=range(1, 301), metavar='1–300', default=20)
    ap.add_argument('--include-clips', action='store_true', help='include excerpts and perception')
    ap.add_argument('--send-to', help='explicitly write to sync server; use its HTTPS origin or loopback')
    ap.add_argument('--keys', help='JSON file containing the sync server adapter credential')
    args = ap.parse_args()
    batch = project(args.db, args.account, args.limit, args.include_clips)
    print(f'投影：{len(batch.mailboxes)} 个邮箱配置、{len(batch.items)} 项待办/日程、{len(batch.clips)} 封摘录和感知。')
    if not args.send_to:
        return
    parts = urlsplit(args.send_to)
    if parts.username or parts.password or parts.query or parts.fragment or not parts.hostname or not (
        parts.scheme == 'https' or parts.scheme == 'http' and parts.hostname in ('localhost', '127.0.0.1', '::1', '[::1]')
    ):
        ap.error('同步地址需使用 HTTPS（本机回环地址可用 HTTP）')
    if not args.keys:
        ap.error('上传需显式提供 --keys')
    if args.keys and Path(args.keys).resolve().parent.name == 'demo':
        ap.error('真实投影不能发往演示工作区，请使用独立的 private 数据库')
    token = json.loads(Path(args.keys).read_text())['adapter']
    req = Request(args.send_to.rstrip('/') + '/v1/import', data=batch.model_dump_json().encode(), method='POST',
                  headers={'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json'})
    # Do not send credentials or projected data again after any HTTP redirect.
    from urllib.request import HTTPRedirectHandler, build_opener

    class NoRedirect(HTTPRedirectHandler):
        def redirect_request(self, *args, **kwargs):
            return None

    with build_opener(NoRedirect()).open(req, timeout=15) as response:
        print(json.load(response))


if __name__ == '__main__':
    main()
