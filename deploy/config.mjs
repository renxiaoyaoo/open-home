import { realpathSync, chmodSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { createHash, randomBytes } from "node:crypto";
import { dirname, resolve } from "node:path";
import { parseEnv } from "node:util";
import { isProviderBundle } from "../web/lib/provider-bundle.ts";

export const webRoot = resolve(import.meta.dirname, "../web");
export const defaultProfile = resolve(webRoot, ".env.local");
export const apnsNames = ["OPENHOME_APNS_KEY_ID", "OPENHOME_APPLE_TEAM_ID", "OPENHOME_IOS_BUNDLE_ID", "OPENHOME_APNS_PRIVATE_KEY_BASE64"];
export const digest = (value) => createHash("sha256").update(value).digest("hex");

export function readProfile(file = defaultProfile, environment = process.env) {
  return { ...(existsSync(file) ? parseEnv(readFileSync(file, "utf8")) : {}), ...environment };
}

export function validateKey(value = "") {
  const bytes = /^[a-f0-9]{64}$/i.test(value) ? Buffer.from(value, "hex") : Buffer.from(value, "base64");
  if (bytes.length !== 32) throw new Error("OPENHOME_SESSION_ENCRYPTION_KEY must contain 32 bytes; restore an existing instance's key instead of regenerating it");
  return bytes;
}

export function initialize(file = defaultProfile, environment = process.env) {
  if (existsSync(file)) {
    validateKey(parseEnv(readFileSync(file, "utf8")).OPENHOME_SESSION_ENCRYPTION_KEY);
    chmodSync(file, 0o600);
    return false;
  }
  if (existsSync(environment.OPENHOME_DATABASE_PATH || resolve(dirname(file), "data/open-home.sqlite"))) throw new Error("Existing database found; restore its original private configuration before initialization");
  const key = environment.OPENHOME_SESSION_ENCRYPTION_KEY || randomBytes(32).toString("hex");
  validateKey(key);
  const template = readFileSync(resolve(webRoot, ".env.example"), "utf8");
  writeFileSync(file, template.replace(/^OPENHOME_SESSION_ENCRYPTION_KEY=.*$/m, `OPENHOME_SESSION_ENCRYPTION_KEY=${key}`), { mode: 0o600, flag: "wx" });
  return true;
}

export async function deploymentSecrets(values, file = defaultProfile, pinRemote = false) {
  validateKey(values.OPENHOME_SESSION_ENCRYPTION_KEY);
  const apns = apnsNames.map((name) => values[name] || "");
  if (apns.some(Boolean) && !apns.every(Boolean)) throw new Error("Remote Live Activities require all four APNs values");
  const inputs = ["OPENHOME_PROVIDER_BUNDLE", "OPENHOME_PROVIDER_BUNDLE_FILE", "OPENHOME_PROVIDER_BUNDLE_URL"].filter((name) => values[name]);
  if (inputs.length !== 1) throw new Error("Provide exactly one provider bundle source: inline JSON, private file, or HTTPS URL");
  let source;
  if (values.OPENHOME_PROVIDER_BUNDLE) source = values.OPENHOME_PROVIDER_BUNDLE;
  else if (values.OPENHOME_PROVIDER_BUNDLE_FILE) source = readFileSync(resolve(dirname(file), values.OPENHOME_PROVIDER_BUNDLE_FILE), "utf8");
  else {
    const url = new URL(values.OPENHOME_PROVIDER_BUNDLE_URL);
    if (url.protocol !== "https:" || url.username || url.password) throw new Error("Provider bundle URL must be HTTPS without embedded credentials");
    if (!values.OPENHOME_PROVIDER_BUNDLE_TOKEN) throw new Error("Remote bundle source requires OPENHOME_PROVIDER_BUNDLE_TOKEN");
    if (!pinRemote && !/^[a-f0-9]{64}$/i.test(values.OPENHOME_PROVIDER_BUNDLE_SHA256 || "")) throw new Error("Pin the remote bundle with OPENHOME_PROVIDER_BUNDLE_SHA256");
    const response = await fetch(url, { headers: { authorization: `Bearer ${values.OPENHOME_PROVIDER_BUNDLE_TOKEN}` }, redirect: "error", signal: AbortSignal.timeout(15_000) });
    if (!response.ok) throw new Error(`Provider bundle service returned HTTP ${response.status}`);
    // Bound the stream before parsing or writing secrets.
    const reader = response.body?.getReader();
    if (!reader) throw new Error("Provider bundle response is empty");
    const chunks = []; let length = 0;
    try {
      for (;;) {
        const { value, done } = await reader.read(); if (done) break;
        length += value.byteLength;
        if (length > 131_072) throw new Error("Provider bundle exceeds 128 KiB");
        chunks.push(Buffer.from(value));
      }
    } finally { await reader.cancel(); }
    source = Buffer.concat(chunks).toString("utf8");
    if (values.OPENHOME_PROVIDER_BUNDLE_SHA256 && digest(source) !== values.OPENHOME_PROVIDER_BUNDLE_SHA256.toLowerCase()) throw new Error("Provider bundle digest mismatch; no changes applied");
  }
  if (Buffer.byteLength(source) > 131_072) throw new Error("Provider bundle exceeds 128 KiB");
  let bundle;
  try { bundle = JSON.parse(source); } catch { throw new Error("Provider bundle must be valid JSON"); }
  if (!isProviderBundle(bundle)) throw new Error("Provider bundle is incomplete or has an unsupported schema");
  if (pinRemote) values.OPENHOME_PROVIDER_BUNDLE_SHA256 = digest(source);
  const parts = []; let part = "";
  for (const character of JSON.stringify(bundle)) {
    if (Buffer.byteLength(part + character) > 4400) { parts.push(part); part = ""; }
    part += character;
  }
  if (part) parts.push(part);
  if (parts.length > 32) throw new Error("Provider bundle cannot fit supported secret bindings");
  const secrets = { OPENHOME_PROVIDER_BUNDLE_PART_COUNT: String(parts.length), OPENHOME_SESSION_ENCRYPTION_KEY: values.OPENHOME_SESSION_ENCRYPTION_KEY };
  parts.forEach((part, index) => { secrets[`OPENHOME_PROVIDER_BUNDLE_PART_${index}`] = part; });
  if (apns.every(Boolean)) apnsNames.forEach((name, index) => { secrets[name] = apns[index]; });
  return secrets;
}

if (process.argv[1] && realpathSync(process.argv[1]) === import.meta.filename) {
  try {
    if (!["init", "check"].includes(process.argv[2])) throw new Error("Usage: config.mjs {init|check} [private-env-file]");
    const file = resolve(process.argv[3] || defaultProfile);
    if (process.argv[2] === "check") {
      await deploymentSecrets(readProfile(file), file);
      console.log("Private configuration is complete; no deployment performed.");
    } else {
      const created = initialize(file);
      if (created) chmodSync(file, 0o600);
      const values = readProfile(file, {});
      if (values.OPENHOME_PROVIDER_BUNDLE_URL && !values.OPENHOME_PROVIDER_BUNDLE_SHA256) {
        await deploymentSecrets(values, file, true);
        const line = `OPENHOME_PROVIDER_BUNDLE_SHA256=${values.OPENHOME_PROVIDER_BUNDLE_SHA256}`;
        const source = readFileSync(file, "utf8");
        writeFileSync(file, /^OPENHOME_PROVIDER_BUNDLE_SHA256=.*$/m.test(source) ? source.replace(/^OPENHOME_PROVIDER_BUNDLE_SHA256=.*$/m, line) : `${source}\n${line}\n`, { mode: 0o600 });
        chmodSync(file, 0o600);
        console.log("Remote provider bundle pinned; future deployments require this content.");
      }
      console.log(created ? "Created private configuration and instance key. Fill the deployment target and provider bundle source." : "Existing configuration retained; instance key unchanged.");
    }
  } catch (error) { console.error(error.message); process.exitCode = 1; }
}
