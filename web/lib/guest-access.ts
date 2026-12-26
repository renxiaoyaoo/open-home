import { randomBytes, randomUUID } from "node:crypto";
import { getDb } from "../db/index.ts";
import { openPublicDoor, refreshPublicDoors } from "./access-service.ts";
import { openSession, sealSession, stableOpaqueId } from "./session-crypto.ts";
import { readDoorHandle } from "./door-handle.ts";
import type { PublicDoor } from "./public-door.ts";
import type { GuestAuditEvent } from "./guest-contract.ts";
import { guestShareURL } from "./guest-origin.ts";

type GrantDoor = { id: string; name: string; communityName: string | null; handle: string; entrance: boolean; maxUses: number };
type Grant = { id: string; encryptedDoors: string; encryptedToken: string | null; createdAt: number; expiresAt: number; revokedAt: number | null };
type AttemptState = "pending" | "success" | "failed" | "unknown" | "denied";
type Attempt = { id: string; doorId: string; requestKey: string; state: AttemptState; createdAt: number; completedAt: number | null };
export class GuestAccessError extends Error {
  status: number;
  constructor(message: string, status = 400) { super(message); this.status = status; }
}
const grantColumns = "id,encrypted_doors AS encryptedDoors,encrypted_token AS encryptedToken,created_at AS createdAt,expires_at AS expiresAt,revoked_at AS revokedAt";
const attemptColumns = "id,door_id AS doorId,request_key AS requestKey,state,created_at AS createdAt,completed_at AS completedAt";
const durations = [60, 90, 120, 150, 180];
const pendingLifetime = 60_000;
function doorsOf(grant: Grant) { return openSession<GrantDoor[]>(grant.encryptedDoors).map((door) => ({ ...door, maxUses: door.maxUses ?? 2 })); }
function handleKey(handle: string) {
  try { const door = readDoorHandle(handle); return `${door.communityId}:${door.doorControlId}`; }
  catch { return null; }
}
// A template door must still resolve to a door the accounts can use right
// now. The stored id embeds the account id, so re-login changes every id;
// fall back to the physical door in the stored handle, then to a unique
// name+community match. Anything else is genuinely unavailable.
function resolveTemplateDoor(template: GrantDoor, doors: PublicDoor[]) {
  const byId = doors.find((door) => door.id === template.id);
  if (byId) return byId;
  const key = handleKey(template.handle);
  if (key) {
    const matches = doors.filter((door) => handleKey(door.handle) === key);
    if (matches.length) return matches.find((door) => door.selected) ?? matches[0];
  }
  const named = doors.filter((door) => door.name === template.name && (door.communityName ?? null) === (template.communityName ?? null));
  return named.length === 1 ? named[0] : undefined;
}
function effectiveState(attempt: Attempt): AttemptState { return attempt.state === "pending" && attempt.createdAt <= Date.now() - pendingLifetime ? "unknown" : attempt.state; }
function consumes(state: AttemptState) { return ["pending", "success", "unknown"].includes(state); }
function validID(value: string) { if (!/^[0-9a-f-]{36}$/i.test(value)) throw new GuestAccessError("通行记录不存在", 404); return value; }
async function grantByID(id: string) {
  const row = await (await getDb()).prepare(`SELECT ${grantColumns} FROM guest_grants WHERE id=?`).bind(validID(id)).first<Grant>();
  if (!row) throw new GuestAccessError("通行记录不存在", 404);
  return row;
}
async function grantByToken(token: string) {
  if (!/^[A-Za-z0-9_-]{43}$/.test(token)) throw new GuestAccessError("通行链接无效", 401);
  const row = await (await getDb()).prepare(`SELECT ${grantColumns} FROM guest_grants WHERE token_hash=?`).bind(stableOpaqueId("guest-token", [token])).first<Grant>();
  if (!row) throw new GuestAccessError("通行链接无效", 401);
  return row;
}
async function attemptsFor(id: string) { return (await (await getDb()).prepare(`SELECT ${attemptColumns} FROM guest_attempts WHERE grant_id=? ORDER BY created_at,id`).bind(id).all<Attempt>()).results; }
async function project(grant: Grant) {
  const attempts = await attemptsFor(grant.id);
  const doors = doorsOf(grant).map(({ id, name, communityName, entrance, maxUses }) => ({
    id, name, communityName, entrance, maxUses,
    remaining: Math.max(0, maxUses - attempts.filter((a) => a.doorId === id && consumes(a.state)).length),
    pending: attempts.some((a) => a.doorId === id && effectiveState(a) === "pending"),
    uncertain: attempts.some((a) => a.doorId === id && effectiveState(a) === "unknown"),
  }));
  const state = grant.revokedAt ? "revoked" : grant.expiresAt <= Date.now() ? "expired" : doors.every((d) => d.remaining === 0) ? "exhausted" : "active";
  return { id: grant.id, createdAt: grant.createdAt, expiresAt: grant.expiresAt, durationMinutes: (grant.expiresAt - grant.createdAt) / 60_000, revokedAt: grant.revokedAt, canCopy: state === "active" && Boolean(grant.encryptedToken), state, doors };
}

export async function createGuestGrant(input: unknown, publicAPIURL: string) {
  const body = input as { doors?: unknown; durationMinutes?: unknown; templateGrantId?: unknown };
  let selections = body?.doors;
  let durationMinutes = body?.durationMinutes ?? 90;
  let templateDoors: GrantDoor[] | undefined;
  if (body?.templateGrantId !== undefined) {
    if (typeof body.templateGrantId !== "string" || selections !== undefined) throw new GuestAccessError("通行配置无效");
    const template = await grantByID(body.templateGrantId);
    templateDoors = doorsOf(template);
    selections = templateDoors.map(({ id, entrance, maxUses }) => ({ id, entrance, maxUses }));
    durationMinutes = body.durationMinutes ?? (template.expiresAt - template.createdAt) / 60_000;
  }
  if (typeof durationMinutes !== "number" || !durations.includes(durationMinutes)) throw new GuestAccessError("有效期须为 1 至 3 小时，每半小时一档");
  if (!Array.isArray(selections) || !selections.length || selections.length > 100) throw new GuestAccessError("请选择门禁，单次最多 100 扇");
  const choices = selections as Array<{ id?: unknown; entrance?: unknown; maxUses?: unknown }>;
  if (choices.some((d) => !d || typeof d.id !== "string" || typeof d.entrance !== "boolean") || new Set(choices.map((d) => d.id)).size !== choices.length) throw new GuestAccessError("门禁选择无效");
  const available = await refreshPublicDoors();
  const doors = choices.map((choice, index) => {
    const template = templateDoors?.[index];
    const door = template ? resolveTemplateDoor(template, available.doors) : available.doors.find((d) => d.id === choice.id);
    if (!door) {
      // A failed account silently drops its doors from the refresh; say so
      // instead of claiming the door itself is gone.
      if (available.failedAccountCount > 0) throw new GuestAccessError(available.expiredAccountCount > 0 ? "账号登录已过期，门禁刷新失败，请重新登录后重试" : "账号门禁刷新失败，请稍后重试", 502);
      throw new GuestAccessError("所选门禁已不可用，请刷新后重试");
    }
    // New grants are picked from favorites only; regenerating a template
    // keeps its doors even if one was un-favorited since.
    if (!template && !door.selected) throw new GuestAccessError("只能选择已收藏的门禁，请先收藏后重试");
    if (choice.entrance && !door.canAggregate) throw new GuestAccessError("此门禁不支持聚合开启，请单独开门");
    const maxUses = choice.maxUses ?? 2;
    if (typeof maxUses !== "number" || !Number.isInteger(maxUses) || maxUses < 1 || maxUses > 5) throw new GuestAccessError("每扇门可开次数须为 1 至 5 次");
    return { maxUses, id: door.id, name: door.name, communityName: door.communityName ?? null, handle: door.handle, entrance: choice.entrance as boolean };
  });
  if (new Set(doors.map((door) => door.id)).size !== doors.length) throw new GuestAccessError("门禁选择无效");
  const now = Date.now(); const id = randomUUID(); const token = randomBytes(32).toString("base64url");
  const shareURL = guestShareURL(publicAPIURL, token);
  await (await getDb()).prepare("INSERT INTO guest_grants (id,token_hash,encrypted_doors,encrypted_token,created_at,expires_at) VALUES (?,?,?,?,?,?)")
    .bind(id, stableOpaqueId("guest-token", [token]), sealSession(doors), sealSession({ token }), now, now + durationMinutes * 60_000).run();
  return { ...await project(await grantByID(id)), shareURL };
}
export async function guestGrantLink(id: string, publicAPIURL: string) {
  const grant = await grantByID(id);
  if (!(await project(grant)).canCopy || !grant.encryptedToken) throw new GuestAccessError("此链接无法复制，请生成新链接", 410);
  const { token } = openSession<{ token: string }>(grant.encryptedToken);
  return { shareURL: guestShareURL(publicAPIURL, token) };
}
export async function listGuestGrants() {
  const rows = await (await getDb()).prepare(`SELECT ${grantColumns} FROM guest_grants ORDER BY created_at DESC LIMIT 100`).all<Grant>();
  return Promise.all(rows.results.map(project));
}
export async function revokeGuestGrant(id: string) {
  await grantByID(id);
  await (await getDb()).prepare("UPDATE guest_grants SET revoked_at=? WHERE id=? AND revoked_at IS NULL").bind(Date.now(), id).run();
  return project(await grantByID(id));
}
export async function guestAudit(id: string) {
  const grant = await grantByID(id); const doors = doorsOf(grant);
  const events: GuestAuditEvent[] = [
    { at: grant.createdAt, kind: "created", doorName: null, state: null, completedAt: null, remainingBefore: null, remainingAfter: null },
  ];
  if (grant.revokedAt) events.push({ at: grant.revokedAt, kind: "revoked", doorName: null, state: null, completedAt: null, remainingBefore: null, remainingAfter: null });
  const used = new Map<string, number>();
  for (const attempt of await attemptsFor(id)) {
    const limit = doors.find((door) => door.id === attempt.doorId)!.maxUses;
    const before = Math.max(0, limit - (used.get(attempt.doorId) ?? 0));
    const after = Math.max(0, before - (consumes(attempt.state) ? 1 : 0));
    used.set(attempt.doorId, limit - after);
    events.push({ at: attempt.createdAt, kind: "open", doorName: doors.find((d) => d.id === attempt.doorId)?.name ?? "门禁", state: effectiveState(attempt), completedAt: attempt.completedAt, remainingBefore: before, remainingAfter: after });
  }
  return events.sort((a, b) => b.at - a.at);
}
export async function readGuestGrant(token: string) { return project(await grantByToken(token)); }

export async function openGuestDoors(token: string, input: unknown, requestKey: string) {
  if (!/^[A-Za-z0-9_-]{16,80}$/.test(requestKey)) throw new GuestAccessError("缺少有效的操作编号");
  const grant = await grantByToken(token);
  const requested = input as { entrance?: unknown; doorId?: unknown };
  const all = doorsOf(grant);
  const attempts = await attemptsFor(grant.id);
  const targets = requested?.entrance === true ? all.filter((door) => door.entrance && (
    attempts.some((attempt) => attempt.doorId === door.id && attempt.requestKey === requestKey)
    || attempts.filter((attempt) => attempt.doorId === door.id && consumes(attempt.state)).length < door.maxUses
  )) : all.filter((door) => door.id === requested?.doorId);
  if (!targets.length) throw new GuestAccessError("未授权此门禁", 403);
  const db = await getDb();
  const results = await Promise.all(targets.map(async (door) => {
    const id = randomUUID(); const now = Date.now();
    // One SQL statement reserves an allowance AND records the attempt. This
    // serializes competing workers without a process-local lock or a cache.
    const claimed = await db.prepare(`INSERT INTO guest_attempts (id,grant_id,door_id,request_key,state,created_at)
      SELECT ?,?,?,?,CASE WHEN revoked_at IS NULL AND expires_at>?
      AND (SELECT COUNT(*) FROM guest_attempts WHERE grant_id=? AND door_id=? AND state IN ('pending','success','unknown'))<?
      AND NOT EXISTS (SELECT 1 FROM guest_attempts WHERE grant_id=? AND door_id=? AND state='pending' AND created_at>?)
      THEN 'pending' ELSE 'denied' END,? FROM guest_grants WHERE id=?
      AND (SELECT COUNT(*) FROM guest_attempts WHERE grant_id=?)<1024
      ON CONFLICT(grant_id,door_id,request_key) DO NOTHING RETURNING ${attemptColumns}`)
      .bind(id, grant.id, door.id, requestKey, now, grant.id, door.id, door.maxUses, grant.id, door.id, now - pendingLifetime, now, grant.id, grant.id).first<Attempt>();
    if (!claimed) {
      const previous = await db.prepare(`SELECT ${attemptColumns} FROM guest_attempts WHERE grant_id=? AND door_id=? AND request_key=?`).bind(grant.id, door.id, requestKey).first<Attempt>();
      return { doorId: door.id, state: previous ? effectiveState(previous) : "denied", replayed: true };
    }
    if (claimed.state === "denied") return { doorId: door.id, state: "denied" };
    // Revocation/expiry can change while the batch is being prepared. Check
    // again before dispatch; an already-dispatched request cannot be recalled.
    const latest = await grantByID(grant.id);
    let state: AttemptState = "failed";
    if (latest.revokedAt === null && latest.expiresAt > Date.now()) {
      try { state = (await openPublicDoor(door.handle, id)).ok ? "success" : "failed"; }
      catch { state = "unknown"; } // No retry: a lost reply may hide an accepted open.
    }
    await db.prepare("UPDATE guest_attempts SET state=?,completed_at=? WHERE id=?").bind(state, Date.now(), id).run();
    return { doorId: door.id, state };
  }));
  return { grant: await project(await grantByID(grant.id)), results };
}
