"use client";
import { useCallback, useEffect, useRef, useState } from "react";
import { BatteryCharging, CarFront, Fuel, Gauge, LoaderCircle, LogOut, MapPin, RefreshCw, Signal, Thermometer, Zap, X } from "lucide-react";
import type { VehicleEnergy, VehicleSummary } from "@/lib/openauto";
import { useFeatureActivation } from "./use-feature-activation";
import { OperationNotice, type Notice } from "./operation-notice";
import { ResourceTimestamp } from "./resource-state";
import { useModalDialog } from "./use-modal-dialog";

type Result<T> = { ok: boolean; data?: T; message?: string };
type Vehicle = { id: string; name: string };
type Snapshot = { summary: VehicleSummary; energy: VehicleEnergy };
type Bootstrap = { vehicles: Vehicle[]; snapshot?: Snapshot };
async function api<T>(operation: string, init?: RequestInit) { const response = await fetch(`/api/v1/auto/${operation}`, { ...init, headers: { "content-type": "application/json", ...init?.headers } }); const payload = await response.json() as Result<T>; if (!response.ok || !payload.ok) throw Object.assign(new Error(payload.message || "请求失败"), { status: response.status }); return payload.data as T; }

export function AutoApp({ activeByDefault = false }: { activeByDefault?: boolean }) {
  const active = useFeatureActivation("auto", activeByDefault); const [ready, setReady] = useState(false); const [loggedIn, setLoggedIn] = useState(false); const [phone, setPhone] = useState(""); const [password, setPassword] = useState(""); const [vehicles, setVehicles] = useState<Vehicle[]>([]); const [selected, setSelected] = useState(""); const [snapshot, setSnapshot] = useState<Snapshot>(); const summary = snapshot?.summary; const [busy, setBusy] = useState(""); const [toast, setNotice] = useState<Notice | null>(null); const [confirmLogout, setConfirmLogout] = useState(false);
  const setToast = useCallback((text: string, kind: Notice["kind"] = "error") => setNotice({ text, kind }), []);
  const statusReading = useRef(false);
  const displayRead = useRef({ target: "", owner: "", revision: 0 });
  useEffect(() => { if (!toast) return; const id = setTimeout(() => setNotice(null), toast.kind === "error" ? 6000 : 3500); return () => clearTimeout(id); }, [toast]);
  const loadSummary = useCallback(async (id: string) => {
    const state = displayRead.current;
    const revision = state.revision + 1;
    if (state.target !== id) { state.target = id; state.owner = ""; setSnapshot(undefined); }
    state.revision = revision;
    const current = () => displayRead.current.revision === revision && displayRead.current.target === id;
    try {
      const next = await api<Snapshot>(`summary?vehicleId=${encodeURIComponent(id)}`);
      if (!current()) return false;
      if (next === undefined || next === null) throw new Error("数据未返回");
      displayRead.current.owner = id;
      setSnapshot((previous) => current() ? next : previous);
      return true;
    } catch (error) { if (!current()) return false; throw error; }
  }, []);
  const initialize = useCallback(async () => { try { const [, initial] = await Promise.all([api<{ displayName?: string }>("profile"), api<Bootstrap>("bootstrap")]); const id = initial.vehicles[0]?.id || ""; setLoggedIn(true); setVehicles(initial.vehicles); setSelected(id); displayRead.current = { target: id, owner: initial.snapshot ? id : "", revision: displayRead.current.revision + 1 }; setSnapshot(initial.snapshot); if (id) void loadSummary(id).catch(() => undefined); return true; } catch (error) { if ((error as { status?: number }).status === 401) { setLoggedIn(false); setVehicles([]); setSnapshot(undefined); return false; } throw error; } }, [loadSummary]);
  // Hydrate the provider-backed session only when this persistent tab is first opened.
  // eslint-disable-next-line react-hooks/set-state-in-effect
  useEffect(() => { if (!active || ready) return; initialize().catch((error) => setToast(error instanceof Error ? error.message : "加载失败")).finally(() => setReady(true)); }, [active, initialize, ready, setToast]);
  useEffect(() => {
    if (!active || !loggedIn || !selected) return;
    const update = async () => {
      if (document.visibilityState !== "visible" || statusReading.current || displayRead.current.target !== selected || displayRead.current.owner !== selected) return;
      const revision = displayRead.current.revision;
      const current = () => displayRead.current.revision === revision && displayRead.current.target === selected && displayRead.current.owner === selected;
      statusReading.current = true;
      try {
        const next = await api<VehicleSummary>(`status?vehicleId=${encodeURIComponent(selected)}`);
        if (!next || !current()) return;
        setSnapshot((previous) => current() && previous ? { ...previous, summary: { ...previous.summary, ...Object.fromEntries(Object.entries(next).filter(([, value]) => value !== undefined)) } } : previous);
      } catch { /* Keep the last rendered response until the next foreground read succeeds. */ } finally { statusReading.current = false; }
    };
    const timer = window.setInterval(() => void update(), 10_000);
    const visible = () => { if (document.visibilityState === "visible") void update(); };
    document.addEventListener("visibilitychange", visible);
    return () => { window.clearInterval(timer); document.removeEventListener("visibilitychange", visible); };
  }, [active, loggedIn, selected]);
  async function login() { setBusy("login"); try { await api("login", { method: "POST", body: JSON.stringify({ phone, password }) }); if (!await initialize()) throw new Error("登录未生效"); setPhone(""); setPassword(""); setToast("登录成功", "success"); } catch (error) { setToast(error instanceof Error ? error.message : "登录失败"); } finally { setBusy(""); } }
  async function refresh() { if (!selected) return; setBusy("refresh"); try { if (await loadSummary(selected)) setToast("已刷新", "success"); } catch (error) { setToast(error instanceof Error ? error.message : "刷新失败"); } finally { setBusy(""); } }
  async function logout() { setBusy("logout"); try { await api("logout", { method: "POST" }); setLoggedIn(false); setSnapshot(undefined); setVehicles([]); setConfirmLogout(false); setToast("已退出", "success"); } catch (error) { setToast(error instanceof Error ? error.message : "退出失败"); } finally { setBusy(""); } }
  const status = summary?.chargingState === "charging" ? "正在充电" : summary?.chargingState === "complete" ? "充电完成" : summary?.powerState === "on" ? "已启动" : summary?.powerState === "off" ? "已熄火" : "状态未知";
  const energy = snapshot?.energy;
  const logoutDialogRef = useModalDialog(() => setConfirmLogout(false), confirmLogout);
  return <main className="px-4 py-5 sm:py-7">
    {toast && <OperationNotice notice={toast} />}
    <section className="mx-auto w-full max-w-[520px] space-y-3">
      {!ready ? <div className="grid h-64 place-items-center"><LoaderCircle className="animate-spin text-[#6f6559]" /></div> : !loggedIn ?
        <form onSubmit={(event) => { event.preventDefault(); void login(); }} className="surface-card p-6 sm:p-8"><CarFront className="mb-5 text-[#6f6559]" /><h2 className="font-display text-[30px]">登录</h2><input aria-label="手机号" type="tel" inputMode="numeric" autoComplete="tel" value={phone} onChange={(event) => setPhone(event.target.value.replace(/\D/g, "").slice(0, 11))} placeholder="手机号" className="form-field mt-7" /><input aria-label="密码" type="password" autoComplete="current-password" value={password} onChange={(event) => setPassword(event.target.value)} placeholder="密码" className="form-field mt-3" /><button disabled={busy !== "" || phone.length !== 11 || !password} className="primary-button mt-3 w-full bg-[#6f6559]">{busy === "login" ? <LoaderCircle className="mx-auto animate-spin" size={18} /> : "登录"}</button></form> : <>
          <section className="overflow-hidden rounded-[18px] border border-[#ded9d0] bg-[#f8f6f1] shadow-[0_8px_24px_rgba(45,45,42,.05)]">
           <div className="bg-[linear-gradient(180deg,#f4f1eb_0%,#ebe6de_100%)] px-5 pb-5 pt-5">
            <div className="flex items-start justify-between gap-3"><h2 className="min-w-0 truncate text-[20px] font-semibold tracking-[-.02em]">{displayVehicleName(summary?.name && summary.name !== "车辆" ? summary.name : vehicles.find((item) => item.id === selected)?.name || "车辆")}</h2><div className="flex gap-1"><button aria-label="刷新" onClick={() => void refresh()} className="icon-button bg-white/65 text-[#6f6559]"><RefreshCw size={16} className={busy === "refresh" ? "animate-spin" : ""} /></button><button aria-label="退出账号" onClick={() => setConfirmLogout(true)} className="icon-button bg-white/65 text-[#6f6559]"><LogOut size={16} /></button></div></div>
            {vehicles.length > 1 && <select value={selected} onChange={(event) => { setSelected(event.target.value); void loadSummary(event.target.value).catch((error) => setToast(error instanceof Error ? error.message : "加载失败")); }} className="mt-3 w-full rounded-lg border border-[#ded9d0] bg-white/60 p-2 text-sm">{vehicles.map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}</select>}
            <div className="mt-6 flex items-end gap-5">
              <div className="shrink-0"><strong className="block text-[42px] font-medium leading-none tracking-[-.05em] tabular-nums">{formatNumber(summary?.estimatedRangeKm)}<span className="ml-1 text-[12px] font-normal tracking-normal text-[#77736b]">km</span></strong></div>
              <div className="flex min-w-0 gap-5 pb-0.5">{summary?.tractionBatteryPercent !== undefined && <InlineLevel icon={BatteryCharging} label="电量" value={summary.tractionBatteryPercent} rangeKm={summary.electricRangeKm} />}{summary?.fuelPercent !== undefined && <InlineLevel icon={Fuel} label="油量" value={summary.fuelPercent} rangeKm={summary.fuelRangeKm} />}</div>
            </div>
            <div className="mt-4 flex flex-wrap items-center gap-x-2.5 gap-y-1 text-[11px] text-[#6f6a62]"><span className="font-medium text-[#34312d]">{status}</span><span className="h-3 w-px bg-[#cdc6bc]" /><span title={connectionLabel(summary)} aria-label={connectionLabel(summary)}><Signal size={13} /></span>{summary?.driveMode && summary.driveMode !== "unknown" && <span className="rounded-full bg-white/70 px-2 py-0.5 text-[9px] font-semibold">{summary.driveMode === "electric" ? "EV" : "HEV"}</span>}</div>
            <ResourceTimestamp value={summary?.updatedAt} />
           </div>
           {summary && <div className="space-y-7 px-4 py-5 sm:px-5">
             <section className="grid grid-cols-2 gap-2 sm:grid-cols-4"><DetailMetric label="总里程" value={summary.odometerKm} unit="公里" /><DetailMetric label="EV 里程" value={summary.evMileageKm} unit="公里" /><DetailMetric label="HEV 里程" value={summary.hevMileageKm} unit="公里" /><DetailMetric label="车内温度" value={summary.cabinTemperatureC} unit="℃" icon={Thermometer} /></section>
             <section>
               <div className="mb-3 flex items-center justify-between"><h3 className="text-base font-semibold">车辆状态</h3>{summary.locationName && <span className="flex max-w-[62%] items-center gap-1 text-right text-[10px] text-[#77736b]"><MapPin size={11} className="shrink-0" />{summary.locationName}</span>}</div>
               <VehicleStatusPanel summary={summary} />
             </section>
             {energy && <section className="border-t border-[#ded9d0] pt-6"><h3 className="mb-3 text-base font-semibold">能耗</h3><EnergyPanel energy={energy} /></section>}
           </div>}
          </section>
          {!vehicles.length && <section className="surface-card p-5 text-center"><CarFront className="mx-auto text-[#8d8377]" size={25} /><p className="mt-2 text-sm font-semibold">暂无可用车辆</p><p className="mt-1 text-xs text-[#77736b]">请检查账号是否已绑定车辆</p></section>}
          {summary?.chargingState && summary.chargingState !== "unknown" && <section className="surface-card flex items-center gap-3 p-4"><span className="grid h-10 w-10 shrink-0 place-items-center rounded-xl bg-[#ece7df] text-[#6f6559]"><Zap size={19} /></span><div className="min-w-0 flex-1"><p className="text-sm font-semibold">充电状态</p><p className="mt-0.5 text-xs text-[#77736b]">{summary.chargingState === "charging" ? "正在补能" : summary.chargingState === "complete" ? "已充满" : "未充电"}</p></div><div className="flex gap-4 text-right">{summary.chargingPowerKw !== undefined && <div><p className="text-[9px] text-[#69665f]">功率</p><strong className="text-sm tabular-nums">{summary.chargingPowerKw} kW</strong></div>}{summary.remainingChargeMinutes !== undefined && <div><p className="text-[9px] text-[#69665f]">剩余</p><strong className="text-sm tabular-nums">{chargeTime(summary.remainingChargeMinutes)}</strong></div>}</div></section>}
        </>}
    </section>
    {confirmLogout && <div className="dialog-backdrop"><section ref={logoutDialogRef} tabIndex={-1} role="dialog" aria-modal="true" className="dialog-card"><div className="flex justify-between"><h2 className="font-display text-[22px]">退出账号？</h2><button onClick={() => setConfirmLogout(false)} className="icon-button bg-[#eeeae3]" aria-label="取消退出"><X size={17} /></button></div><p className="mt-2 text-sm text-[#77736b]">退出后需重新登录</p><div className="mt-6 grid grid-cols-2 gap-2"><button onClick={() => setConfirmLogout(false)} className="secondary-button">取消</button><button onClick={() => void logout()} className="primary-button bg-[#9b5e52]">{busy === "logout" ? <LoaderCircle className="mx-auto animate-spin" size={17} /> : "确认退出"}</button></div></section></div>}
  </main>;
}
function InlineLevel({ icon: Icon, label, value, rangeKm }: { icon: typeof Gauge; label: string; value: number; rangeKm?: number }) { return <div className="w-[72px]" title={label} aria-label={`${label} ${value}%`}><div className="flex items-center gap-1"><Icon size={16} className="text-[#766f65]" /><strong className="text-[14px] font-medium tabular-nums">{value}%</strong></div><div className="ml-5 mt-0.5 h-[3px] w-10 overflow-hidden rounded-full bg-[#d5cfc5]"><span className={`block h-full rounded-full ${label === "电量" ? "bg-[#6c9076]" : "bg-[#66889b]"}`} style={{ width: `${Math.max(0, Math.min(100, value))}%` }} /></div>{rangeKm !== undefined && <p className="ml-5 mt-1 whitespace-nowrap text-[9px] text-[#77736b]">{formatNumber(rangeKm)} km</p>}</div>; }
function EnergyPanel({ energy }: { energy: VehicleEnergy }) {
  const breakdown: Array<[string, number | undefined]> = [["驱动", energy.breakdown?.propulsionPercent], ["空调", energy.breakdown?.climatePercent], ["电器", energy.breakdown?.electricalPercent], ["其他", energy.breakdown?.otherPercent]];
  const quantities = [["电耗", energy.electricityKwh, "kWh"], ["油耗", energy.fuelLitres, "L"], ["费用", energy.costYuan, "元"]] as const;
  const visibleQuantities = quantities.filter(([, value]) => value !== undefined);
  const distanceLabel = energy.recentDistanceKm === undefined ? "未知距离" : `${energy.recentDistanceKm} km`;
  const trendMax = Math.max(1, ...energy.recentTrend.flatMap((item) => [item.equivalentFuelLitresPer100Km || 0, item.peerAverageLitresPer100Km || 0]));
  return <div className="space-y-3"><section className="rounded-2xl bg-white p-4">
    <div className="flex items-start justify-between"><div><p className="text-[10px] text-[#69665f]">最近 {distanceLabel}</p><h3 className="mt-0.5 text-sm font-semibold">平均行车能耗</h3></div><strong className="text-sm text-[#65765f]">领先 {metric(energy.rankPercent)}%</strong></div>
    <EnergyFormula equivalent={energy.equivalentFuelLitresPer100Km} electricity={energy.electricityKwhPer100Km} fuel={energy.fuelLitresPer100Km} />
    {visibleQuantities.length > 0 && <div className={`mt-3 grid gap-2 ${visibleQuantities.length === 1 ? "grid-cols-1" : visibleQuantities.length === 2 ? "grid-cols-2" : "grid-cols-3"}`}>{visibleQuantities.map(([label, value, unit]) => <DetailMetric key={label} label={`${distanceLabel} ${label}`} value={value} unit={unit} />)}</div>}
    {energy.breakdown && <div className="mt-4 border-t border-[#e6e2da] pt-4"><p className="text-[10px] font-medium text-[#77736b]">能耗分布</p><div className="mt-2 flex h-2 overflow-hidden rounded-full bg-[#eeeae3]">{breakdown.map(([label, value], index) => <span key={label} title={`${label} ${metric(value)}%`} className={["bg-[#7587a2]", "bg-[#a28d78]", "bg-[#7e967e]", "bg-[#b2a58d]"][index]} style={{ width: `${value || 0}%` }} />)}</div><div className="mt-2 grid grid-cols-4 gap-1">{breakdown.map(([label, value]) => <div key={label} className="text-center"><strong className="block text-xs tabular-nums">{metric(value)}%</strong><span className="text-[9px] text-[#69665f]">{label}</span></div>)}</div></div>}
  </section>
  {energy.recentTrend.length > 0 && <section className="rounded-2xl bg-white p-4"><div className="flex items-center justify-between"><h3 className="text-sm font-semibold">近期能耗</h3><p className="text-[9px] text-[#69665f]"><span className="text-[#6f6559]">● 我的</span>　<span className="text-[#b6aea2]">● 同车型</span></p></div><TrendChart points={energy.recentTrend.slice(-7)} max={trendMax} /></section>}
  <section className="rounded-2xl bg-white p-4"><div className="flex items-center justify-between"><h3 className="text-sm font-semibold">累计平均能耗</h3><strong className="text-sm text-[#65765f]">领先 {metric(energy.cumulativeRankPercent)}%</strong></div><EnergyFormula equivalent={energy.cumulativeEquivalentFuelLitresPer100Km} electricity={energy.cumulativeElectricityKwhPer100Km} fuel={energy.cumulativeFuelLitresPer100Km} /><div className="mt-3 grid grid-cols-2 gap-2"><DetailMetric label="总里程" value={energy.totalDistanceKm} unit="km" /><DetailMetric label="每公里费用" value={energy.costPerKmYuan} unit="元" /></div></section>
  </div>;
}
function EnergyFormula({ equivalent, electricity, fuel }: { equivalent?: number; electricity?: number; fuel?: number }) { return <div className="mt-3 grid grid-cols-[1fr_auto_1fr] items-center gap-2 rounded-xl bg-[#f0ede7] p-3 tabular-nums"><div><span className="flex items-center gap-1 text-[9px] text-[#77736b]"><BatteryCharging size={12} />电耗</span><strong className="mt-1 block text-sm">{energyMetric(electricity)} <span className="text-[9px] font-normal">kWh/100km</span></strong></div><div className="text-center"><span className="text-[9px] text-[#69665f]">综合</span><strong className="block text-sm">{energyMetric(equivalent)}</strong><span className="text-[8px] text-[#77736b]">L/100km</span></div><div className="text-right"><span className="flex items-center justify-end gap-1 text-[9px] text-[#77736b]"><Fuel size={12} />油耗</span><strong className="mt-1 block text-sm">{energyMetric(fuel)} <span className="text-[9px] font-normal">L/100km</span></strong></div></div>; }
function TrendChart({ points, max }: { points: VehicleEnergy["recentTrend"]; max: number }) {
  const width = 300;
  const height = 74;
  const coordinate = (index: number, value: number) => ({
    x: points.length === 1 ? width / 2 : index * width / (points.length - 1),
    y: height - (value / max * (height - 8)),
  });
  const segments = (key: "equivalentFuelLitresPer100Km" | "peerAverageLitresPer100Km") => {
    const groups: Array<Array<{ x: number; y: number }>> = [];
    let group: Array<{ x: number; y: number }> = [];
    points.forEach((item, index) => {
      const value = item[key];
      if (value === undefined || value === null) { if (group.length) groups.push(group); group = []; }
      else group.push(coordinate(index, value));
    });
    if (group.length) groups.push(group);
    return groups;
  };
  const peer = segments("peerAverageLitresPer100Km");
  const own = segments("equivalentFuelLitresPer100Km");
  return <div className="mt-3"><svg viewBox={`0 0 ${width} ${height}`} className="h-20 w-full overflow-visible" role="img" aria-label="近期能耗折线图">
    {peer.map((group, index) => group.length === 1 ? <circle key={index} cx={group[0].x} cy={group[0].y} r="2" fill="#c8c0b5" /> : <polyline key={index} points={group.map((p) => `${p.x},${p.y}`).join(" ")} fill="none" stroke="#c8c0b5" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" />)}
    {own.filter((group) => group.length > 1).map((group, index) => <polyline key={index} points={group.map((p) => `${p.x},${p.y}`).join(" ")} fill="none" stroke="#6f6559" strokeWidth="2.5" strokeLinecap="round" strokeLinejoin="round" />)}
    {own.flat().map((p, index) => <circle key={index} cx={p.x} cy={p.y} r="2.5" fill="#6f6559" />)}
  </svg><div className="grid text-center text-[8px] text-[#69665f]" style={{ gridTemplateColumns: `repeat(${points.length}, minmax(0, 1fr))` }}>{points.map((item) => <span key={item.date}>{shortDate(item.date)}</span>)}</div></div>;
}
function VehicleStatusPanel({ summary }: { summary: VehicleSummary }) { const health = [["发动机", "engine"], ["制动系统", "braking"], ["ABS 系统", "abs"], ["SRS 系统", "srs"], ["胎压监测系统", "tirePressure"], ["电子车身稳定系统", "stability"], ["转向系统", "steering"], ["发动机冷却液温度", "coolant"], ["机油压力", "oilPressure"], ["低压供电系统", "lowVoltage"], ["动力电池", "tractionBattery"], ["动力系统", "powertrain"]] as const; const overallHealth = summary.health && Object.values(summary.health).some((value) => value === "warning") ? "发现异常" : summary.health && Object.values(summary.health).some((value) => value === "normal") ? "正常" : "--"; return <div className="space-y-3"><section className="rounded-2xl bg-[#f0ede7] p-4"><div className="grid grid-cols-2 gap-2"><StatusItem label="车门" value={doorStatus(summary)} /><StatusItem label="车窗" value={openingStatus(summary.windowsOpen)} /><StatusItem label="前舱盖" value={openLabel(summary.hoodOpen)} /><StatusItem label="后备箱" value={openLabel(summary.trunkOpen)} /></div></section>{hasTirePressure(summary) && <section className="rounded-2xl border border-[#e6e2da] p-4"><h3 className="text-sm font-semibold">胎压</h3><div className="mt-3 grid grid-cols-[1fr_auto_1fr] items-center gap-x-4 gap-y-3"><Tire value={summary.tirePressureKpa?.frontLeft} label="左前" /><CarFront size={28} className="row-span-2 text-[#8d8377]" /><Tire value={summary.tirePressureKpa?.frontRight} label="右前" /><Tire value={summary.tirePressureKpa?.rearLeft} label="左后" /><Tire value={summary.tirePressureKpa?.rearRight} label="右后" /></div><p className="mt-3 text-center text-[9px] text-[#69665f]">胎压参考值：前 250 kPa｜后 250 kPa</p></section>}<section className="rounded-2xl border border-[#e6e2da] p-4"><h3 className="text-sm font-semibold">整车状态</h3><div className="mt-3 grid grid-cols-2 gap-2"><StatusItem label="防盗状态" value={securityLabel(summary.securityState)} /><StatusItem label="动力模式" value={driveModeLabel(summary.driveMode)} /><StatusItem label="OK 指示灯" value={summary.okIndicator === undefined ? "--" : summary.okIndicator ? "点亮" : "熄灭"} /><StatusItem label="行驶状态" value={drivingLabel(summary)} /><StatusItem label="车速" value={`${metric(summary.speedKph)} 公里/小时`} /><StatusItem label="功率" value={`${metric(summary.powerOutputKw)} 千瓦`} /><StatusItem label="发动机冷却液温度" value={`${metric(summary.engineCoolantC)}℃`} /></div></section>{summary.health && <section className="rounded-2xl border border-[#e6e2da] p-4"><div className="flex items-center justify-between"><h3 className="text-sm font-semibold">健康检测</h3><strong className={overallHealth === "发现异常" ? "text-xs text-[#a85f4a]" : "text-xs text-[#65765f]"}>{overallHealth}</strong></div><div className="mt-2 divide-y divide-[#eeeae3]">{health.map(([label, key]) => <div key={key} className="flex items-center justify-between py-2 text-xs"><span>{label}</span><strong className={summary.health?.[key] === "warning" ? "text-[#a85f4a]" : "text-[#65765f]"}>{healthLabel(summary.health?.[key])}</strong></div>)}</div></section>}</div>; }
function StatusItem({ label, value }: { label: string; value: string }) { const warning = /打开|未锁/.test(value); return <div className={`rounded-xl px-3 py-2.5 ${warning ? "bg-[#f3e8df] text-[#7c5548]" : "bg-white"}`}><p className="text-[10px] text-[#69665f]">{label}</p><strong className="mt-0.5 block text-xs">{value}</strong></div>; }
function DetailMetric({ label, value, unit, icon: Icon }: { label: string; value?: number; unit: string; icon?: typeof Gauge }) { return <div className="rounded-xl bg-[#f0ede7] p-3"><p className="flex items-center gap-1 text-[10px] text-[#69665f]">{Icon && <Icon size={11} />}{label}</p><strong className="mt-1 block text-lg tabular-nums">{quantityMetric(value)} <span className="text-[9px] font-normal text-[#77736b]">{unit}</span></strong></div>; }
function Tire({ value, label }: { value?: number; label: string }) { return <div className="rounded-lg bg-[#f0ede7] px-3 py-2 text-center" title={`${label}轮胎`}><strong className="text-sm tabular-nums">{formatNumber(value)}</strong><span className="ml-1 text-[8px] text-[#69665f]">kPa</span></div>; }
function hasTirePressure(summary?: VehicleSummary) { return Boolean(summary?.tirePressureKpa && Object.values(summary.tirePressureKpa).some((value) => value !== undefined)); }
function hasAccessState(summary?: VehicleSummary) { return Boolean(summary && [summary.doorsOpen, summary.doorsUnlocked, summary.windowsOpen].some((group) => group && Object.values(group).some((value) => value !== undefined))); }
function openingStatus(group?: { frontLeft?: boolean; frontRight?: boolean; rearLeft?: boolean; rearRight?: boolean }) { if (!group || !Object.values(group).some((value) => value !== undefined)) return "状态未知"; return Object.values(group).some(Boolean) ? "有打开" : "已关"; }
function doorStatus(summary: VehicleSummary) { if (!hasAccessState(summary)) return "状态未知"; if (Object.values(summary.doorsOpen || {}).some(Boolean)) return "有打开"; if (Object.values(summary.doorsUnlocked || {}).some(Boolean)) return "已关未锁"; return "已关已锁"; }
function openLabel(value?: boolean) { return value === undefined ? "状态未知" : value ? "已打开" : "已关"; }
function connectionLabel(summary?: VehicleSummary) { if (!summary?.online) return "离线"; const level = summary.signalStrength; return level === undefined ? "在线" : level >= 4 ? "信号良好" : level >= 2 ? "信号一般" : "信号较弱"; }
function securityLabel(value?: VehicleSummary["securityState"]) { return value === "normal" ? "正常" : value === "setting" ? "设防中" : value === "active" ? "已设防" : "--"; }
function driveModeLabel(value?: VehicleSummary["driveMode"]) { return value === "electric" ? "纯电" : value === "hybrid" ? "混动" : "--"; }
function drivingLabel(summary: VehicleSummary) { return summary.powerState === "off" ? "已熄火" : summary.powerState === "on" && (summary.speedKph || 0) > 0 ? "行驶中" : summary.powerState === "on" ? "已启动" : "--"; }
function healthLabel(value?: "normal" | "warning" | "unknown") { return value === "normal" ? "正常" : value === "warning" ? "异常" : "--"; }
function metric(value?: number) { return value === undefined ? "--" : new Intl.NumberFormat("zh-CN", { maximumFractionDigits: 1, minimumFractionDigits: Number.isInteger(value) ? 0 : 1 }).format(value); }
function quantityMetric(value?: number) { return value === undefined ? "--" : new Intl.NumberFormat("zh-CN", { maximumFractionDigits: 2 }).format(value); }
function energyMetric(value?: number) { return value === undefined ? "--" : new Intl.NumberFormat("zh-CN", { maximumFractionDigits: 1, minimumFractionDigits: 1 }).format(value); }
function chargeTime(minutes?: number) { if (minutes === undefined) return "—"; return `${Math.floor(minutes / 60)}h ${minutes % 60}m`; }
function formatNumber(value?: number) { return value === undefined ? "—" : new Intl.NumberFormat("zh-CN", { maximumFractionDigits: 1 }).format(value); }
function displayVehicleName(value: string) { return value.replace(/^\s*\d{2}款\s*/, "").trim() || "车辆"; }
function shortDate(value: string) { const match = value.match(/^(?:\d{4}-)?(\d{2})-(\d{2})(?:\D|$)/); return match ? `${match[1]}-${match[2]}` : value.slice(-5); }
