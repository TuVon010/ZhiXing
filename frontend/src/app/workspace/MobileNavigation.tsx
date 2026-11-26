import type { ReactNode } from "react";
import { useWorkspace } from "./context";
import { layoutModes, type LayoutMode } from "./layout";

type IconName = "home" | "mail" | "calendar" | "search" | "settings" | "bell" | "back" | "next" | "plus" | "refresh" | "check" | "clock";

const icons: Record<IconName, ReactNode> = {
  home: <><path d="m3 10 9-7 9 7M5 9v11h14V9"/><path d="M10 20v-6h4v6"/></>,
  mail: <><rect x="3" y="5" width="18" height="14" rx="3"/><path d="m4 7 8 6 8-6"/></>,
  calendar: <><rect x="3.5" y="5.5" width="17" height="15" rx="3"/><path d="M8 3v5m8-5v5M4 11h16M8 15h2m4 0h2m-8 3h2"/></>,
  search: <><circle cx="10.5" cy="10.5" r="5.5"/><path d="m15 15 4.5 4.5"/></>,
  settings: <><path d="m9 4 1-.7h4l1 .7.5 2 1.6 1 2-.5 .9 1v3l-1.5 1v2l1.5 1v3l-.9 1-2-.5-1.6 1-.5 2-.9.7h-4l-1-.7-.5-2-1.6-1-2 .5-.9-1v-3l1.5-1v-2l-1.5-1v-3l.9-1 2 .5 1.6-1 .5-2Z"/><circle cx="12" cy="12" r="3"/></>,
  bell: <><path d="M6 10a6 6 0 0 1 12 0v3.6l2 3.4H4l2-3.4V10Zm4 10a2 2 0 0 0 4 0"/></>,
  back: <path d="m14.5 5.5-6.5 6.5 6.5 6.5"/>,
  next: <path d="m9.5 5.5 6.5 6.5-6.5 6.5"/>,
  plus: <path d="M12 5v14M5 12h14"/>,
  refresh: <><path d="M20 5v5h-5M4 19v-5h5"/><path d="M5.5 9a7 7 0 0 1 12.2-3l2 3M18.5 15a7 7 0 0 1-12.2 3l-2-3"/></>,
  check: <path d="m5 12 4.5 4.5L19 7"/>,
  clock: <><circle cx="12" cy="12" r="8.5"/><path d="M12 7v5l3 2"/></>,
};

export function NavIcon({ name }: { name: IconName }) {
  return <svg aria-hidden="true" width="22" height="22" viewBox="0 0 24 24" fill="none"
    stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round">{icons[name]}</svg>;
}

const tabs: { page: string; label: string; icon: IconName; pages: string[] }[] = [
  { page: "home", label: "今天", icon: "home", pages: ["home", "followups", "notifications"] },
  { page: "inbox", label: "邮件", icon: "mail", pages: ["inbox", "drafts", "archive", "filter", "trash"] },
  { page: "calendar", label: "日历", icon: "calendar", pages: ["calendar"] },
  { page: "assistant", label: "检索", icon: "search", pages: ["assistant"] },
  { page: "settings", label: "设置", icon: "settings", pages: ["settings", "web-advanced", "accounts", "imports", "activity", "memory", "records"] },
];

const titles: Record<string, string> = { home: "今天", inbox: "邮件", assistant: "检索", calendar: "日历", settings: "设置", "web-advanced": "高级设置" };
export const mobileMailPages = ["inbox", "archive", "filter", "trash"];
export function mobileTitle(page: string, fallback: string) { return titles[page] || fallback; }

export function LayoutPicker({ mode, onMode }: { mode: LayoutMode; onMode: (mode: LayoutMode) => void }) {
  const label: Record<LayoutMode, string> = { auto: "自动", desktop: "电脑端", mobile: "手机端" };
  return <select className="web-layout-picker" aria-label="界面布局" value={mode}
    onChange={(event) => onMode(event.target.value as LayoutMode)}>
    {layoutModes.map((value) => <option key={value} value={value}>{label[value]}</option>)}
  </select>;
}

export function MobileTabs({ page, navigate, unread }: { page: string; navigate: (page: string) => void; unread: number }) {
  return <nav className="zx-mobile-tabs" aria-label="手机主导航">
    {tabs.map((tab) => <button key={tab.page} type="button" aria-current={tab.pages.includes(page) ? "page" : undefined}
      onClick={() => navigate(tab.page)}>
      <NavIcon name={tab.icon} /><span>{tab.label}</span>
      {tab.page === "home" && unread > 0 && <span className="zx-tab-dot" aria-hidden="true" />}
    </button>)}
  </nav>;
}

export function MobileTop({ title, reading, onBack, children }: { title: string; reading: boolean; onBack: () => void; children: ReactNode }) {
  const { page, navigate, unread, busy, act, refresh, mailReturnPage } = useWorkspace();
  const parent = tabs.find((tab) => tab.pages.includes(page));
  const backLabel = reading ? (mailReturnPage === "assistant" ? "返回检索" : mailReturnPage === "home" ? "返回今天" : "返回邮件")
    : parent && parent.page !== page && !(parent.page === "inbox") ? `返回${parent.label}` : null;
  return <header className="zx-mobile-header">
    <div className="zx-mobile-top">
      {backLabel ? <button className="zx-back" type="button" onClick={() => reading ? onBack() : navigate(parent!.page)}>
        <NavIcon name="back" />{backLabel}</button>
        : <div className="zx-mobile-brand"><img src="/zhixing-mark.svg" width="25" height="25" alt="" /><span>知行</span></div>}
      <div className="zx-top-actions">
        <button type="button" aria-label={unread ? `通知与提醒（${unread} 条未读）` : "通知与提醒"} onClick={() => navigate("notifications")}>
          <NavIcon name="bell" />{unread > 0 && <span className="zx-tab-dot" aria-hidden="true" />}
        </button>
        {!reading && <button type="button" aria-label="刷新" disabled={busy} onClick={() => void act(() => refresh(), "已刷新", false)}>
          <NavIcon name="refresh" />
        </button>}
      </div>
    </div>
    <h1>{reading ? "邮件详情" : title}</h1>
    {!reading && children}
  </header>;
}

export function MobileMailFolders({ reading }: { reading: boolean }) {
  const { page, navigate } = useWorkspace();
  if (reading || ![...mobileMailPages, "drafts"].includes(page)) return null;
  const folders: [string, string][] = [["inbox", "收件箱"], ["drafts", "草稿"], ["archive", "归档"], ["filter", "过滤"], ["trash", "回收站"]];
  return <nav className="zx-mobile-folders" aria-label="邮件文件夹">
    {folders.map(([id, text]) => <button key={id} type="button" aria-current={page === id ? "page" : undefined}
      onClick={() => navigate(id)}>{text}</button>)}
  </nav>;
}

const settingLinks: { title: string; links: [string, string, string][] }[] = [
  { title: "账号和服务", links: [["accounts", "邮箱账号", "添加、验证与管理邮箱"], ["imports", "收取与导入", "读取和导入邮件"], ["notifications", "通知与提醒", "查看本地通知记录"]] },
  { title: "进阶", links: [["activity", "Trace 与运行", "查看 Agent 处理过程"], ["memory", "记忆", "确认长期偏好"], ["records", "记录管理", "历史数据与恢复"], ["web-advanced", "高级设置与计价", "模型用量、分类与规则"]] },
];

export function MobileSettings({ mode, onMode }: { mode: LayoutMode; onMode: (value: LayoutMode) => void }) {
  const { navigate, config, accounts, showTest, setShowTest } = useWorkspace();
  return <div className="zx-mobile-settings">
    <section className="panel" aria-label="界面与存储">
      <label className="zx-setting-row"><span><strong>界面布局</strong><small>自动随屏幕宽度切换，也可固定为电脑或手机布局</small></span>
        <LayoutPicker mode={mode} onMode={onMode} /></label>
      <div className="zx-setting-row"><span><strong>数据空间</strong><small>两种布局共用此知行服务的数据</small></span><b>本地服务</b></div>
      {config.mode === "demo" && <label className="zx-setting-row"><span><strong>显示测试数据</strong><small>将演示记录纳入列表与首页</small></span>
        <input type="checkbox" checked={showTest} onChange={(event) => setShowTest(event.target.checked)} /></label>}
    </section>
    {settingLinks.map((group) => <section className="panel" key={group.title}>
      <h2>{group.title}</h2>
      {group.links.map(([id, title, help]) => <button key={id} type="button" className="zx-setting-row" onClick={() => navigate(id)}>
        <span><strong>{title}</strong><small>{id === "accounts" && accounts.length ? `${accounts.length} 个邮箱 · ${help}` : help}</small></span><NavIcon name="next" />
      </button>)}
      {group.title === "账号和服务" && <div className="zx-setting-row"><span><strong>模型 API</strong><small>网页版由本地服务配置</small></span><b>{config.model_configured ? config.model_name || "已配置" : "未配置"}</b></div>}
    </section>)}
  </div>;
}
