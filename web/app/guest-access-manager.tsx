"use client";

import { useEffect, useRef, useState } from "react";
import { Check, ChevronLeft, Copy, Plus, LoaderCircle } from "lucide-react";
import type { GuestAuditEvent, GuestGrant } from "../lib/guest-contract";

type Door = { id: string; name: string; communityName?: string | null; canAggregate: boolean; selected?: boolean };
type Choice = { entrance: boolean; maxUses: number };
type CreatedGrant = GuestGrant & { shareURL: string };
const states: Record<string, string> = { active: "有效", expired: "已到期", revoked: "已失效", exhausted: "次数已用完" };
const outcomes: Record<string, string> = { pending: "确认中", success: "已开门", failed: "开门失败", unknown: "请确认门是否已开", denied: "未执行" };
async function api<T>(path: string, init?: RequestInit): Promise<T> {
  const response = await fetch(`/api/v1/guest-grants${path}`, { ...init, signal: AbortSignal.timeout(20000), cache: "no-store", headers: { "Content-Type": "application/json" } });
  const result = await response.json() as { ok: boolean; message?: string; data: T };
  if (!response.ok || !result.ok) throw new Error(result.message || "操作失败");
  return result.data;
}
async function copyLink(url: string) {
  try { await navigator.clipboard.writeText(url); }
  catch { throw new Error("复制失败，请允许访问剪贴板"); }
}
function time(value: number) { return new Date(value).toLocaleString("zh-CN", { month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hour12: false }); }
function Details({ grant }: { grant: GuestGrant }) {
  return <dl className="space-y-2 text-sm"><div className="flex justify-between gap-4"><dt className="text-[#69665f]">有效至</dt><dd>{time(grant.expiresAt)}</dd></div>{grant.doors.map(door => <div key={door.id} className="flex justify-between gap-4"><dt>{door.name}{door.entrance && <span className="ml-1 text-xs text-[#69665f]">一起开</span>}</dt><dd className="shrink-0">剩余 {door.remaining} / {door.maxUses} 次</dd></div>)}</dl>;
}
export function GuestAccessManager({ doors, onClose }: { doors: Door[]; onClose: () => void }) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [page, setPage] = useState<"records" | "create" | "share">("records");
  const [grants, setGrants] = useState<GuestGrant[]>([]);
  const [selection, setSelection] = useState<Record<string, Choice>>({});
  const [durationMinutes, setDurationMinutes] = useState(90);
  const [created, setCreated] = useState<CreatedGrant>();
  const [busy, setBusy] = useState(true);
  const [copiedRecord, setCopiedRecord] = useState("");
  const [message, setMessage] = useState("");
  const [copied, setCopied] = useState(false);
  const [audit, setAudit] = useState<Record<string, GuestAuditEvent[]>>({});
  const [revoking, setRevoking] = useState<string>();
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => { const element = dialog.current; element?.showModal(); return () => element?.close(); }, []);
  useEffect(() => {
    let cancelled = false;
    void api<GuestGrant[]>("").then(value => { if (!cancelled) { setGrants(value); if (!value.length) setPage("create"); } }).catch(error => { if (!cancelled) setMessage(error.message); }).finally(() => { if (!cancelled) setBusy(false); });
    const timer = setInterval(() => setNow(Date.now()), 1000);
    return () => { cancelled = true; clearInterval(timer); };
  }, []);
  useEffect(() => { dialog.current?.scrollTo({ top: 0 }); }, [page, created]);
  async function run(operation: () => Promise<void>) {
    if (busy) return;
    setBusy(true); setMessage("");
    try { await operation(); } catch (error) { setMessage(error instanceof Error ? error.message : "操作失败"); }
    finally { setBusy(false); }
  }
  const favorites = doors.filter(door => door.selected);
  async function create(templateGrantId?: string) {
    const value = await api<CreatedGrant>("", { method: "POST", body: JSON.stringify(templateGrantId ? { templateGrantId } : { durationMinutes, doors: favorites.filter(door => selection[door.id]).map(door => ({ id: door.id, ...selection[door.id] })) }) });
    setCreated(value); setCopied(false); setDurationMinutes(value.durationMinutes);
    setSelection(Object.fromEntries(value.doors.map(({ id, entrance, maxUses }) => [id, { entrance, maxUses }])));
    setGrants(await api<GuestGrant[]>("")); setPage("share");
  }
  async function showRecords() { setGrants(await api<GuestGrant[]>("")); setPage("records"); }
  function update(id: string, value: Partial<Choice>) { setSelection(current => ({ ...current, [id]: { ...current[id], ...value } })); }
  return <dialog ref={dialog} onCancel={event => { if (busy) event.preventDefault(); else onClose(); }} aria-labelledby="guest-title" className="fixed inset-0 m-0 h-[100dvh] max-h-none w-full max-w-none overflow-y-auto border-0 bg-[#f5f4ef] px-4 pb-6 text-[#292a27]">
    <div className="mx-auto max-w-[520px] space-y-5">
      <header className="sticky top-0 z-10 flex min-h-16 items-center justify-between gap-3 bg-[#f5f4ef] py-3">
        <h2 id="guest-title" className="text-xl font-semibold">{page === "create" ? "新建临时门禁" : "临时门禁"}</h2>{busy && <LoaderCircle size={20} className="motion-safe:animate-spin" role="status" aria-label="正在加载" />}
        <button className="secondary-button" disabled={busy} onClick={onClose}>完成</button>
      </header>
      {message && <p role="alert" className="rounded-[10px] border border-[#b66b58] p-3 text-sm text-[#9b4d38]">{message}</p>}
      {page === "create" && <section className="space-y-5">
        <fieldset disabled={busy} className="min-w-0 space-y-3"><legend className="mb-2 font-semibold">选择门禁</legend>
          <div className="divide-y divide-[#dedbd3] rounded-[10px] bg-[#fbfaf7] px-4">{!favorites.length && <p className="py-6 text-center text-sm text-[#69665f]">暂无收藏门禁，请先在门禁页收藏门禁，再新建临时门禁。</p>}{favorites.map(door => <div key={door.id} className="py-3">
            <label className="flex min-h-11 items-center gap-3"><input type="checkbox" className="h-5 w-5" checked={door.id in selection} onChange={event => setSelection(current => { const next = { ...current }; if (event.target.checked) next[door.id] = { entrance: false, maxUses: 2 }; else delete next[door.id]; return next; })} /><span><strong className="block">{door.name}</strong><span className="text-xs text-[#69665f]">{door.communityName}</span></span></label>
            {selection[door.id] && <div className="ml-8 mt-2 flex flex-wrap items-center gap-x-4 gap-y-2">
              <label className="flex min-h-11 items-center gap-2 text-sm">可开<select aria-label={`${door.name}可开次数`} className="min-h-11 rounded-lg border border-[#dedbd3] bg-[#fbfaf7] px-3 text-base" value={selection[door.id].maxUses} onChange={event => update(door.id, { maxUses: Number(event.target.value) })}>{Array.from({ length: 5 }, (_, index) => <option key={index + 1} value={index + 1}>{index + 1}</option>)}</select>次</label>
              {door.canAggregate && <label className="flex min-h-11 items-center gap-2 text-sm"><input type="checkbox" checked={selection[door.id].entrance} onChange={event => update(door.id, { entrance: event.target.checked })} />加入大门一起开</label>}
            </div>}
          </div>)}</div>
          <label className="block rounded-[10px] bg-[#fbfaf7] p-4"><span className="flex justify-between font-medium"><span>有效期</span><output>{durationMinutes / 60} 小时</output></span><input className="min-h-11 w-full accent-[#9a654f]" type="range" min="60" max="180" step="30" value={durationMinutes} aria-label="有效期" aria-valuetext={`${durationMinutes / 60} 小时`} onChange={event => setDurationMinutes(Number(event.target.value))} /><span className="flex justify-between text-xs text-[#69665f]"><span>1 小时</span><span>3 小时</span></span></label>
        </fieldset>
        <button className="primary-button w-full bg-[#9a654f]" disabled={busy || !favorites.some(door => selection[door.id])} onClick={() => void run(() => create())}>{busy ? "生成中…" : "生成链接"}</button>
        {!!grants.length && <button className="secondary-button w-full" disabled={busy} onClick={() => void run(showRecords)}>返回记录</button>}
      </section>}
      {page === "share" && created && <section className="space-y-5">
        <div className="flex items-center gap-2 text-lg font-semibold"><Check className="text-[#4d7052]" aria-hidden="true" />已生成</div>
        <div className="rounded-[10px] bg-[#fbfaf7] p-4"><Details grant={created} /></div>
        <div className="flex gap-3">
          <button className="primary-button w-full bg-[#9a654f]" disabled={busy} onClick={() => void run(async () => { await copyLink(created.shareURL); setCopied(true); })}><Copy size={18} aria-hidden="true" />{copied ? "已复制" : "复制链接"}</button>
        </div>
        <button className="secondary-button w-full" disabled={busy} onClick={() => void run(showRecords)}><ChevronLeft size={18} aria-hidden="true" />返回记录</button>
      </section>}
      {page === "records" && <section className="space-y-4">
        <button className="primary-button w-full bg-[#9a654f]" disabled={busy} onClick={() => setPage("create")}><Plus size={18} aria-hidden="true" />新建临时门禁</button>
        {busy && !grants.length && <p role="status" className="text-sm text-[#69665f]">正在读取…</p>}
        {!grants.length && !busy && <p className="py-6 text-center text-[#69665f]">暂无临时门禁</p>}
        {grants.map(grant => <article key={grant.id} className="space-y-4 rounded-[10px] bg-[#fbfaf7] p-4">
          <div className="flex items-start justify-between gap-3"><div className="space-y-1"><strong className={grant.state === "active" && grant.expiresAt > now ? "text-[#4d7052]" : "text-[#69665f]"}>{states[grant.expiresAt <= now && grant.state === "active" ? "expired" : grant.state]}</strong><p className="text-xs text-[#69665f]">{time(grant.createdAt)} 创建</p></div>{grant.state === "active" && grant.expiresAt > now && <button className="secondary-button text-[#9b4d38]" disabled={busy} onClick={() => setRevoking(grant.id)}>设为失效</button>}</div>
          <Details grant={grant} />
          <div className="flex flex-wrap gap-3">{grant.canCopy && grant.state === "active" && grant.expiresAt > now && <button className="secondary-button" disabled={busy} onClick={() => void run(async () => { const value = await api<{ shareURL: string }>(`/${grant.id}`); await copyLink(value.shareURL); setCopiedRecord(grant.id); })}><Copy size={16} aria-hidden="true" />{copiedRecord === grant.id ? "已复制" : "复制链接"}</button>}<button className="secondary-button flex-1" disabled={busy} onClick={() => void run(() => create(grant.id))}>再次生成链接</button></div>
          {revoking === grant.id && <div role="alert" className="space-y-2 border-t border-[#dedbd3] pt-3"><p className="text-sm">让链接失效？</p><div className="flex gap-3"><button className="secondary-button" disabled={busy} onClick={() => void run(async () => { await api(`/${grant.id}`, { method: "DELETE" }); setRevoking(undefined); const records = await api<GuestGrant[]>(""); if (audit[grant.id]) { const events = await api<GuestAuditEvent[]>(`/${grant.id}/audit`); setAudit(current => ({ ...current, [grant.id]: events })); } setGrants(records); })}>确认失效</button><button className="secondary-button" onClick={() => setRevoking(undefined)}>取消</button></div></div>}
          <details className="border-t border-[#dedbd3] pt-3 text-sm" onToggle={event => { if (event.currentTarget.open) void run(async () => { const [events, records] = await Promise.all([api<GuestAuditEvent[]>(`/${grant.id}/audit`), api<GuestGrant[]>("")]); setAudit(current => ({ ...current, [grant.id]: events })); setGrants(records); }); }}><summary className="min-h-11 cursor-pointer text-[#69665f]">操作记录</summary><ol className="mt-2 space-y-2">{audit[grant.id]?.map((event, index) => <li key={index}><span className="text-[#69665f]">{time(event.at)}</span><br />{event.kind === "created" ? "已创建" : event.kind === "revoked" ? "已设为失效" : `${event.doorName} · ${outcomes[event.state || ""] || event.state} · 剩余 ${event.remainingBefore} → ${event.remainingAfter} 次`}</li>)}</ol></details>
        </article>)}
      </section>}
    </div>
  </dialog>;
}
