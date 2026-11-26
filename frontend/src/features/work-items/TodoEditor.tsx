import { useState } from "react";
import { useWorkspace } from "../../app/workspace/context";

export function TodoEditor({ chooseAccount = false, done }: { chooseAccount?: boolean; done?: () => void }) {
  const { accounts, account, busy, error, setError, act, api } = useWorkspace();
  const [picked, setPicked] = useState(account || (accounts.length === 1 ? accounts[0].id : ""));
  const mailbox = chooseAccount ? picked : account;
  return <form onSubmit={(event) => {
    event.preventDefault();
    const form = event.currentTarget;
    const data = new FormData(form);
    const title = String(data.get("title") || "").trim();
    if (!title) { setError("请输入待办名称。"); return; }
    if (!mailbox) return;
    void act(() => api("mail/followups", {
      account_id: mailbox, title, deadline: data.get("deadline") ? new Date(String(data.get("deadline"))).toISOString() : null,
    }), "待办已创建").then((result) => { if (result) { form.reset(); done?.(); } });
  }}>
    {chooseAccount && <label className="mail-field">待办归属邮箱<select required value={picked} onChange={(event) => setPicked(event.target.value)}>
      <option value="">选择邮箱</option>{accounts.map((row) => <option key={row.id} value={row.id}>{row.body.name || row.body.address}</option>)}
    </select></label>}
    <label className="mail-field">任务<input name="title" required maxLength={500} placeholder="例如：周五前补充实验对比" /></label>
    <label className="mail-field">截止时间<input name="deadline" type="datetime-local" /></label>
    {chooseAccount && error && <p role="alert" className="alert">{error}</p>}
    <button className="primary" disabled={!mailbox || busy}>添加待办</button>
  </form>;
}
