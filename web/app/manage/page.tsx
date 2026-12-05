import { ArrowLeft } from "lucide-react";
import { ClientManagement } from "../client-management";

export default function ManagePage() {
  return <div className="min-h-screen bg-[#f5f4ef] text-[#292a27]">
    <header className="sticky top-0 z-20 border-b border-[#dedbd3]/90 bg-[#f5f4ef]/95 px-4 py-3 backdrop-blur"><div className="mx-auto flex w-full max-w-[520px] items-center gap-3"><form action="/" method="get"><button type="submit" aria-label="返回" className="icon-button bg-[#ece8e0]"><ArrowLeft size={17} /></button></form><h1 className="text-xl font-semibold">管理</h1></div></header>
    <ClientManagement />
  </div>;
}
