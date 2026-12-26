import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { DatabaseSync } from "node:sqlite";
import { Script } from "node:vm";
import { GUEST_SCHEMA } from "../db/guest-schema.ts";
import { guestPage } from "../lib/guest-page.ts";

test("guest HTML ships parseable local-only code without embedding a share secret", () => {
  const html = guestPage("test-nonce");
  const script = html.match(/<script nonce="test-nonce">([\s\S]*?)<\/script>/)?.[1];
  assert.ok(script);
  assert.ok(html.indexOf('id="status"') > html.indexOf('id="actions"'), "Feedback follows controls so it cannot shift buttons");
  assert.doesNotThrow(() => new Script(script));
  assert.equal(html.includes('src="https://'), false);
  assert.equal(html.includes('href="https://'), false);
  assert.ok(script.includes("location.hash.slice(1)"));
  assert.equal(script.includes("history.replaceState"), false, "Keep the fragment so reload preserves access");
  assert.equal(/localStorage|sessionStorage/.test(script), false, "Link access does not need a browser cache");
});

test("Node and D1 create the same durable guest-access tables", () => {
  const node = new DatabaseSync(":memory:"); const worker = new DatabaseSync(":memory:");
  try {
    node.exec(GUEST_SCHEMA);
    worker.exec(readFileSync(new URL("../drizzle/0012_delivery_guest_access.sql", import.meta.url), "utf8"));
    worker.exec(readFileSync(new URL("../drizzle/0013_guest_copy_link.sql", import.meta.url), "utf8"));
    for (const table of ["guest_grants", "guest_attempts"]) {
      assert.deepEqual(node.prepare(`PRAGMA table_info(${table})`).all(), worker.prepare(`PRAGMA table_info(${table})`).all());
      assert.deepEqual(node.prepare(`PRAGMA foreign_key_list(${table})`).all(), worker.prepare(`PRAGMA foreign_key_list(${table})`).all());
    }
    for (const database of [node, worker]) {
      database.prepare("INSERT INTO guest_grants (id,token_hash,encrypted_doors,created_at,expires_at) VALUES ('test','hash','encrypted',0,1)").run();
      assert.throws(() => database.prepare("INSERT INTO guest_attempts (id,grant_id,door_id,request_key,state,created_at) VALUES ('test','test','door','request','invalid',0)").run());
    }
  } finally { node.close(); worker.close(); }
});

test("guest grants enforce scope, independent quotas, batch outcomes, replay, concurrency, expiry and revocation", async () => {
  const directory = mkdtempSync(join(tmpdir(), "openhome-guests-"));
  process.env.OPENHOME_DATABASE_PATH = join(directory, "test.sqlite");
  process.env.OPENHOME_SESSION_ENCRYPTION_KEY = "12".repeat(32);
  process.env.OPENHOME_PROVIDER_BUNDLE = JSON.stringify({ schemaVersion: 1, access: {
    baseUrls: { mobile: "https://provider.example/", app: "https://provider.example/", gateway: "https://provider.example/" },
    credentials: { appId: "test", appSecret: "test", encryptionKey: "FBC213C4C7BEEBD2AA4EDBF0F681C41B", signingKey: "test" },
    client: { version: "1", channel: "test", vendor: "test", versionCode: "1", platform: "0" },
    routes: { login: "login", profile: "profile", communities: "groups", homeItems: "home", allItems: "all", sortItems: "sort", operate: "operate", sms: "sms" }, passwordModels: [],
  }, device: {
    baseUrl: "https://device.example/", credentials: { appId: "test", appKey: "test", iotKey: "test", hmacKey: "test", deviceId: "test" },
    client: { version: "1", secretVersion: "1", platformId: "1", clientType: "1", language: "en", source: "test", module: "test" },
    routes: { sms: "sms", login: "login", refresh: "refresh", homes: "homes", devices: "devices", templateMap: "map", templateGet: "template", properties: "properties", action: "action" },
    properties: { program: "program", power: "power" }, actions: { start: "start", pause: "pause", schedule: "schedule", cancelSchedule: "cancel" },
  } });
  const originalFetch = globalThis.fetch;
  const sends: number[] = []; let rejectDoor = 0; let uncertainDoor = 0; let unitDoorAvailable = true; let favoriteIds: number[] | null = null;
  const door = (id: number) => ({ doorControlId: id, doorControlName: `测试门 ${id}` });
  globalThis.fetch = async (input) => {
    const url = new URL(String(input));
    if (url.searchParams.get("sessionId") === "expired") return Response.json({ code: 40002, msg: "登录已超时" });
    if (url.pathname === "/groups") return Response.json({ code: 0, data: [{ communityId: 8, communityName: "测试小区" }] });
    if (url.pathname === "/home") return Response.json({ code: 0, data: { userDoorDTOS: (unitDoorAvailable ? [1, 2, 3] : [1, 2]).filter((id) => !favoriteIds || favoriteIds.includes(id)).map(door) } });
    if (url.pathname === "/all") return Response.json({ code: 0, data: { gateDoorList: [door(1), door(2)], buildingDoorList: unitDoorAvailable ? [door(3)] : [], customDoorList: [] } });
    assert.equal(url.pathname, "/operate");
    const id = Number(url.searchParams.get("doorControlId")); sends.push(id);
    await new Promise((resolve) => setTimeout(resolve, 10));
    if (id === uncertainDoor) throw new Error("Simulated lost reply");
    return Response.json({ code: id === rejectDoor ? 1 : 0, msg: id === rejectDoor ? "拒绝" : "已接受" });
  };
  try {
    const { saveCentralSession } = await import("../lib/central.ts");
    const { refreshPublicDoors } = await import("../lib/access-service.ts");
    const { getDb } = await import("../db/index.ts");
    const { createGuestGrant, readGuestGrant, openGuestDoors, revokeGuestGrant, guestAudit, listGuestGrants, guestGrantLink } = await import("../lib/guest-access.ts");
    await saveCentralSession("test-account", "13800138000", "测试", { sessionId: "test", signingToken: "test", openId: "test", context: { cookies: {} } });
    const doors = (await refreshPublicDoors()).doors;
    const choices = doors.map((d) => ({ id: d.id, entrance: d.name !== "测试门 3" }));
    const create = () => createGuestGrant({ doors: choices }, "https://native.example/api/v1");
    for (const durationMinutes of [60, 90, 120, 150, 180]) {
      const grant = await createGuestGrant({ doors: choices, durationMinutes }, "https://native.example/api/v1");
      assert.equal(grant.expiresAt - grant.createdAt, durationMinutes * 60_000);
      assert.equal(grant.durationMinutes, durationMinutes);
    }
    for (const durationMinutes of [0, 59, 61, 105, 181, "90"]) {
      await assert.rejects(() => createGuestGrant({ doors: choices, durationMinutes }, "https://native.example/api/v1"));
    }
    const template = await createGuestGrant({ doors: choices, durationMinutes: 150 }, "https://native.example/api/v1");
    await revokeGuestGrant(template.id);
    const renewed = await createGuestGrant({ templateGrantId: template.id }, "https://native.example/api/v1");
    assert.notEqual(renewed.id, template.id);
    assert.notEqual(renewed.shareURL, template.shareURL);
    assert.equal(renewed.durationMinutes, 150);
    assert.equal(renewed.state, "active");
    assert.deepEqual(renewed.doors.map(({ id, entrance, remaining }) => ({ id, entrance, remaining })), template.doors.map(({ id, entrance }) => ({ id, entrance, remaining: 2 })));
    assert.equal((await readGuestGrant(new URL(template.shareURL).hash.slice(1))).state, "revoked");
    unitDoorAvailable = false;
    await assert.rejects(() => createGuestGrant({ templateGrantId: template.id }, "https://native.example/api/v1"), /所选门禁已不可用/);
    unitDoorAvailable = true;
    await assert.rejects(() => createGuestGrant({ templateGrantId: template.id, doors: choices }, "https://native.example/api/v1"));
    const issued = await create(); const token = new URL(issued.shareURL).hash.slice(1);
    assert.equal(issued.expiresAt - issued.createdAt, 90 * 60_000);
    assert.equal(issued.doors.length, 3);
    assert.equal(issued.canCopy, true);
    assert.equal((await guestGrantLink(issued.id, "https://native.example/api/v1")).shareURL, issued.shareURL);
    const stored = await (await getDb()).prepare("SELECT encrypted_token AS value FROM guest_grants WHERE id=?").bind(issued.id).first<{ value: string }>();
    assert.equal(stored!.value.includes(token), false);
    assert.equal(JSON.stringify(await readGuestGrant(token)).includes(token), false);
    assert.equal(issued.doors.every((d) => d.remaining === 2), true);
    assert.equal("shareURL" in (await listGuestGrants())[0], false);
    await readGuestGrant(token); await readGuestGrant(token);
    assert.equal(sends.length, 0, "previews are read-only");
    await assert.rejects(() => readGuestGrant(`${token.slice(0, -1)}!`));
    await assert.rejects(() => createGuestGrant({ doors: [{ id: "unavailable", entrance: true }] }, "https://native.example/api/v1"));
    await assert.rejects(() => openGuestDoors(token, { doorId: "unavailable" }, randomUUID()));
    rejectDoor = 2;
    const key = randomUUID();
    const batch = await openGuestDoors(token, { entrance: true }, key);
    assert.deepEqual(batch.results.map((r) => r.state).sort(), ["failed", "success"]);
    assert.equal(batch.grant.doors.find((d) => d.name === "测试门 1")?.remaining, 1);
    assert.equal(batch.grant.doors.find((d) => d.name === "测试门 2")?.remaining, 2);
    assert.equal(batch.grant.doors.find((d) => d.name === "测试门 3")?.remaining, 2);
    await openGuestDoors(token, { entrance: true }, key);
    assert.equal(sends.length, 2, "same request key never resends even failed members");
    rejectDoor = 0;
    const target = issued.doors.find((d) => d.name === "测试门 1")!.id;
    await Promise.all(Array.from({ length: 6 }, () => openGuestDoors(token, { doorId: target }, randomUUID())));
    assert.equal(sends.filter((id) => id === 1).length, 2, "competing requests cannot exceed two opens");
    assert.equal((await readGuestGrant(token)).doors.find((d) => d.id === target)?.remaining, 0);
    const uncertain = issued.doors.find((d) => d.name === "测试门 3")!.id;
    uncertainDoor = 3;
    const lost = await openGuestDoors(token, { doorId: uncertain }, randomUUID());
    assert.equal(lost.results[0].state, "unknown");
    assert.equal(lost.grant.doors.find((d) => d.id === uncertain)?.remaining, 1);
    assert.equal(lost.grant.doors.find((d) => d.id === uncertain)?.uncertain, true);
    const audit = await guestAudit(issued.id);
    assert.equal(audit.some((e) => e.kind === "created"), true);
    assert.equal(audit.some((e) => e.state === "unknown"), true);
    assert.equal(JSON.stringify(audit).includes(token), false);
    await revokeGuestGrant(issued.id);
    await assert.rejects(() => guestGrantLink(issued.id, "https://native.example/api/v1"));
    const count = sends.length;
    assert.equal((await openGuestDoors(token, { entrance: true }, randomUUID())).results.every((r) => r.state === "denied"), true);
    assert.equal(sends.length, count);
    assert.equal((await readGuestGrant(token)).state, "revoked");
    assert.equal((await guestAudit(issued.id)).some((e) => e.kind === "revoked"), true);
    const expired = await create();
    await (await getDb()).prepare("UPDATE guest_grants SET expires_at=? WHERE id=?").bind(Date.now() - 1, expired.id).run();
    const expiredToken = new URL(expired.shareURL).hash.slice(1);
    assert.equal((await openGuestDoors(expiredToken, { entrance: true }, randomUUID())).results.every((r) => r.state === "denied"), true);
    assert.equal(sends.length, count);
    assert.equal((await readGuestGrant(expiredToken)).state, "expired");
    await assert.rejects(() => guestGrantLink(expired.id, "https://native.example/api/v1"));
    for (const maxUses of [0, 6, 1.5, "2"]) {
      await assert.rejects(() => createGuestGrant({ doors: [{ ...choices[0], maxUses }] }, "https://native.example/api/v1"));
    }
    assert.equal(doors.find(d => d.name === "测试门 3")!.canAggregate, false);
    await assert.rejects(() => createGuestGrant({ doors: [{ id: choices[2].id, entrance: true }] }, "https://native.example/api/v1"), /不支持聚合/);
    uncertainDoor = 0;
    const varying = await createGuestGrant({ doors: choices.map((choice, i) => ({ ...choice, maxUses: [1, 3, 5][i] })) }, "https://native.example/api/v1");
    const varyingToken = new URL(varying.shareURL).hash.slice(1);
    const batchKey = randomUUID();
    const firstBatch = await openGuestDoors(varyingToken, { entrance: true }, batchKey);
    assert.deepEqual(firstBatch.grant.doors.map(d => d.remaining), [0, 2, 5]);
    const secondBatch = await openGuestDoors(varyingToken, { entrance: true }, randomUUID());
    assert.equal(secondBatch.results.length, 1, "exhausted entrance is skipped without replacing other doors");
    const beforeReplay = sends.length;
    await openGuestDoors(varyingToken, { entrance: true }, batchKey);
    assert.equal(sends.length, beforeReplay, "aggregate replay must not resend exhausted doors");
    const unit = varying.doors[2];
    for (let i = 0; i < 6; i++) await openGuestDoors(varyingToken, { doorId: unit.id }, randomUUID());
    assert.equal((await readGuestGrant(varyingToken)).doors[2].remaining, 0);
    const unitAudit = (await guestAudit(varying.id)).filter(e => e.doorName === unit.name && e.state === "success");
    assert.equal(unitAudit.length, 5);
    assert.ok(unitAudit.some(e => e.remainingBefore === 5 && e.remainingAfter === 4));
    const fresh = await createGuestGrant({ templateGrantId: varying.id }, "https://native.example/api/v1");
    assert.deepEqual(fresh.doors.map(d => d.maxUses), [1, 3, 5]);
    assert.deepEqual(fresh.doors.map(d => d.remaining), [1, 3, 5]);

    // New grants may only pick favorites; a template keeps its doors even
    // after one is un-favorited.
    favoriteIds = [1, 2];
    const unfavorited = (await refreshPublicDoors()).doors.find((d) => d.name === "测试门 3")!;
    assert.equal(unfavorited.selected, false);
    await assert.rejects(() => createGuestGrant({ doors: [{ id: unfavorited.id, entrance: false }] }, "https://native.example/api/v1"), /只能选择已收藏的门禁/);
    const keptTemplate = await createGuestGrant({ templateGrantId: varying.id }, "https://native.example/api/v1");
    assert.deepEqual(keptTemplate.doors.map((d) => d.name), ["测试门 1", "测试门 2", "测试门 3"]);
    favoriteIds = null;

    // One expired account among healthy ones must not be reported as the
    // door itself being unavailable.
    await saveCentralSession("expired-account", "13900139000", "过期", { sessionId: "expired", signingToken: "expired", openId: "expired", context: { cookies: {} } });
    unitDoorAvailable = false;
    await assert.rejects(() => createGuestGrant({ templateGrantId: template.id }, "https://native.example/api/v1"), /账号登录已过期，门禁刷新失败/);
    unitDoorAvailable = true;
    await (await getDb()).prepare("DELETE FROM accounts WHERE id=?").bind("expired-account").run();

    // Re-login under a new account id changes every door id; regenerating
    // must still resolve the same physical doors from the template.
    await saveCentralSession("relogin-account", "13700137000", "重登", { sessionId: "test", signingToken: "test", openId: "test", context: { cookies: {} } });
    await (await getDb()).prepare("DELETE FROM accounts WHERE id=?").bind("test-account").run();
    const reloginDoors = (await refreshPublicDoors()).doors;
    assert.equal(reloginDoors.some((d) => choices.some((c) => c.id === d.id)), false, "door ids embed the account id");
    const regenerated = await createGuestGrant({ templateGrantId: varying.id }, "https://native.example/api/v1");
    assert.deepEqual(regenerated.doors.map((d) => d.name), ["测试门 1", "测试门 2", "测试门 3"]);
    assert.deepEqual(regenerated.doors.map((d) => d.id), reloginDoors.map((d) => d.id));
    assert.deepEqual(regenerated.doors.map((d) => d.maxUses), [1, 3, 5]);

  } finally {
    globalThis.fetch = originalFetch;
    rmSync(directory, { recursive: true, force: true });
  }
});
