import { useEffect, useRef, useState } from "react";
import { useWorkspace } from "../../app/workspace/context";
import { NavIcon } from "../../app/workspace/MobileNavigation";
import type { Row } from "../../shared/mail";
import { TodoEditor } from "../work-items/TodoEditor";

const zone = "Asia/Shanghai"; // The existing desktop workday uses this zone.
const dateBanner = new Intl.DateTimeFormat("zh-CN", { month: "long", day: "numeric", weekday: "long", timeZone: zone });
const hourMinute = new Intl.DateTimeFormat("zh-CN", { hour: "2-digit", minute: "2-digit", timeZone: zone });
const dateTime = new Intl.DateTimeFormat("zh-CN", { month: "short", day: "numeric", hour: "2-digit", minute: "2-digit", timeZone: zone });

const format = (value: string | null | undefined, formatter: Intl.DateTimeFormat) =>
  value && Number.isFinite(Date.parse(value)) ? formatter.format(new Date(value)) : "";

export function MobileToday() {
  const { home, accounts, busy, act, api, navigate, openWork, openLinkedMail } = useWorkspace();
  const [adding, setAdding] = useState(false);
  const dialog = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    const element = dialog.current;
    if (adding && element && !element.open) element.showModal();
    return () => { if (element?.open) element.close(); };
  }, [adding]);
  const todos = (home?.todos as Row[] | undefined ?? []).filter((item) => item.status === "active").sort((left, right) => {
    const due = (item: Row) => item.body.deadline ? Date.parse(item.body.deadline) || Infinity : Infinity;
    return due(left) - due(right);
  });
  const waiting = (home?.replies as Row[] | undefined ?? []).filter((item) => item.status === "waiting");
  const inboxReplies = home?.stats?.reply ?? 0;
  const review = (home?.review as Row[] | undefined ?? []).length;
  const calendar = (home?.today_calendar as Row[] | undefined ?? []);
  const important = (home?.important as Row[] | undefined ?? []);
  return <div className="zx-today">
    <section className="zx-today-intro">
      <div><span>{dateBanner.format(new Date())}</span><h2>事情一件一件来</h2><p>从邮件中，找到下一步。</p></div>
      <button type="button" className="zx-today-add" aria-label="新建待办" title="新建待办" onClick={() => accounts.length ? setAdding(true) : navigate("accounts")}>
        <NavIcon name="plus" />
      </button>
    </section>
    <button type="button" className="zx-search-shortcut" onClick={() => navigate("assistant")}><NavIcon name="search" /><span>找邮件或查依据</span><NavIcon name="next" /></button>
    {review > 0 && <button type="button" className="zx-review-shortcut" onClick={() => openWork("review")}>
      <NavIcon name="clock" />{review} 条事项待核实<NavIcon name="next" />
    </button>}
    <section className="panel zx-today-card" aria-labelledby="phone-todo-heading">
      <div className="zx-card-header"><h2 id="phone-todo-heading">我的待办</h2><button onClick={() => openWork("todos")} type="button">全部待办<NavIcon name="next" /></button></div>
      {!home ? <p className="zx-quiet">正在读取待办…</p> : !todos.length && <p className="zx-quiet">当前没有未完成待办。</p>}
      {todos.slice(0, 3).map((item) => <div className="zx-today-item" key={item.id}>
        <button type="button" className="zx-done" disabled={busy} aria-label={`完成${item.body.title}`}
          onClick={() => void act(() => api(`mail/todos/${item.id}/complete`, {}), "待办已完成")}>○</button>
        <div><strong>{item.body.title}</strong><small>{format(item.body.deadline, dateTime) || "无截止时间"}</small></div>
      </div>)}
    </section>
    <section className="panel zx-today-card" aria-label="邮件跟进">
      <button type="button" className="zx-setting-row" onClick={() => openWork("replies")}>
        <span><strong>等待对方回复</strong><small>{inboxReplies ? `还有 ${inboxReplies} 封邮件待你回复` : "查看邮件往来的跟进状态"}</small></span>
        <b>{waiting.length} 条等待中</b><NavIcon name="next" />
      </button>
    </section>
    <section className="panel zx-today-card" aria-labelledby="phone-calendar-heading">
      <div className="zx-card-header"><h2 id="phone-calendar-heading">今日日程</h2><button onClick={() => navigate("calendar")} type="button">打开日历<NavIcon name="next" /></button></div>
      {!home ? <p className="zx-quiet">正在读取日程…</p> : !calendar.length && <p className="zx-quiet">今天没有固定日程。</p>}
      {calendar.slice(0, 3).map((item) => <div className="zx-today-item" key={item.id}><time>{format(item.body.start, hourMinute)}</time>
        <div><strong>{item.body.title}</strong>{item.body.location && <small>{item.body.location}</small>}</div>
      </div>)}
    </section>
    {important.length > 0 && <section className="panel zx-today-card" aria-labelledby="phone-priority-heading">
      <div className="zx-card-header"><h2 id="phone-priority-heading">重要邮件</h2><button onClick={() => navigate("inbox")} type="button">全部邮件<NavIcon name="next" /></button></div>
      {important.slice(0, 3).map((mail) => <button className="zx-setting-row" key={mail.id} type="button" onClick={() => void openLinkedMail(mail.id)}>
        <span><strong>{mail.body.subject || "无主题"}</strong><small>{mail.body.sender_display || mail.body.sender}</small></span><NavIcon name="next" />
      </button>)}
    </section>}
    {adding && <dialog ref={dialog} className="zx-form-dialog" aria-labelledby="phone-add-title" onCancel={() => setAdding(false)}>
      <div className="zx-card-header"><h2 id="phone-add-title">新建待办</h2><button type="button" onClick={() => setAdding(false)}>取消</button></div>
      <TodoEditor chooseAccount done={() => setAdding(false)} />
    </dialog>}
  </div>;
}
