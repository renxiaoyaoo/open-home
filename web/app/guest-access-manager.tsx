"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import type { GuestAuditEvent, GuestGrant } from "../lib/guest-contract";

type SelectableDoor = { id: string; name: string; communityName?: string | null };
const states: Record<string, string> = { active: "有效", expired: "已过期", revoked: "已撤销", exhausted: "次数已用完" };
const outcomes: Record<string, string> = { pending: "正在确认", success: "请求已确认", failed: "未成功", unknown: "结果待确认", denied: "未执行" };
async function api<T>(path: string, init?: RequestInit): Promise<T> {
  const response = await fetch(`/api/v1/guest-grants${path}`, { ...init, cache: "no-store", headers: { "Content-Type": "application/json" } });
  const result = await response.json() as { ok: boolean; message?: string; data: T };
  if (!response.ok || !result.ok) throw new Error(result.message || "操作失败");
  return result.data;
}
function time(value: number) { return new Date(value).toLocaleString("zh-CN", { month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit" }); }

export function GuestAccessManager({ doors, onClose }: { doors: SelectableDoor[]; onClose: () => void }) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [grants, setGrants] = useState<GuestGrant[]>([]);
  const [selection, setSelection] = useState<Record<string, boolean>>({});
  const [durationMinutes, setDurationMinutes] = useState(90);
  const shareSection = useRef<HTMLElement>(null);
  const [shareURL, setShareURL] = useState("");
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  const [audit, setAudit] = useState<{ id: string; events: GuestAuditEvent[] }>();
  const [revoking, setRevoking] = useState<string>();
  const [now, setNow] = useState(() => Date.now());
  const load = useCallback(async () => { setGrants(await api<GuestGrant[]>("")); }, []);
  useEffect(() => { const element = dialog.current; element?.showModal(); return () => element?.close(); }, []);
  useEffect(() => {
    let cancelled = false;
    void api<GuestGrant[]>("").then((value) => { if (!cancelled) setGrants(value); }).catch((error) => { if (!cancelled) setMessage(error.message); });
    const timer = setInterval(() => setNow(Date.now()), 1000);
    return () => { cancelled = true; clearInterval(timer); };
  }, []);
  async function run(operation: () => Promise<void>) {
    if (busy) return;
    setBusy(true); setMessage("");
    try { await operation(); } catch (error) { setMessage(error instanceof Error ? error.message : "操作失败"); }
    finally { setBusy(false); }
  }
  useEffect(() => { if (shareURL) shareSection.current?.scrollIntoView({ block: "nearest" }); }, [shareURL]);
  async function create(templateGrantId?: string) {
    const value = await api<GuestGrant & { shareURL: string }>("", { method: "POST", body: JSON.stringify(templateGrantId ? { templateGrantId } : { durationMinutes, doors: Object.entries(selection).map(([id, entrance]) => ({ id, entrance })) }) });
    setShareURL(value.shareURL); setDurationMinutes(value.durationMinutes); setSelection(Object.fromEntries(value.doors.map(({ id, entrance }) => [id, entrance]))); await load();
  }
  return <dialog ref={dialog} onCancel={(event) => { if (busy) event.preventDefault(); else onClose(); }} aria-labelledby="guest-title" className="fixed inset-0 m-0 h-[100dvh] max-h-none w-full max-w-none overflow-y-auto border-0 bg-[#f5f4ef] px-4 pb-5 text-[#292a27]">
    <div className="mx-auto max-w-[520px] space-y-5">
      <header className="sticky top-0 z-10 flex items-center justify-between bg-[#f5f4ef] py-4"><h2 id="guest-title" className="text-xl font-semibold">配送临时通行</h2><button className="secondary-button" disabled={busy} onClick={onClose}>完成</button></header>
      {message && <p role="status" className="rounded-[10px] border border-[#dedbd3] bg-[#fbfaf7] p-3 text-sm">{message}</p>}
      <section className="space-y-3"><h3 className="font-semibold">新建通行</h3><p className="text-sm text-[#69665f]">每扇门两次，可随时撤销。</p>
        <div className="divide-y divide-[#dedbd3] rounded-[10px] border border-[#dedbd3] bg-[#fbfaf7] px-3">{doors.map((door) => <div key={door.id} className="flex min-h-16 items-center justify-between gap-3 py-2">
          <label className="flex min-h-11 min-w-0 flex-1 items-center gap-3"><input type="checkbox" checked={door.id in selection} disabled={busy} onChange={(e) => setSelection((current) => { const next = { ...current }; if (e.target.checked) next[door.id] = false; else delete next[door.id]; return next; })} /><span className="min-w-0"><strong className="block text-sm">{door.name}</strong><span className="text-xs text-[#69665f]">{door.communityName}</span></span></label>
          {door.id in selection && <label className="flex min-h-11 items-center gap-2 text-sm"><input type="checkbox" checked={selection[door.id]} disabled={busy} onChange={(e) => setSelection((current) => ({ ...current, [door.id]: e.target.checked }))} />聚合大门</label>}
        </div>)}</div>
        <label className="block space-y-2 text-sm"><span className="flex justify-between"><span>有效期</span><output>{durationMinutes / 60} 小时</output></span><input className="min-h-11 w-full accent-[#9a654f]" type="range" min="60" max="180" step="30" value={durationMinutes} disabled={busy} aria-label="有效期" aria-valuetext={`${durationMinutes / 60} 小时`} onChange={(event) => setDurationMinutes(Number(event.target.value))} /><span className="flex justify-between text-xs text-[#69665f]"><span>1 小时</span><span>3 小时</span></span></label>
        <button className="primary-button w-full bg-[#9a654f]" disabled={busy || !Object.keys(selection).length} onClick={() => void run(() => create())}>{busy ? "正在处理…" : "生成通行链接"}</button>
      </section>
      {shareURL && <section ref={shareSection} className="space-y-3 rounded-[10px] border border-[#dedbd3] bg-[#fbfaf7] p-4"><h3 className="font-semibold">链接已生成</h3><p className="text-sm text-[#69665f]">请发送给骑手，持有链接的人可在有效期内使用。</p><button className="secondary-button w-full" onClick={() => void run(async () => { await navigator.clipboard.writeText(shareURL); setMessage("链接已复制"); })}>复制链接</button>{typeof navigator !== "undefined" && typeof navigator.share === "function" && <button className="secondary-button w-full" onClick={() => void run(async () => { try { await navigator.share({ title: "临时通行", url: shareURL }); } catch (error) { if (!(error instanceof DOMException && error.name === "AbortError")) throw error; } })}>分享链接</button>}</section>}
      <section className="space-y-3"><div className="flex items-center justify-between"><h3 className="font-semibold">通行记录</h3><button className="secondary-button" disabled={busy} onClick={() => void run(load)}>刷新</button></div>
        {!grants.length && <p className="text-sm text-[#69665f]">暂无通行记录</p>}
        {grants.map((grant) => <article key={grant.id} className="space-y-3 rounded-[10px] border border-[#dedbd3] bg-[#fbfaf7] p-4"><div className="flex justify-between gap-3"><strong>{states[grant.expiresAt <= now && grant.state === "active" ? "expired" : grant.state]}</strong><span className="text-sm text-[#69665f]">{time(grant.createdAt)}</span></div>
          {grant.doors.map((door) => <p key={door.id} className="flex justify-between gap-3 text-sm"><span>{door.name}{door.entrance ? " · 大门" : ""}</span><span>剩余 {door.remaining} 次{door.uncertain ? " · 待确认" : ""}</span></p>)}
          <p className="text-xs text-[#69665f]">{grant.durationMinutes / 60} 小时 · 到期 {time(grant.expiresAt)}</p><div className="flex flex-wrap gap-2"><button className="secondary-button" disabled={busy} onClick={() => void run(() => create(grant.id))}>再次生成</button><button className="secondary-button" disabled={busy} onClick={() => void run(async () => setAudit({ id: grant.id, events: await api<GuestAuditEvent[]>(`/${grant.id}/audit`) }))}>审计日志</button>{grant.state === "active" && <button className="secondary-button" disabled={busy} onClick={() => setRevoking(grant.id)}>立即失效</button>}</div>
          {revoking === grant.id && <div className="space-y-2"><p className="text-sm">撤销此通行？</p><button className="secondary-button" disabled={busy} onClick={() => void run(async () => { await api(`/${grant.id}`, { method: "DELETE" }); setRevoking(undefined); await load(); })}>确认撤销</button><button className="secondary-button" onClick={() => setRevoking(undefined)}>取消</button></div>}
          {audit?.id === grant.id && <ul className="space-y-2 border-t border-[#dedbd3] pt-3 text-sm" aria-label="审计日志">{audit.events.map((event, index) => <li key={index}>{time(event.at)} · {event.kind === "created" ? "已创建" : event.kind === "revoked" ? "已撤销" : `${event.doorName} · ${outcomes[event.state || ""] || event.state} · 额度 ${event.remainingBefore} → ${event.remainingAfter}`}</li>)}</ul>}
        </article>)}
      </section>
    </div>
  </dialog>;
}
