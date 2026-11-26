import hashlib
import hmac
import json
import os
import secrets
import time
from uuid import uuid4

from fastapi import Depends, FastAPI, Header, HTTPException, Query, Response
from fastapi.responses import JSONResponse
from fastapi.exceptions import RequestValidationError
from sqlalchemy import select

from .models import Candidate, Clip, ImportBatch, ItemInput, Login, MailboxConfig, Operation, PhoneBatch
from .store import Store, clips, feed, ignored, items, mailboxes, receipts, sessions


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


def mailbox_id(address):
    return 'mailbox:' + digest(address.strip().lower())[:32]


def create_app(url=None, config=None):
    url = url or os.environ['ZHIXING_SYNC_DB']
    config = config if config is not None else json.loads(os.environ['ZHIXING_SYNC_WORKSPACES'])
    secrets_list = [key for entry in config.values() for key in (entry['pair'], entry['adapter'])]
    if not config or any(len(x) < 24 for x in secrets_list) or len(set(secrets_list)) != len(secrets_list):
        raise ValueError('configure distinct random pairing and adapter secrets (at least 24 characters)')
    db = Store(url)
    for workspace in config:
        db.add_workspace(workspace)
    app = FastAPI(title='ZhiXing Sync', version='0.1.0')
    app.state.store = db

    @app.exception_handler(RequestValidationError)
    async def invalid_request(_, error):
        # Pydantic includes rejected input by default; never echo mail credentials or data.
        return JSONResponse(status_code=422, content={'detail': 'invalid request data', 'fields': [
            {'path': list(issue['loc']), 'type': issue['type']} for issue in error.errors()
        ]})

    def bearer(header):
        if not header or not header.startswith('Bearer ') or not 8 <= len(header) <= 280:
            raise HTTPException(401, 'missing authorization')
        return header[7:]

    def auth(authorization: str | None = Header(default=None)):
        hashed = digest(bearer(authorization))
        with db.tx() as conn:
            session = conn.execute(select(sessions).where(sessions.c.token_hash == hashed,
                                                           sessions.c.expires > int(time.time()))).mappings().first()
            if session is None:
                raise HTTPException(401, 'pair again; device session expired or was revoked')
            return dict(session)

    def adapter(authorization: str | None = Header(default=None)):
        token = digest(bearer(authorization))
        for key, record in config.items():
            if hmac.compare_digest(token, digest(record['adapter'])):
                return key
        raise HTTPException(401, 'invalid adapter credential')

    @app.get('/healthz')
    def health():
        with db.tx() as conn:
            conn.exec_driver_sql('SELECT 1')
        return {'status': 'ok'}

    @app.post('/v1/session', status_code=201)
    def login(data: Login):
        asked = digest(data.pairing_code)
        workspace = next((key for key, values in config.items() if hmac.compare_digest(asked, digest(values['pair']))), None)
        if workspace is None:
            raise HTTPException(401, 'pairing code incorrect')
        token, device_id = secrets.token_urlsafe(32), uuid4().hex
        expires = int(time.time()) + 30 * 86400
        with db.tx(write=True) as conn:
            db.lock(conn, workspace)
            conn.execute(sessions.insert().values(token_hash=digest(token), workspace=workspace, device_id=device_id,
                                                  device_name=data.device_name, expires=expires))
        return {'token': token, 'workspace': workspace, 'device_id': device_id, 'expires': expires}

    @app.get('/v1/devices')
    def devices(user=Depends(auth)):
        with db.tx() as conn:
            return [dict(r) for r in conn.execute(select(sessions.c.device_id, sessions.c.device_name, sessions.c.expires)
                    .where(sessions.c.workspace == user['workspace'], sessions.c.expires > int(time.time()))).mappings()]

    @app.delete('/v1/devices/{ident}', status_code=204)
    def revoke(ident: str, user=Depends(auth)):
        with db.tx(write=True) as conn:
            db.lock(conn, user['workspace'])
            conn.execute(sessions.delete().where(sessions.c.workspace == user['workspace'], sessions.c.device_id == ident))
        return Response(status_code=204)

    def ensure_session(conn, user):
        if conn.scalar(select(sessions.c.device_id).where(sessions.c.token_hash == user['token_hash'],
                                                          sessions.c.expires > int(time.time()))) is None:
            raise HTTPException(401, 'device session expired or was revoked')

    @app.get('/v1/snapshot')
    def snapshot(user=Depends(auth)):
        key = user['workspace']
        with db.tx() as conn:
            state = db.lock(conn, key)
            ensure_session(conn, user)
            return {'workspace': key, 'cursor': state['cursor'], 'epoch': state['epoch'],
                    'mailboxes': list(conn.scalars(select(mailboxes.c.value).where(mailboxes.c.workspace == key).order_by(mailboxes.c.id))),
                    'items': list(conn.scalars(select(items.c.value).where(items.c.workspace == key).order_by(items.c.id))),
                    'clips': list(conn.scalars(select(clips.c.value).where(clips.c.workspace == key).order_by(clips.c.id)))}

    @app.get('/v1/changes')
    def changes(epoch: str = Query(max_length=40), after: int = Query(ge=0), limit: int = Query(default=100, ge=1, le=200),
                user=Depends(auth)):
        key = user['workspace']
        with db.tx() as conn:
            state = db.lock(conn, key)
            ensure_session(conn, user)
            if epoch != state['epoch'] or after > state['cursor']:
                raise HTTPException(409, 'cursor reset: request a new snapshot')
            rows = [dict(r) for r in conn.execute(select(feed.c.seq, feed.c.entity, feed.c.value)
                    .where(feed.c.workspace == key, feed.c.seq > after).order_by(feed.c.seq).limit(limit)).mappings()]
            advanced = rows[-1]['seq'] if rows else after
            return {'cursor': advanced, 'epoch': epoch, 'has_more': advanced < state['cursor'], 'changes': rows}

    @app.put('/v1/mailboxes')
    def save_mailbox(data: MailboxConfig, user=Depends(auth)):
        """Validate configuration only; neither the cloud nor iOS logs into the mailbox."""
        key, ident = user['workspace'], mailbox_id(data.address)
        if data.id and data.id != ident:
            raise HTTPException(422, 'create a new mailbox to change its address')
        with db.tx(write=True) as conn:
            db.lock(conn, key)
            ensure_session(conn, user)
            old = db.get(conn, mailboxes, key, ident)
            payload = data.model_dump(mode='json', exclude={'revision'}) | {'id': ident}
            if old and all(old[k] == v for k, v in payload.items()):
                return old
            if (old['revision'] if old else 0) != data.revision:
                raise HTTPException(409, 'mailbox configuration changed; refresh and try again')
            payload['revision'] = data.revision + 1
            db.upsert(conn, mailboxes, key, ident, payload)
            db.publish(conn, key, 'mailbox', payload)
            return payload

    @app.post('/v1/import')
    def ingest(batch: ImportBatch, key=Depends(adapter)):
        """Seed items and configuration without clobbering edits; refresh shared mail projections."""
        added = {'items': 0, 'clips': 0, 'clips_updated': 0, 'mailboxes': 0}
        with db.tx(write=True) as conn:
            db.lock(conn, key)
            for value in batch.mailboxes:
                ident = mailbox_id(value.address)
                if value.id and value.id != ident:
                    raise HTTPException(422, 'mailbox ID must match its address')
                if db.get(conn, mailboxes, key, ident) is None:
                    payload = value.model_dump(mode='json') | {'id': ident, 'revision': 1}
                    db.upsert(conn, mailboxes, key, ident, payload)
                    db.publish(conn, key, 'mailbox', payload)
                    added['mailboxes'] += 1
            for singular, plural, table, values in (('clip', 'clips', clips, batch.clips), ('item', 'items', items, batch.items)):
                for value in values:
                    previous = db.get(conn, table, key, value.id)
                    if previous is not None:
                        if singular == 'clip':
                            if any(previous[k] != getattr(value, k) for k in ('mailbox_id', 'thread_id')):
                                raise HTTPException(422, 'cannot move a shared clip across mailboxes or threads')
                            payload = value.model_dump(mode='json')
                            if payload != previous:
                                db.upsert(conn, clips, key, value.id, payload)
                                db.publish(conn, key, 'clip', payload)
                                added['clips_updated'] += 1
                        continue
                    if singular == 'clip' and not db.get(conn, mailboxes, key, value.mailbox_id):
                        raise HTTPException(422, 'shared clips require a configured mailbox')
                    if singular == 'item' and value.kind == 'waiting':
                        validate_wait_source(conn, db, key, value)
                        if value.candidate_id is not None:
                            raise HTTPException(422, 'use candidate endpoint to propose a reply')
                    payload = value.model_dump(mode='json')
                    if singular == 'item':
                        payload['revision'] = 1
                    db.upsert(conn, table, key, value.id, payload)
                    db.publish(conn, key, singular, payload)
                    added[plural] += 1
        return added

    @app.post('/v1/mail/headers')
    def share_phone_headers(batch: PhoneBatch, user=Depends(auth)):
        key = user['workspace']
        count = 0
        with db.tx(write=True) as conn:
            db.lock(conn, key)
            ensure_session(conn, user)
            for msg in batch.messages:
                if not db.get(conn, mailboxes, key, msg.mailbox_id):
                    raise HTTPException(422, 'unknown mailbox')
                old = db.get(conn, clips, key, msg.id)
                if old:
                    if any(old[k] != getattr(msg, k) for k in ('mailbox_id', 'thread_id')):
                        raise HTTPException(409, 'mail identity already exists in another mailbox or thread')
                    continue
                payload = Clip(**msg.model_dump(), excerpt='').model_dump(mode='json')
                db.upsert(conn, clips, key, msg.id, payload)
                db.publish(conn, key, 'clip', payload)
                count += 1
        return {'added': count}

    @app.post('/v1/candidates')
    def propose(data: Candidate, key=Depends(adapter)):
        """Submits evidence already reviewed by the Mac adapter/operator. Never closes a follow-up."""
        with db.tx(write=True) as conn:
            db.lock(conn, key)
            item = db.get(conn, items, key, data.item_id)
            proof = db.get(conn, clips, key, data.clip_id)
            if not item or not proof:
                raise HTTPException(404, 'item or source unavailable in this workspace')
            if item.get('candidate_id') == data.clip_id and item['status'] == 'review':
                return item
            if item['revision'] != data.base_revision or item['kind'] != 'waiting' or item['status'] != 'waiting':
                raise HTTPException(409, 'the follow-up changed')
            source = db.get(conn, clips, key, item['source_id'])
            if not source or any(proof[k] != item[k] for k in ('mailbox_id', 'thread_id')) or not proof['excerpt'].strip() or (
                proof['id'] == source['id'] or Clip.model_validate(proof).received_at <= Clip.model_validate(source).received_at
            ):
                raise HTTPException(422, 'the candidate must be a later email with evidence in the same mailbox and thread')
            if conn.scalar(select(ignored.c.item_id).where(ignored.c.workspace == key, ignored.c.item_id == item['id'],
                                                          ignored.c.clip_id == proof['id'])):
                raise HTTPException(409, 'candidate already rejected')
            item = {**item, 'status': 'review', 'candidate_id': proof['id'], 'revision': item['revision'] + 1}
            db.upsert(conn, items, key, item['id'], item)
            db.publish(conn, key, 'item', item)
            return item

    @app.post('/v1/operations')
    def apply(op: Operation, user=Depends(auth)):
        key = user['workspace']
        fingerprint = digest(json.dumps(op.model_dump(mode='json'), sort_keys=True, ensure_ascii=False))
        with db.tx(write=True) as conn:
            db.lock(conn, key)
            ensure_session(conn, user)
            previous = conn.execute(select(receipts.c.fingerprint, receipts.c.value).where(
                receipts.c.workspace == key, receipts.c.operation_id == op.operation_id)).first()
            if previous:
                if previous.fingerprint != fingerprint:
                    raise HTTPException(409, 'operation ID reused for a different payload')
                return previous.value
            item = db.get(conn, items, key, op.item_id)
            if op.action == 'create':
                if item:
                    return conflict(item)
                new = op.item
                if new.status not in ('open', 'waiting') or new.candidate_id or new.proposed_start:
                    raise HTTPException(422, 'client cannot create an already processed item')
                if new.kind == 'waiting':
                    validate_wait_source(conn, db, key, new)
                elif new.source_id or new.mailbox_id or new.thread_id:
                    raise HTTPException(422, 'manual items do not carry imported provenance')
                value = new.model_dump(mode='json')
            else:
                if item is None:
                    raise HTTPException(404, 'item not found')
                if item['revision'] != op.base_revision:
                    return conflict(item)
                value = transition(item, op)
                if op.action == 'reject_candidate':
                    conn.execute(ignored.insert().values(workspace=key, item_id=item['id'], clip_id=item['candidate_id']))
            value['revision'] = op.base_revision + 1
            db.upsert(conn, items, key, op.item_id, value)
            cursor = db.publish(conn, key, 'item', value)
            result = {'item': value, 'cursor': cursor}
            conn.execute(receipts.insert().values(workspace=key, operation_id=op.operation_id, fingerprint=fingerprint, value=result))
            return result

    return app


def conflict(item):
    return JSONResponse(status_code=409, content={'detail': 'item changed on another device', 'current': item})


def validate_wait_source(conn, db, workspace, value):
    source = db.get(conn, clips, workspace, value.source_id)
    if source is None or source['mailbox_id'] != value.mailbox_id or source['thread_id'] != value.thread_id:
        raise HTTPException(422, 'follow-up source is outside the mailbox or thread')


def transition(item, op):
    value = item.copy()
    kind, status = value['kind'], value['status']
    action = op.action
    if action == 'complete' and kind == 'todo' and status == 'open':
        value['status'] = 'done'
    elif action == 'reopen' and kind == 'todo' and status == 'done':
        value['status'] = 'open'
    elif action == 'cancel' and status in ('open', 'waiting', 'review'):
        value.update(status='cancelled', candidate_id=None, proposed_start=None)
    elif action == 'receive' and kind == 'waiting' and status in ('waiting', 'review'):
        value['status'] = 'received'
    elif action == 'reject_candidate' and kind == 'waiting' and status == 'review':
        value.update(status='waiting', candidate_id=None)
    elif action == 'reschedule' and kind == 'event' and status == 'open':
        value.update(starts_at=op.starts_at, ends_at=op.ends_at, proposed_start=None)
    elif action in ('accept_move', 'ignore_move') and kind == 'event' and status == 'open' and value.get('proposed_start'):
        if action == 'accept_move':
            current = ItemInput.model_validate(value)
            value['starts_at'] = current.proposed_start
            value['ends_at'] = current.proposed_start + (current.ends_at - current.starts_at) if current.ends_at else None
        value['proposed_start'] = None
    else:
        raise HTTPException(422, 'action not available in this state')
    return ItemInput.model_validate(value).model_dump(mode='json')
