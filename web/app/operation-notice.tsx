import { CheckCircle2, Info, XCircle } from "lucide-react";

export type Notice = { text: string; kind: "success" | "error" | "info"; prominent?: boolean };

export function OperationNotice({ notice }: { notice: Notice }) {
  const Icon = notice.kind === "success" ? CheckCircle2 : notice.kind === "error" ? XCircle : Info;
  return <div role={notice.kind === "error" ? "alert" : "status"} aria-live={notice.kind === "error" ? "assertive" : "polite"}
    className={`app-toast notice-${notice.kind}${notice.prominent ? " notice-prominent" : ""}`}>
    <Icon size={notice.prominent ? 26 : 20} aria-hidden="true" className="shrink-0" /><span>{notice.text}</span>
  </div>;
}
