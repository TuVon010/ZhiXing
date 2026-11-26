import re
from datetime import datetime, timezone
from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, Field, StringConstraints, field_validator, model_validator

ID = Annotated[str, StringConstraints(pattern=r'^[a-zA-Z0-9_:.\-]{1,120}$')]
Title = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=240)]
Kind = Literal['todo', 'event', 'waiting']
Status = Literal['open', 'done', 'waiting', 'review', 'received', 'cancelled']
Priority = Literal['high', 'normal', 'low']
STATES = {'todo': {'open', 'done', 'cancelled'}, 'event': {'open', 'cancelled'},
          'waiting': {'waiting', 'review', 'received', 'cancelled'}}


class Strict(BaseModel):
    model_config = ConfigDict(extra='forbid')


class ItemInput(Strict):
    id: ID
    kind: Kind
    title: Title
    status: Status
    starts_at: datetime | None = None
    ends_at: datetime | None = None
    due_at: datetime | None = None
    location: str = Field(default='', max_length=240)
    person: str = Field(default='', max_length=180)
    mailbox_id: ID | None = None
    source_id: ID | None = None
    thread_id: ID | None = None
    candidate_id: ID | None = None
    proposed_start: datetime | None = None
    revision: int = Field(default=0, ge=0)

    @field_validator('starts_at', 'ends_at', 'due_at', 'proposed_start')
    @classmethod
    def aware(cls, value):
        if value is None:
            return None
        if value.utcoffset() is None:
            raise ValueError('time must include a timezone')
        return value.astimezone(timezone.utc)

    @model_validator(mode='after')
    def valid_state(self):
        if self.status not in STATES[self.kind]:
            raise ValueError('status does not match kind')
        if self.kind == 'event':
            if self.starts_at is None or (self.ends_at and self.ends_at <= self.starts_at):
                raise ValueError('event needs a start; end must be after start')
        elif self.starts_at or self.ends_at or self.proposed_start or self.location:
            raise ValueError('event fields require an event')
        if self.kind == 'waiting':
            if not (self.person.strip() and self.due_at and self.mailbox_id and self.thread_id and self.source_id):
                raise ValueError('waiting needs person, check time, and a scoped source')
            if self.status == 'review' and not self.candidate_id:
                raise ValueError('review needs a candidate')
        elif self.person or self.candidate_id:
            raise ValueError('follow-up fields require a waiting item')
        return self


class MailboxConfig(Strict):
    id: ID | None = None
    address: Annotated[str, StringConstraints(strip_whitespace=True, max_length=254,
                       pattern=r"^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,63}$")]
    provider: Literal['qq', '163', 'imap']
    imap_host: str
    imap_port: int = Field(ge=1, le=65535)
    imap_tls: Literal['tls', 'starttls']
    smtp_host: str
    smtp_port: int = Field(ge=1, le=65535)
    smtp_tls: Literal['tls', 'starttls']
    revision: int = Field(default=0, ge=0)

    @field_validator('address')
    @classmethod
    def normalized(cls, value):
        return value.lower()

    @field_validator('imap_host', 'smtp_host')
    @classmethod
    def valid_host(cls, value):
        value = value.strip().lower()
        labels = value.split('.')
        if len(value) > 253 or len(labels) < 2 or not all(
            re.fullmatch(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?', part) for part in labels
        ):
            raise ValueError('enter a server hostname without a URL or port')
        return value


class Clip(Strict):
    id: ID
    mailbox_id: ID
    thread_id: ID
    subject: Title
    sender: str = Field(max_length=180)
    excerpt: str = Field(max_length=300)
    summary: str = Field(default='', max_length=500)
    perception_reason: str = Field(default='', max_length=500)
    perception_status: Literal['unprocessed', 'analyzed', 'corrected'] = 'unprocessed'
    category: str = Field(default='', max_length=60)
    priority: Priority | None = None
    needs_reply: bool = False
    read: bool = True
    received_at: datetime

    @field_validator('received_at')
    @classmethod
    def aware(cls, value):
        return ItemInput.aware(value)


class PhoneMail(Strict):
    id: Annotated[str, StringConstraints(pattern=r'^phone:[a-f0-9]{32}$')]
    mailbox_id: ID
    thread_id: Annotated[str, StringConstraints(pattern=r'^thread:[a-f0-9]{32}$')]
    subject: Title
    sender: str = Field(max_length=180)
    received_at: datetime

    @field_validator('received_at')
    @classmethod
    def aware(cls, value):
        return ItemInput.aware(value)


class PhoneBatch(Strict):
    messages: list[PhoneMail] = Field(max_length=20)


class Login(Strict):
    pairing_code: str = Field(min_length=1, max_length=256)
    device_name: Title


class Operation(Strict):
    operation_id: ID
    item_id: ID
    base_revision: int = Field(ge=0)
    action: Literal['create', 'complete', 'reopen', 'reschedule', 'accept_move', 'ignore_move',
                    'cancel', 'receive', 'reject_candidate']
    item: ItemInput | None = None
    starts_at: datetime | None = None
    ends_at: datetime | None = None

    @field_validator('starts_at', 'ends_at')
    @classmethod
    def aware(cls, value):
        return ItemInput.aware(value)

    @model_validator(mode='after')
    def action_args(self):
        if self.action == 'create':
            if not self.item or self.item.id != self.item_id or self.base_revision or self.item.revision:
                raise ValueError('create requires a new item with the same ID')
        elif self.item:
            raise ValueError('item is only allowed when creating')
        if self.action == 'reschedule':
            if self.starts_at is None or (self.ends_at and self.ends_at <= self.starts_at):
                raise ValueError('reschedule requires a valid interval')
        elif self.starts_at or self.ends_at:
            raise ValueError('times are only allowed when rescheduling')
        return self


class ImportBatch(Strict):
    mailboxes: list[MailboxConfig] = Field(default_factory=list, max_length=50)
    items: list[ItemInput] = Field(default_factory=list, max_length=300)
    clips: list[Clip] = Field(default_factory=list, max_length=300)


class Candidate(Strict):
    item_id: ID
    clip_id: ID
    base_revision: int = Field(ge=1)
