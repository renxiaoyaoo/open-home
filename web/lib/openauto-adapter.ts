import { randomUUID } from "node:crypto";
import { assertClientAccess, listAccounts, loadProviderSession, removeProviderAccount, saveProviderSession } from "./central";
import { DirectOpenAutoProvider, type OpenAutoSession } from "./openauto-provider";
import { isPhoneLikeName } from "./account-name";

export async function readOpenAutoStatus(vehicleId: string, accountId?: string) {
  if (!vehicleId) throw new Error("缺少车辆标识");
  const stored = await loadProviderSession<OpenAutoSession>("openauto", accountId);
  return await new DirectOpenAutoProvider(stored.session).liveStatus(vehicleId);
}

export async function callOpenAuto(operation: string, request: Request) {
  await assertClientAccess(request);
  if (operation === "login") {
    const body = await request.json() as { phone?: string; password?: string };
    const session = await new DirectOpenAutoProvider().passwordLogin(String(body.phone || ""), String(body.password || ""));
    const accountId = await saveProviderSession("openauto", `oa-${randomUUID()}`, String(body.phone || ""), session.displayName || null, session);
    return Response.json({ ok: true, data: { accountId, displayName: session.displayName } });
  }
  const url = new URL(request.url);
  if (operation === "logout") { await removeProviderAccount("openauto", url.searchParams.get("accountId") || undefined); return Response.json({ ok: true }); }
  const stored = await loadProviderSession<OpenAutoSession>("openauto", url.searchParams.get("accountId") || undefined);
  const provider = new DirectOpenAutoProvider(stored.session);
  if (operation === "profile") {
    const account = (await listAccounts("openauto")).find((value) => value.id === stored.accountId);
    const storedName = stored.session.displayName?.trim();
    const accountName = account?.displayName?.trim();
    // A stored phone-shaped name is a stale login fallback, not a nickname:
    // ignore it, try the upstream profile route, else show the generic name.
    let displayName = [storedName, accountName].find((value) => value && value !== "OpenAuto 账号" && value !== "已连接账号" && !isPhoneLikeName(value));
    if (!displayName) displayName = await provider.profileName().catch(() => undefined) || "OpenAuto 账号";
    return Response.json({ ok: true, data: { accountId: stored.accountId, displayName } });
  }
  if (operation === "bootstrap") return Response.json({ ok: true, data: await provider.bootstrap() });
  if (operation === "vehicles") return Response.json({ ok: true, data: await provider.vehicles() });
  if (operation === "status") { const vehicleId = url.searchParams.get("vehicleId") || ""; if (!vehicleId) throw new Error("缺少车辆标识"); return Response.json({ ok: true, data: await provider.liveStatus(vehicleId) }); }
  if (operation === "summary") { const vehicleId = url.searchParams.get("vehicleId") || ""; if (!vehicleId) throw new Error("缺少车辆标识"); return Response.json({ ok: true, data: await provider.summary(vehicleId) }); }
  throw new Error("不支持的 OpenAuto 操作");
}
