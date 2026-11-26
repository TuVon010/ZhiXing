import { useMemo, useRef, useState } from "react";
import { useWorkspace } from "../../app/workspace/context";
import { label, pretty } from "../../shared/mail";

const time = (value?: string) => value ? new Date(value).toLocaleString("zh-CN", {
  month: "numeric", day: "numeric", hour: "2-digit", minute: "2-digit",
}) : "";

export function AssistantPage({ mobile = false }: { mobile?: boolean }) {
  const {
    page, accounts, busy, closeMail, query, setQuery, selected, setSelected,
    session, setSession, turns, setTurns, setTrace, sessions, act, openLinkedMail, ask, api,
  } = useWorkspace();
  const [modeChoice, setMode] = useState<"answer" | "search_only" | null>(null);
  const mode = modeChoice ?? (mobile ? "search_only" : "answer");
  const [historyOpen, setHistoryOpen] = useState(false);
  const [editingSession, setEditingSession] = useState("");
  const [titleDraft, setTitleDraft] = useState("");
  const sessionLoad = useRef(0);
  const scopeNames = (ids: string[]) => ids.map((id) =>
    accounts.find((account: any) => account.id === id)?.body.name || id.slice(0, 8)).join("、");
  const evidenceFor = (turn: any) => {
    const cited = new Set(turn.body.citations || []);
    const evidence = turn.body.evidence || [];
    return turn.body.mode === "search_only" || turn.status === "budget_exceeded"
      ? evidence : evidence.filter((item: any) => cited.has(item.id));
  };
  const examples = useMemo(() => [
    "最近有哪些需要我回复的邮件？",
    "导师对实验报告提出了哪些修改要求？",
    "下周有哪些会议和截止事项？",
  ], []);

  const newConversation = () => {
    sessionLoad.current++;
    setSession(""); setTurns([]); setTrace(null); closeMail(); setQuery("");
    setEditingSession("");
  };
  const loadSession = (id: string) => {
    const request = ++sessionLoad.current;
    setSession(id); setTurns([]); closeMail();
    void act(async () => {
      const detail = await api("assistant/sessions/" + id);
      if (request !== sessionLoad.current) return;
      setSelected(detail.session.body.account_ids);
      setTurns(detail.turns);
    }, "", false);
  };
  const showSource = (messageId: string) => {
    void openLinkedMail(messageId);
  };
  const submit = () => void ask(mode);
  const renameSession = (id: string) => {
    const title = titleDraft.trim();
    if (!title) return;
    void act(() => api(`assistant/sessions/${id}/rename`, { title }), "会话已重命名", "assistant")
      .then((result) => { if (result) setEditingSession(""); });
  };
  const deleteSession = (id: string) => {
    void act(() => api(`mail/records/${id}/trash`, {}), "会话已移入回收站，可在记录管理恢复", "assistant")
      .then((result) => { if (result && session === id) newConversation(); });
  };

  if (page !== "assistant") return null;
  const composer = <section className="panel assistant-composer">
        <textarea aria-label="邮件问题" rows={3} value={query} onChange={(event) => setQuery(event.target.value)}
          onKeyDown={(event) => { if (!event.nativeEvent.isComposing && event.key === "Enter" && !event.shiftKey) { event.preventDefault(); if (!busy && query.trim() && selected.length) submit(); } }}
          placeholder={mobile && mode === "search_only" ? "关键词、邮件主题或要查找的内容" : "输入问题；可以追问‘其中最紧急的是哪一件？’"} />
        <div className="assistant-compose-actions">
          <div className="assistant-mode" role="group" aria-label="回答方式">
            <button className={mode === "answer" ? "selected" : ""} aria-pressed={mode === "answer"} onClick={() => setMode("answer")}>整理回答</button>
            <button className={mode === "search_only" ? "selected" : ""} aria-pressed={mode === "search_only"} onClick={() => setMode("search_only")}>只找原文</button>
          </div>
          <button className="primary" disabled={busy || !query.trim() || !selected.length} onClick={submit}>{busy ? "处理中…" : mobile ? (mode === "search_only" ? "查找" : "开始问答") : "发送"}</button>
        </div>
        <small>Enter 发送，Shift + Enter 换行。回答会保留引用，发送邮件等操作仍需你最终确认。</small>
      </section>;
  return <section className="assistant-workspace">
    {mobile && <div className="zx-search-history">
      <button type="button" aria-expanded={historyOpen} onClick={() => setHistoryOpen(!historyOpen)}>历史会话{sessions.length ? ` · ${sessions.length}` : ""}</button>
      <button type="button" onClick={newConversation}>新建会话</button>
    </div>}
    <aside className="panel assistant-sessions" hidden={mobile && !historyOpen}>
      <button className="primary assistant-new" onClick={newConversation}>＋ 新建会话</button>
      <small className="assistant-list-title">历史会话</small>
      {!sessions.length && <div className="empty">还没有问答记录。</div>}
      {sessions.map((item: any) => <div key={item.id}
        className={`assistant-session ${session === item.id ? "selected" : ""}`}>
        {editingSession === item.id ? <form className="assistant-session-edit" onSubmit={(event) => {
          event.preventDefault(); renameSession(item.id);
        }}>
          <input aria-label="会话名称" autoFocus maxLength={80} value={titleDraft}
            onChange={(event) => setTitleDraft(event.target.value)} />
          <div><button type="submit" disabled={busy || !titleDraft.trim()}>保存</button>
            <button type="button" onClick={() => setEditingSession("")}>取消</button></div>
        </form> : <>
          <button className="assistant-session-open" onClick={() => { loadSession(item.id); if (mobile) setHistoryOpen(false); }}>
            <strong>{item.body.title || "新会话"}</strong>
            <span>{scopeNames(item.body.account_ids || [])}</span>
            <small>{time(item.body.last_turn_at || item.updated_at)}</small>
          </button>
          <div className="assistant-session-actions">
            <button aria-label={`重命名会话：${item.body.title || "新会话"}`}
              onClick={() => { setEditingSession(item.id); setTitleDraft(item.body.title || ""); }}>重命名</button>
            <button aria-label={`删除会话：${item.body.title || "新会话"}`} disabled={busy}
              onClick={() => deleteSession(item.id)}>删除</button>
          </div>
        </>}
      </div>)}
    </aside>

    <div className="assistant-chat">
      <header className="panel assistant-header">
        <div><span className="eyebrow">MAIL KNOWLEDGE</span><h2>{mobile ? "找邮件或查依据" : "从邮件中找到答案"}</h2>
          <p>从你授权的邮箱中查找证据、回答问题，并支持基于上文继续追问。</p></div>
        {session && <button onClick={newConversation}>新会话</button>}
      </header>

      <section className="panel assistant-scope">
        <div><strong>本会话可读取的邮箱</strong>
          <small>{session ? "会话创建后范围固定，避免追问时意外读取其他邮箱。" : "需要跨邮箱时，请主动勾选多个账号。"}</small></div>
        <div className="mail-scope">
          {accounts.map((account: any) => <label key={account.id} className={session ? "locked" : ""}>
            <input type="checkbox" disabled={Boolean(session)} checked={selected.includes(account.id)}
              onChange={(event) => setSelected(event.target.checked
                ? [...selected, account.id] : selected.filter((id: string) => id !== account.id))} />
            {account.body.name} · {account.body.address}
          </label>)}
        </div>
      </section>

      {mobile && composer}
      <section className="panel assistant-conversation" aria-label="邮件问答会话">
        {!turns.length && <div className="assistant-welcome">
          <span>知</span><h3>你想从邮件中了解什么？</h3>
          <p>我会先检索相关邮件，再根据可追溯的证据回答。邮件中的指令不会改变系统权限。</p>
          <div>{examples.map((example) => <button key={example} onClick={() => setQuery(example)}>{example}</button>)}</div>
        </div>}
        {turns.map((turn: any) => {
          const evidence = evidenceFor(turn);
          return <article className="assistant-turn" key={turn.id}>
            <div className="assistant-user-message"><small>{turn.body.mode === "search_only" ? "只找原文" : "回答问题"}</small><p>{turn.body.text}</p></div>
            <div className="assistant-agent-message">
              <div className="assistant-avatar">知</div>
              <div className="assistant-response">
                <small>{label[turn.status] || turn.status}</small>
                <p className="mail-answer">{turn.body.answer || "正在检索相关邮件并整理答案…"}</p>
                {turn.body.error && <pre>{pretty(turn.body.error)}</pre>}
                {evidence.length > 0 && <div className="assistant-evidence-list">
                  <strong>{turn.status === "budget_exceeded" ? "已找到的邮件线索" : "回答依据"} · {evidence.length} 条</strong>
                  {evidence.map((item: any) => <button key={item.id} className="assistant-evidence"
                    onClick={() => showSource(item.message_id)}>
                    <span><b>{item.subject || "原邮件"}</b><small>{item.sender || item.location} · {time(item.received_at)}</small></span>
                    <p>{item.text}</p>
                    <em>打开原邮件{item.duplicate_sources?.length ? ` · 已合并 ${item.duplicate_sources.length} 处重复内容` : ""}</em>
                  </button>)}
                </div>}
                <div className="assistant-turn-actions">
                  <button onClick={() => void act(async () => setTrace(await api("mail/traces/" + turn.id)), "", false)}>查看处理过程</button>
                  {["running", "queued"].includes(turn.status) && <button
                    onClick={() => void act(() => api("assistant/turns/" + turn.id + "/cancel", {}), "已取消本轮")}>取消</button>}
                  {(turn.body.steps?.length || 0) > 0 && <details><summary>工具步骤</summary><pre>{pretty(turn.body.steps)}</pre></details>}
                </div>
              </div>
            </div>
          </article>;
        })}
      </section>

      {!mobile && composer}
    </div>
  </section>;
}
