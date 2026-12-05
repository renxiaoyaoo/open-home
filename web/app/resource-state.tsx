import { LoaderCircle } from "lucide-react";

export function ResourceLoading({ label }: { label: string }) {
  return <div role="status" className="grid min-h-48 place-content-center justify-items-center gap-3 py-8 text-[#69665f]"><LoaderCircle className="animate-spin" aria-hidden="true" /><span className="text-sm">{label}</span></div>;
}
export function ResourceTimestamp({ value, inverse = false }: { value?: string | number | null; inverse?: boolean }) {
  let label = "未知";
  if (value !== undefined && value !== null && value !== "") {
    const numeric = typeof value === "number" ? value : /^\d+(\.\d+)?$/.test(value) ? Number(value) : undefined;
    const date = numeric === undefined ? new Date(value) : new Date(numeric < 1e12 ? numeric * 1000 : numeric);
    label = Number.isNaN(date.getTime()) ? String(value) : date.toLocaleString("zh-CN", { month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hour12: false });
  }
  return <div className="resource-row"><span>更新时间</span><span className={`text-right tabular-nums ${inverse ? "text-white/80" : "text-[#69665f]"}`}>{label}</span></div>;
}
