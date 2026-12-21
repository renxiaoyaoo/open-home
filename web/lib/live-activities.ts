import { getDb } from "../db/index.ts";

export type LiveActivityProvider = "living" | "auto";
export type LiveActivityEnvironment = "sandbox" | "production";

function identifier(value: unknown, label: string) {
  const text = String(value || "").trim();
  if (!text || text.length > 160 || !/^[A-Za-z0-9._:-]+$/.test(text)) throw new Error(`${label} is invalid`);
  return text;
}

function provider(value: unknown): LiveActivityProvider {
  if (value !== "living" && value !== "auto") throw new Error("Live Activity provider is invalid");
  return value;
}

function environment(value: unknown): LiveActivityEnvironment {
  if (value !== "sandbox" && value !== "production") throw new Error("Live Activity environment is invalid");
  return value;
}

function pushToken(value: unknown) {
  const token = String(value || "").toLowerCase();
  if (!/^[0-9a-f]{64,512}$/.test(token) || token.length % 2 !== 0) throw new Error("Live Activity push token is invalid");
  return token;
}

export async function registerLiveActivity(deviceId: string, input: { activityId?: unknown; provider?: unknown; resourceId?: unknown; pushToken?: unknown; environment?: unknown }) {
  const activityId = identifier(input.activityId, "Live Activity ID");
  const resourceId = identifier(input.resourceId, "Live Activity resource ID");
  const providerId = provider(input.provider);
  const token = pushToken(input.pushToken);
  const targetEnvironment = environment(input.environment);
  const now = Date.now();
  const db = await getDb();
  await db.prepare("INSERT INTO live_activities (activity_id,device_id,provider,resource_id,push_token,environment,created_at,updated_at) VALUES (?,?,?,?,?,?,?,?) ON CONFLICT(device_id,provider,resource_id) DO UPDATE SET activity_id=excluded.activity_id,push_token=excluded.push_token,environment=excluded.environment,updated_at=excluded.updated_at").bind(activityId, deviceId, providerId, resourceId, token, targetEnvironment, now, now).run();
  await db.prepare("UPDATE live_activity_watches SET started_at=COALESCE(started_at,?),updated_at=? WHERE device_id=? AND provider=? AND resource_id=?").bind(now, now, deviceId, providerId, resourceId).run();
  return { activityId };
}

export async function unregisterLiveActivity(deviceId: string, rawActivityId: unknown) {
  const activityId = identifier(rawActivityId, "Live Activity ID");
  await (await getDb()).prepare("DELETE FROM live_activities WHERE activity_id=? AND device_id=?").bind(activityId, deviceId).run();
  return { activityId };
}

export async function removeLiveActivityTarget(rawActivityId: unknown) {
  const activityId = identifier(rawActivityId, "Live Activity ID");
  await (await getDb()).prepare("DELETE FROM live_activities WHERE activity_id=?").bind(activityId).run();
}

export async function markLiveActivityPushed(rawActivityId: unknown, stateHash: string) {
  const activityId = identifier(rawActivityId, "Live Activity ID");
  await (await getDb()).prepare("UPDATE live_activities SET last_state_hash=?,last_pushed_at=? WHERE activity_id=?").bind(stateHash, Date.now(), activityId).run();
}

export async function liveActivityResources() {
  return (await (await getDb()).prepare("SELECT provider,resourceId FROM (SELECT l.provider AS provider,l.resource_id AS resourceId FROM live_activities l JOIN client_devices d ON d.id=l.device_id WHERE d.revoked_at IS NULL UNION SELECT w.provider,w.resource_id FROM live_activity_watches w JOIN client_devices d ON d.id=w.device_id WHERE d.revoked_at IS NULL) ORDER BY provider,resourceId").all<{ provider: LiveActivityProvider; resourceId: string }>()).results;
}

export async function liveActivityTargets(providerId: LiveActivityProvider, resourceId: string) {
  const rows = (await (await getDb()).prepare("SELECT l.activity_id AS activityId,l.push_token AS pushToken,l.environment,l.last_state_hash AS lastStateHash FROM live_activities l JOIN client_devices d ON d.id=l.device_id WHERE l.provider=? AND l.resource_id=? AND d.revoked_at IS NULL").bind(providerId, resourceId).all<{ activityId: string; pushToken: string; environment: LiveActivityEnvironment; lastStateHash: string | null }>()).results;
  return rows.map((row) => ({ activityId: row.activityId, pushToken: row.pushToken, environment: row.environment, lastStateHash: row.lastStateHash }));
}

// Push-to-start: a per-device token the server uses to remotely start a
// Live Activity while the app is closed, plus per-device watches naming
// the dryer/vehicle resources cron should monitor. started_at marks the
// current active episode so cron starts each episode at most once per
// device; it clears when the resource goes inactive.
export async function registerPushToStart(deviceId: string, input: { pushToken?: unknown; environment?: unknown }) {
  const token = pushToken(input.pushToken);
  const targetEnvironment = environment(input.environment);
  const now = Date.now();
  await (await getDb()).prepare("INSERT INTO live_activity_push_to_start (device_id,push_token,environment,created_at,updated_at) VALUES (?,?,?,?,?) ON CONFLICT(device_id) DO UPDATE SET push_token=excluded.push_token,environment=excluded.environment,updated_at=excluded.updated_at").bind(deviceId, token, targetEnvironment, now, now).run();
  return { registered: true };
}

export async function removePushToStart(deviceId: string) {
  const db = await getDb();
  await db.prepare("DELETE FROM live_activity_push_to_start WHERE device_id=?").bind(deviceId).run();
  await db.prepare("DELETE FROM live_activity_watches WHERE device_id=?").bind(deviceId).run();
  return { registered: false };
}

export async function removePushToStartToken(deviceId: string) {
  await (await getDb()).prepare("DELETE FROM live_activity_push_to_start WHERE device_id=?").bind(deviceId).run();
}

function resourceName(value: unknown) {
  const text = String(value || "").trim();
  if (!text || text.length > 80) throw new Error("Live Activity resource name is invalid");
  return text;
}

export async function registerLiveActivityWatch(deviceId: string, input: { provider?: unknown; resourceId?: unknown; resourceName?: unknown }) {
  const providerId = provider(input.provider);
  const resourceId = identifier(input.resourceId, "Live Activity resource ID");
  const name = resourceName(input.resourceName);
  const now = Date.now();
  await (await getDb()).prepare("INSERT INTO live_activity_watches (device_id,provider,resource_id,resource_name,started_at,created_at,updated_at) VALUES (?,?,?,?,NULL,?,?) ON CONFLICT(device_id,provider,resource_id) DO UPDATE SET resource_name=excluded.resource_name,updated_at=excluded.updated_at").bind(deviceId, providerId, resourceId, name, now, now).run();
  return { provider: providerId, resourceId };
}

export async function removeLiveActivityWatch(deviceId: string, rawProvider: unknown) {
  const providerId = provider(rawProvider);
  await (await getDb()).prepare("DELETE FROM live_activity_watches WHERE device_id=? AND provider=?").bind(deviceId, providerId).run();
  return { provider: providerId };
}

export type PushToStartTarget = { deviceId: string; resourceName: string; pushToken: string; environment: LiveActivityEnvironment };

// Devices that watch this resource, have a push-to-start token, have no
// registered activity for it, and have not been started this episode.
export async function pushToStartTargets(providerId: LiveActivityProvider, resourceId: string): Promise<PushToStartTarget[]> {
  const rows = (await (await getDb()).prepare("SELECT w.device_id AS deviceId,w.resource_name AS resourceName,t.push_token AS pushToken,t.environment FROM live_activity_watches w JOIN live_activity_push_to_start t ON t.device_id=w.device_id JOIN client_devices d ON d.id=w.device_id WHERE w.provider=? AND w.resource_id=? AND w.started_at IS NULL AND d.revoked_at IS NULL AND NOT EXISTS (SELECT 1 FROM live_activities l WHERE l.device_id=w.device_id AND l.provider=w.provider AND l.resource_id=w.resource_id)").bind(providerId, resourceId).all<PushToStartTarget>()).results;
  return rows;
}

export async function markWatchStarted(deviceId: string, providerId: LiveActivityProvider, resourceId: string) {
  const now = Date.now();
  await (await getDb()).prepare("UPDATE live_activity_watches SET started_at=?,updated_at=? WHERE device_id=? AND provider=? AND resource_id=?").bind(now, now, deviceId, providerId, resourceId).run();
}

export async function clearWatchStarted(providerId: LiveActivityProvider, resourceId: string) {
  await (await getDb()).prepare("UPDATE live_activity_watches SET started_at=NULL,updated_at=? WHERE provider=? AND resource_id=? AND started_at IS NOT NULL").bind(Date.now(), providerId, resourceId).run();
}
