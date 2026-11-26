from contextlib import contextmanager
from uuid import uuid4

from sqlalchemy import (JSON, Column, ForeignKey, Integer, MetaData, String, Table,
                        create_engine, event, select)

meta = MetaData()
workspaces = Table('workspace', meta, Column('id', String(100), primary_key=True),
                   Column('epoch', String(40), nullable=False), Column('cursor', Integer, nullable=False))
sessions = Table('device_session', meta, Column('token_hash', String(64), primary_key=True),
                 Column('workspace', ForeignKey('workspace.id'), nullable=False),
                 Column('device_id', String(40), nullable=False, unique=True),
                 Column('device_name', String(240), nullable=False), Column('expires', Integer, nullable=False))
items = Table('agenda_item', meta, Column('workspace', ForeignKey('workspace.id'), primary_key=True),
              Column('id', String(120), primary_key=True), Column('value', JSON, nullable=False))
clips = Table('mail_clip', meta, Column('workspace', ForeignKey('workspace.id'), primary_key=True),
              Column('id', String(120), primary_key=True), Column('value', JSON, nullable=False))
mailboxes = Table('mailbox_config', meta, Column('workspace', ForeignKey('workspace.id'), primary_key=True),
                  Column('id', String(120), primary_key=True), Column('value', JSON, nullable=False))
feed = Table('change_feed', meta, Column('workspace', ForeignKey('workspace.id'), primary_key=True),
             Column('seq', Integer, primary_key=True), Column('entity', String(16), nullable=False),
             Column('value', JSON, nullable=False))
receipts = Table('operation_receipt', meta, Column('workspace', ForeignKey('workspace.id'), primary_key=True),
                 Column('operation_id', String(120), primary_key=True), Column('fingerprint', String(64), nullable=False),
                 Column('value', JSON, nullable=False))
ignored = Table('dismissed_reply', meta, Column('workspace', ForeignKey('workspace.id'), primary_key=True),
                Column('item_id', String(120), primary_key=True), Column('clip_id', String(120), primary_key=True))


class Store:
    def __init__(self, url):
        self.engine = create_engine(url, pool_pre_ping=True)
        self.is_sqlite = self.engine.dialect.name == 'sqlite'
        if self.is_sqlite:
            @event.listens_for(self.engine, 'connect')
            def pragmas(connection, _):
                connection.execute('PRAGMA foreign_keys=ON')
                connection.execute('PRAGMA busy_timeout=10000')
        meta.create_all(self.engine)

    @contextmanager
    def tx(self, *, write=False):
        with self.engine.begin() as conn:
            if self.is_sqlite:
                conn.exec_driver_sql('BEGIN IMMEDIATE' if write else 'BEGIN')
            yield conn

    def add_workspace(self, ident):
        with self.tx(write=True) as conn:
            if conn.scalar(select(workspaces.c.id).where(workspaces.c.id == ident)) is None:
                conn.execute(workspaces.insert().values(id=ident, epoch=uuid4().hex, cursor=0))

    def lock(self, conn, ident):
        query = select(workspaces).where(workspaces.c.id == ident)
        if not self.is_sqlite:
            query = query.with_for_update()
        return conn.execute(query).mappings().one()

    @staticmethod
    def get(conn, table, workspace, ident):
        return conn.scalar(select(table.c.value).where(table.c.workspace == workspace, table.c.id == ident))

    @staticmethod
    def upsert(conn, table, workspace, ident, value):
        result = conn.execute(table.update().where(table.c.workspace == workspace, table.c.id == ident).values(value=value))
        if not result.rowcount:
            conn.execute(table.insert().values(workspace=workspace, id=ident, value=value))

    @staticmethod
    def publish(conn, workspace, entity, value):
        seq = conn.scalar(workspaces.update().where(workspaces.c.id == workspace)
                          .values(cursor=workspaces.c.cursor + 1).returning(workspaces.c.cursor))
        conn.execute(feed.insert().values(workspace=workspace, seq=seq, entity=entity, value=value))
        return seq
