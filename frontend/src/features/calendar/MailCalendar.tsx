import { useEffect, useState } from "react";
import { AgendaDayPicker, dayKey, isOnDay } from "./AgendaDayPicker";
import { statusName, type RecordRow } from "../activity/MailTrace";
type Api = (path: string, body?: unknown) => Promise<any>;
const localTime = (value: string) => {
  if (!value || Number.isNaN(new Date(value).getTime())) return "";
  const d = new Date(value);
  return new Date(d.getTime() - d.getTimezoneOffset() * 60000)
    .toISOString()
    .slice(0, 16);
};
export function MailCalendar({
  api,
  account,
  onTrace,
  mobile = false,
}: {
  api: Api;
  account: string;
  onTrace: (id: string) => void;
  mobile?: boolean;
}) {
  const [items, setItems] = useState<RecordRow[]>([]),
    [error, setError] = useState(""),
    [notice, setNotice] = useState(""),
    [busy, setBusy] = useState(false);
  const [draft, setDraft] = useState({ id: "", title: "", start: "", end: "" });
  const [day, setDay] = useState(() => dayKey(new Date()));
  const [allDays, setAllDays] = useState(false);
  const [editing, setEditing] = useState(false);
  const visible = mobile && !allDays ? items.filter((item) => isOnDay(item.body.start, item.body.end, day)) : items;
  useEffect(() => {
    let active = true;
    setDraft({ id: "", title: "", start: "", end: "" });
    setNotice("");
    setEditing(false);
    async function load() {
      try {
        const data = await api(
          "mail/followups" + (account ? "?account_id=" + account : ""),
        );
        if (active)
          setItems(data.items.filter((r: RecordRow) =>
            r.kind === "calendar" && ["active", "candidate"].includes(r.status)));
      } catch (e) {
        if (active) setError(String(e));
      }
    }
    void load();
    const timer = setInterval(() => void load(), 3000);
    return () => {
      active = false;
      clearInterval(timer);
    };
  }, [account, api]);
  async function save() {
    setBusy(true);
    setError("");
    try {
      const saved = await api("mail/calendar" + (draft.id ? "/" + draft.id : ""), {
        account_id: account,
        title: draft.title,
        start: new Date(draft.start).toISOString(),
        end: new Date(draft.end).toISOString(),
      });
      setItems((current) => {
        const previous = current.find((item) => item.id === saved.id);
        const item: RecordRow = {
          id: saved.id, kind: "calendar", status: saved.status, scope: `web:mail:${account}`,
          created_at: previous?.created_at ?? new Date().toISOString(),
          body: { ...previous?.body, title: draft.title, start: new Date(draft.start).toISOString(),
            end: draft.end ? new Date(draft.end).toISOString() : null },
        };
        return [item, ...current.filter((item) => item.id !== saved.id)];
      });
      if (mobile) setDay(dayKey(new Date(draft.start)));
      setEditing(false);
      setNotice("本地日程已保存，提醒会随时间自动更新。");
      setDraft({ id: "", title: "", start: "", end: "" });
    } catch (e) {
      setError(String(e));
    } finally {
      setBusy(false);
    }
  }
  async function remove(item: RecordRow) {
    setBusy(true);
    setError("");
    try {
      const result = await api(`mail/records/${item.id}/trash`, {});
      setItems((current) => current.filter((row) => row.id !== item.id));
      setNotice("日程已移入本地回收站，关联提醒已停用，可在记录管理中恢复。");
    } catch (e) {
      setError(String(e));
    } finally {
      setBusy(false);
    }
  }
  return (
    <>
      {mobile && <section className="panel zx-calendar-overview">
        <div className="zx-card-header"><h2>日程安排</h2><button type="button" disabled={!account} onClick={() => {
          setDraft({ id: "", title: "", start: `${day}T09:00`, end: `${day}T10:00` }); setEditing(true);
        }}>＋ 新建日程</button></div>
        <AgendaDayPicker day={day} onDay={(value) => { setDay(value); setAllDays(false); }} />
        <div className="zx-calendar-controls"><button type="button" onClick={() => { setDay(dayKey(new Date())); setAllDays(false); }}>回到今天</button>
          <button type="button" aria-pressed={allDays} onClick={() => setAllDays(!allDays)}>{allDays ? "只看选中日期" : "全部日程和建议"}</button></div>
        {!account && <p>选择邮箱后即可新建或编辑日程。</p>}
      </section>}
      {mobile && !editing && error && <p className="alert" role="alert">{error}</p>}
      {mobile && !editing && notice && <p className="notice" role="status">{notice}</p>}
      {(!mobile || editing) && <section className="panel zx-calendar-editor">
        <h3>{draft.id ? "修改日程" : "新建日程"}</h3>
        <p>仅保存在本地；你主动创建和修改时立即生效，时间按本机时区输入。</p>
        {error && <p role="alert">{error}</p>}
        {notice && <p role="status">{notice}</p>}
        <form
          onSubmit={(e) => {
            e.preventDefault();
            void save();
          }}
        >
          <label className="mail-field">
            日程标题
            <input
              required maxLength={200}
              value={draft.title}
              onChange={(e) => setDraft({ ...draft, title: e.target.value })}
            />
          </label>
          <div className="pricing-grid">
            {(["start", "end"] as const).map((key) => (
              <label key={key}>
                {key === "start" ? "开始时间" : "结束时间"}
                <input
                  required
                  type="datetime-local"
                  value={draft[key]}
                  onChange={(e) =>
                    setDraft({ ...draft, [key]: e.target.value })
                  }
                />
              </label>
            ))}
          </div>
          <button disabled={!account || busy}>保存日程</button>
          {!account && <small>请先选择邮箱。</small>}
          {(draft.id || mobile) && (
            <button
              type="button"
              onClick={() => {
                setDraft({ id: "", title: "", start: "", end: "" });
                setEditing(false);
              }}
            >
              取消编辑
            </button>
          )}
        </form>
      </section>}
      {!editing && mobile && <h2 className="zx-calendar-list-heading">{allDays ? "全部日程与建议" : `${day.slice(5).replace("-", " 月 ")} 日的日程`}</h2>}
      {visible.length === 0 && (
        <section className="panel empty">当前范围暂无已生效日程。</section>
      )}
      {!editing && mobile && <h2 className="zx-calendar-list-heading">{allDays ? "全部日程与建议" : `${day.slice(5).replace("-", " 月 ")} 日的日程`}</h2>}
      {(mobile ? [...visible].sort((a, b) => String(a.body.start || "").localeCompare(String(b.body.start || ""))) : visible).map((item) => (
        <section className="panel" key={item.id}>
          <h3>{item.body.title}</h3>
          <p>
            {item.body.start ? new Date(item.body.start).toLocaleString("zh-CN") : "开始时间待补充"} —{" "}
            {item.body.end ? new Date(item.body.end).toLocaleString("zh-CN") : "结束时间未提供"} ·{" "}
            {statusName(item.status)}
          </p>
          <div className="actions">
            <button
              disabled={!account}
              onClick={() => {
                setEditing(true);
                setDraft({
                  id: item.id,
                  title: item.body.title,
                  start: localTime(item.body.start),
                  end: localTime(item.body.end),
                });
                if (mobile) window.scrollTo({ top: 0 });
              }}
            >
              编辑日程
            </button>
            {item.body.run_id && (
              <button onClick={() => onTrace(item.body.run_id)}>
                查看来源 Trace
              </button>
            )}
            {!item.body.run_id && item.body.source_message && (
              <button onClick={() => onTrace(item.body.source_message)}>
                查看来源 Trace
              </button>
            )}
            <button disabled={busy} onClick={() => void remove(item)}>
              {item.status === "candidate" ? "忽略建议" : "移入回收站"}
            </button>
          </div>
        </section>
      ))}
    </>
  );
}
