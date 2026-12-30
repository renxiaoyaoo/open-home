import { LoaderCircle } from "lucide-react";

export function ResourceLoading({ label }: { label: string }) {
  return <div role="status" className="grid min-h-48 place-content-center justify-items-center gap-3 py-8 text-[#69665f]"><LoaderCircle className="animate-spin" aria-hidden="true" /><span className="text-sm">{label}</span></div>;
}
export function ResourceTimestamp({ value, inverse = false }: { value?: string | number | null; inverse?: boolean }) {
  let label = "未知";
  if (value !== undefined && value !== null && !(typeof value === "string" && value.trim() === "")) {
    const numeric = typeof value === "number" ? value : /^\d+(\.\d+)?$/.test(value) ? Number(value) : undefined;
    const date = numeric === undefined ? new Date(value) : new Date(numeric < 1e12 ? numeric * 1000 : numeric);
    const iso = typeof value === "string" ? value.trim().match(/^(\d{4})-(\d{2})-(\d{2})(?:T|\s|$)/) : null;
    const validDay = !iso || (() => {
      const [, ys, ms, ds] = iso;
      const year = Number(ys), month = Number(ms), day = Number(ds);
      const leap = year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0);
      const days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
      return month >= 1 && month <= 12 && day >= 1 && day <= days[month - 1];
    })();
    if (validDay && !Number.isNaN(date.getTime())) label = date.toLocaleString("zh-CN", { month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hour12: false });
  }
  return <div className="resource-row"><span>更新时间</span><span className={`text-right tabular-nums ${inverse ? "text-white/80" : "text-[#69665f]"}`}>{label}</span></div>;
}
