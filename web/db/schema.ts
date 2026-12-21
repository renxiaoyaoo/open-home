import { sql } from "drizzle-orm";
import { check, index, integer, primaryKey, sqliteTable, text, uniqueIndex } from "drizzle-orm/sqlite-core";

export const gateAccounts = sqliteTable("accounts", {
  id: text("id").primaryKey(),
  provider: text("provider").notNull().default("opengate"),
  mobileFingerprint: text("mobile_fingerprint"),
  mobileMask: text("mobile_mask").notNull(),
  displayName: text("display_name"),
  status: text("status").notNull().default("pending"),
  createdAt: integer("created_at").notNull(),
  updatedAt: integer("updated_at").notNull(),
}, (table) => [uniqueIndex("accounts_provider_mobile_fingerprint").on(table.provider, table.mobileFingerprint)]);

export const gateSessions = sqliteTable("sessions", {
  accountId: text("account_id").primaryKey().references(() => gateAccounts.id, { onDelete: "cascade" }),
  encryptedState: text("encrypted_state").notNull(),
  verifiedAt: integer("verified_at").notNull(),
  updatedAt: integer("updated_at").notNull(),
});

export const providerLeases = sqliteTable("provider_leases", {
  accountId: text("account_id").primaryKey().references(() => gateAccounts.id, { onDelete: "cascade" }),
  owner: text("owner").notNull(),
  expiresAt: integer("expires_at").notNull(),
});

export const activationCodes = sqliteTable("activation_codes", {
  id: text("id").primaryKey(),
  secretHash: text("secret_hash").notNull().unique(),
  expiresAt: integer("expires_at").notNull(),
  createdAt: integer("created_at").notNull(),
});

export const clientDevices = sqliteTable("client_devices", {
  id: text("id").primaryKey(),
  name: text("name").notNull(),
  instanceHash: text("instance_hash").unique(),
  tokenHash: text("token_hash").notNull().unique(),
  createdAt: integer("created_at").notNull(),
  lastSeenAt: integer("last_seen_at").notNull(),
  revokedAt: integer("revoked_at"),
});

export const liveActivities = sqliteTable("live_activities", {
  activityId: text("activity_id").primaryKey(),
  deviceId: text("device_id").notNull().references(() => clientDevices.id, { onDelete: "cascade" }),
  provider: text("provider").notNull(),
  resourceId: text("resource_id").notNull(),
  pushToken: text("push_token").notNull(),
  environment: text("environment").notNull(),
  lastStateHash: text("last_state_hash"),
  lastPushedAt: integer("last_pushed_at"),
  createdAt: integer("created_at").notNull(),
  updatedAt: integer("updated_at").notNull(),
}, (table) => [uniqueIndex("live_activities_device_resource").on(table.deviceId, table.provider, table.resourceId)]);

export const liveActivityPushToStart = sqliteTable("live_activity_push_to_start", {
  deviceId: text("device_id").primaryKey().references(() => clientDevices.id, { onDelete: "cascade" }),
  pushToken: text("push_token").notNull(),
  environment: text("environment").notNull(),
  createdAt: integer("created_at").notNull(),
  updatedAt: integer("updated_at").notNull(),
});

export const liveActivityWatches = sqliteTable("live_activity_watches", {
  deviceId: text("device_id").notNull().references(() => clientDevices.id, { onDelete: "cascade" }),
  provider: text("provider").notNull(),
  resourceId: text("resource_id").notNull(),
  resourceName: text("resource_name").notNull(),
  startedAt: integer("started_at"),
  createdAt: integer("created_at").notNull(),
  updatedAt: integer("updated_at").notNull(),
}, (table) => [primaryKey({ columns: [table.deviceId, table.provider, table.resourceId] })]);

export const guestGrants = sqliteTable("guest_grants", {
  id: text("id").primaryKey(),
  tokenHash: text("token_hash").notNull().unique(),
  encryptedDoors: text("encrypted_doors").notNull(),
  encryptedToken: text("encrypted_token"),
  createdAt: integer("created_at").notNull(),
  expiresAt: integer("expires_at").notNull(),
  revokedAt: integer("revoked_at"),
});
export const guestAttempts = sqliteTable("guest_attempts", {
  id: text("id").primaryKey(),
  grantId: text("grant_id").notNull().references(() => guestGrants.id),
  doorId: text("door_id").notNull(),
  requestKey: text("request_key").notNull(),
  state: text("state", { enum: ["pending", "success", "failed", "unknown", "denied"] }).notNull(),
  createdAt: integer("created_at").notNull(),
  completedAt: integer("completed_at"),
}, (table) => [
  check("guest_attempts_state", sql`${table.state} IN ('pending','success','failed','unknown','denied')`),
  uniqueIndex("guest_attempts_request").on(table.grantId, table.doorId, table.requestKey),
  index("guest_attempts_allowance").on(table.grantId, table.doorId, table.state),
]);
