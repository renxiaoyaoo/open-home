import http from "node:http";
import { spawn } from "node:child_process";
import { cpSync, mkdtempSync, openSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

// Integration fixture only: all listeners are loopback, credentials and
// resources are fake, and state/build products stay in a fresh temporary dir.
const root = fileURLToPath(new URL("../../", import.meta.url));
const directory = mkdtempSync(join(tmpdir(), "openhome-ui-fixture-"));
const port = Number(process.env.OPENHOME_UI_FIXTURE_PORT || 4200);
if (!Number.isInteger(port) || port < 1026 || port > 65535) throw new Error("Invalid fixture port");
const origin = `http://127.0.0.1:${port}`;
const nativeOrigin = `http://127.0.0.1:${port - 2}`;
const upstreamOrigin = `http://127.0.0.1:${port - 1}`;
process.env.OPENHOME_DATABASE_PATH = join(directory, "fixture.sqlite");
process.env.OPENHOME_SESSION_ENCRYPTION_KEY = "ab".repeat(32);
process.env.OPENHOME_ACCESS_ENABLED = "1";
process.env.OPENHOME_BROWSER_IDENTITY_HEADER = "cf-access-jwt-assertion";
// Route native presentation reads through the fixture proxy too. The actual
// application still owns gate authentication, mutations and guest accounting.
process.env.OPENHOME_PUBLIC_API_URL = `${origin}/api/v1`;
process.env.OPENHOME_PROVIDER_BUNDLE_PART_COUNT = "0";
process.env.OPENHOME_PROVIDER_BUNDLE = JSON.stringify({ schemaVersion: 1, access: {
  baseUrls: { mobile: `${upstreamOrigin}/`, app: `${upstreamOrigin}/`, gateway: `${upstreamOrigin}/` },
  credentials: { appId: "test", appSecret: "test", encryptionKey: "FBC213C4C7BEEBD2AA4EDBF0F681C41B", signingKey: "test" },
  client: { version: "1", channel: "test", vendor: "test", versionCode: "1", platform: "0" },
  routes: { login: "login", profile: "profile", communities: "groups", homeItems: "home", allItems: "all", sortItems: "sort", operate: "operate", sms: "sms" }, passwordModels: [],
}, device: {
  baseUrl: upstreamOrigin,
  credentials: { appId: "test", appKey: "test", iotKey: "test", hmacKey: "test", deviceId: "test" },
  client: { version: "1", secretVersion: "1", platformId: "1", clientType: "1", language: "en", source: "test", module: "test" },
  routes: { sms: "sms", login: "login", refresh: "refresh", homes: "homes", devices: "devices", templateMap: "map", templateGet: "get", properties: "properties", action: "action" },
  properties: { program: "program", power: "power" }, actions: { start: "start", pause: "pause", schedule: "schedule", cancelSchedule: "cancel" },
} });
const { saveCentralSession } = await import("../../lib/central.ts");
await saveCentralSession("fixture-account", "13800138000", "演示账号", { sessionId: "test", signingToken: "test", openId: "test", context: { cookies: {} } });
const runtime = join(directory, "app");
cpSync(join(root, ".next/standalone"), runtime, { recursive: true });

let selection = [1, 2, 3]; let opens = 0; let fail = false; let dryerState = 2; let dryerRemaining = 42; let dryerReads = 0;
const door = (id: number) => ({ doorControlId: id, doorControlName: ["", "小区东门", "小区西门", "一单元门", "北侧大门"][id] });
function json(response: http.ServerResponse, value: unknown) { response.setHeader("content-type", "application/json"); response.end(JSON.stringify(value)); }
const provider = http.createServer(async (request, response) => {
  const url = new URL(request.url || "/", upstreamOrigin); const chunks: Buffer[] = [];
  for await (const chunk of request) chunks.push(Buffer.from(chunk));
  let data: unknown = {}; let code = 0;
  if (url.pathname === "/groups") data = [{ communityId: 8, communityName: "演示小区" }];
  else if (url.pathname === "/home") data = { commonlyUsedDoor: { first: door(selection[0]) }, userDoorDTOS: selection.slice(1).map(door) };
  else if (url.pathname === "/all") data = { gateDoorList: [1, 2, 4].map(door), buildingDoorList: [door(3)], customDoorList: [] };
  else if (url.pathname === "/sort") {
    selection = (JSON.parse(Buffer.concat(chunks).toString()) as { list: Array<{ commondoorControlIds: number[] }> }).list[0].commondoorControlIds;
    for (const id of [4, 2, 1, 3]) if (selection.length < 3 && !selection.includes(id)) selection.push(id);
  } else if (url.pathname === "/operate") {
    opens++; await new Promise((resolve) => setTimeout(resolve, 450)); if (fail) code = 1;
  } else if (url.pathname === "/fixture/state") data = { opens };
  else if (url.pathname === "/fixture/fail") { fail = !fail; data = { fail }; }
  else code = 1;
  json(response, { code, data, msg: code ? "模拟开门失败" : "开门请求已确认" });
});
const log = openSync(join(directory, "server.log"), "a");
const child = spawn(process.execPath, [join(runtime, "server.js")], { cwd: runtime, env: { ...process.env, HOSTNAME: "127.0.0.1", PORT: String(port - 2) }, stdio: ["ignore", log, log] });
const summary = { id: "vehicle", name: "演示车辆", online: true, estimatedRangeKm: 520, tractionBatteryPercent: 75, fuelPercent: 60, electricRangeKm: 110, fuelRangeKm: 410, odometerKm: 15800, updatedAt: "2026-11-28T10:20:00Z", powerState: "off", doorsOpen: { frontLeft: false }, doorsUnlocked: { frontLeft: false } };
const energy = { recentTrend: [], updatedAt: summary.updatedAt };
const proxy = http.createServer((request, response) => {
  const url = new URL(request.url || "/", origin); const path = url.pathname; const operation = path.split("/").at(-1); let data: unknown;
  if (path === "/api/v1/fixture/dryer-state") {
    if (request.method === "POST") {
      dryerState = Number(url.searchParams.get("state") || 2);
      dryerRemaining = Number(url.searchParams.get("remaining") || 42);
    }
    json(response, { ok: true, data: { state: dryerState, reads: dryerReads } }); return;
  }
  if (path === "/api/v1/dryer/status") dryerReads++;
  if (path === "/api/v1/fixture/open-result" && request.method === "POST") {
    fail = url.searchParams.get("fail") === "1";
    json(response, { ok: true, data: { fail } }); return;
  }
  // Other module reads are stable presentation fixtures; gate/grant routes
  // below use the actual application, database, authentication and adapter.
  if (path.startsWith("/api/v1/auto/")) data = operation === "profile" ? { displayName: "演示账号" } : operation === "bootstrap" ? { vehicles: [{ id: "vehicle", name: "演示车辆" }], snapshot: { summary, energy } } : operation === "status" ? summary : { summary, energy };
  if (path.startsWith("/api/v1/dryer/")) data = operation === "profile" ? { displayName: "演示账号" } : operation === "homes" ? { homeList: [{ homegroupId: "home" }] } : operation === "devices" ? { homeList: [{ roomList: [{ applianceList: [{ applianceCode: "dryer", name: "演示干衣机", type: "0xdc" }] }] }] } : operation === "capabilities" ? { programs: [{ value: 2, name: "日常烘干", minutes: 60, group: "日常程序", icon: "shirt" }] } : { "dryer.power": true, "dryer.workStatus": dryerState, "dryer.currentDryingProgramId": 2, "dryer.remainingRunningTime": dryerState === 6 ? 0 : dryerRemaining };
  if (path.startsWith("/api/v1/lock/")) data = operation === "profile" ? { displayName: "演示账号" } : operation === "devices" ? [{ id: "lock", name: "演示门锁" }] : operation === "detail" ? { name: "演示门锁", wifiName: "Home Wi-Fi", wifiSignal: "良好", battery: "80", cameraBattery: "70", batteryUpdatedAt: "2026-11-28T10:20:00Z" } : { items: [] };
  if (data !== undefined) { json(response, { ok: true, data }); return; }
  const forwarded = http.request({ hostname: "127.0.0.1", port: port - 2, path: request.url, method: request.method, headers: { ...request.headers, host: new URL(nativeOrigin).host, "cf-access-jwt-assertion": "fixture-only" } }, (upstream) => { response.writeHead(upstream.statusCode || 502, upstream.headers); upstream.pipe(response); });
  forwarded.on("error", () => { response.writeHead(502); response.end("Fixture starting"); }); request.pipe(forwarded);
});
await Promise.all([new Promise<void>((resolve) => provider.listen(port - 1, "127.0.0.1", resolve)), new Promise<void>((resolve) => proxy.listen(port, "127.0.0.1", resolve))]);
function stop() { child.kill("SIGTERM"); provider.close(); proxy.close(); process.exit(0); }
process.on("SIGINT", stop); process.on("SIGTERM", stop);
child.on("exit", (code) => { if (code) { console.error("Fixture application exited; inspect its temporary server log"); stop(); } });
console.log(`Fixture Web: ${origin}\nFixture UI test API: ${origin}/api/v1\nTemporary state and logs: ${directory}`);
