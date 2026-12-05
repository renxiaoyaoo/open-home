import { realpathSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { resolve } from "node:path";
import { spawnSync } from "node:child_process";
import { apnsNames, defaultProfile, deploymentSecrets, digest, readProfile, validateKey, webRoot } from "../config.mjs";
import { prepareConfiguration, publicAPIURL, targetFingerprint } from "./prepare-config.mjs";

export function verifyTarget(version, values, adopt = false, rotateKey = false) {
  const bindings = version.resources?.bindings;
  if (!Array.isArray(bindings)) throw new Error("Cannot verify deployed Worker bindings");
  if (bindings.find((b) => b.name === "DB")?.id !== values.OPENHOME_CF_DATABASE_ID) throw new Error("Database target differs from deployed instance; restore the original configuration");
  const fingerprint = bindings.find((b) => b.name === "OPENHOME_DEPLOYMENT_KEY_SHA256")?.text;
  const expected = values.OPENHOME_SESSION_ENCRYPTION_KEY ? digest(validateKey(values.OPENHOME_SESSION_ENCRYPTION_KEY)) : fingerprint;
  if (fingerprint ? !/^[a-f0-9]{64}$/.test(fingerprint) || (fingerprint !== expected && !rotateKey) : !adopt || !values.OPENHOME_SESSION_ENCRYPTION_KEY) throw new Error(fingerprint ? "Instance key differs from deployed instance" : "Existing Worker has no key fingerprint. Verify its original key, then use --adopt-existing once");
  const remoteTarget = bindings.find((b) => b.name === "OPENHOME_DEPLOYMENT_TARGET_SHA256")?.text;
  if (remoteTarget ? remoteTarget !== targetFingerprint(values) : !adopt) throw new Error("Deployment target settings changed; restore the instance configuration");
  const remoteAPI = bindings.find((b) => b.name === "OPENHOME_PUBLIC_API_URL")?.text || "";
  const localAPI = publicAPIURL(values);
  if (remoteAPI.replace(/\/$/, "") !== localAPI.replace(/\/$/, "")) throw new Error("Native API address differs from deployed instance; address migration must be planned separately");
  const remotePush = apnsNames.filter((name) => bindings.some((b) => b.name === name));
  if (values.OPENHOME_SESSION_ENCRYPTION_KEY && remotePush.length && !apnsNames.every((name) => values[name])) throw new Error("Existing APNs settings must be restored as a complete group");
}

export async function deploy(file = defaultProfile, { dryRun = false, adopt = false, rotateKey = false } = {}) {
  const values = readProfile(file);
  if (rotateKey && (adopt || !values.OPENHOME_SESSION_ENCRYPTION_KEY)) throw new Error("Key rotation requires a complete private profile for an already verified instance");
  const updatingSecrets = ["OPENHOME_SESSION_ENCRYPTION_KEY", "OPENHOME_PROVIDER_BUNDLE", "OPENHOME_PROVIDER_BUNDLE_FILE", "OPENHOME_PROVIDER_BUNDLE_URL"].some((name) => values[name]);
  const secrets = updatingSecrets ? await deploymentSecrets(values, file) : undefined;
  prepareConfiguration(values);
  const env = { ...values, CI: "true", WRANGLER_SEND_METRICS: "false", CLOUDFLARE_LOAD_DEV_VARS_FROM_DOT_ENV: "false", NODE_USE_ENV_PROXY: values.NODE_USE_ENV_PROXY || "1" };
  const buildEnv = Object.fromEntries(Object.entries(env).filter(([name]) => !name.startsWith("OPENHOME_")));
  const wrangler = resolve(webRoot, "node_modules/.bin/wrangler");
  const config = resolve(webRoot, "wrangler.production.jsonc");
  const run = (command, args, capture = false) => {
    const result = spawnSync(command, args, { cwd: webRoot, env: command === wrangler ? env : buildEnv, encoding: "utf8", stdio: capture ? ["ignore", "pipe", "pipe"] : "inherit" });
    if (result.error || result.status !== 0) throw new Error(`Deployment stopped: ${command === wrangler ? "Wrangler" : command} ${args[0]} failed; no automatic retry`);
    return result.stdout;
  };
  if (!dryRun) {
    // Read-only discovery; only an explicit platform "Worker not found" is a new instance.
    const result = spawnSync(wrangler, ["deployments", "list", "--json", "--config", config], { cwd: webRoot, env, encoding: "utf8" });
    if (result.error) throw new Error("Cannot inspect deployment target");
    if (result.status !== 0) {
      if (!/\[code: 10007\]/.test(result.stderr || "")) throw new Error("Cannot inspect deployment target; check platform credentials and permissions");
      if (!secrets) throw new Error("New Worker requires an initialized private profile and provider bundle");
      if (!adopt) {
        const result = JSON.parse(run(wrangler, ["d1", "execute", values.OPENHOME_CF_DATABASE_NAME || "open-home", "--remote", "--config", config, "--command", "SELECT COUNT(*) AS count FROM sqlite_master WHERE type='table' AND name NOT GLOB 'sqlite_*' AND name NOT GLOB '_cf_*'", "--json"], true));
        if (result[0]?.results?.[0]?.count !== 0) throw new Error("New Worker points at an existing database; restore the original target or explicitly adopt the recovered instance");
      }
    } else {
      const deployments = JSON.parse(result.stdout);
      if (!Array.isArray(deployments)) throw new Error("Unexpected deployment metadata");
      const latest = deployments.toSorted((a, b) => a.created_on.localeCompare(b.created_on)).at(-1);
      if (!latest) throw new Error("Worker exists without an active deployment; inspect it before initializing");
      if (latest.versions.length !== 1 || latest.versions[0].percentage !== 100) throw new Error("Gradual deployment is active; finish it before deploying");
      const version = JSON.parse(run(wrangler, ["versions", "view", latest.versions[0].version_id, "--json", "--config", config], true));
      // Code-only Builds retain the separately managed visitor origin.
      if (values.OPENHOME_PUBLIC_GUEST_URL === undefined) {
        values.OPENHOME_PUBLIC_GUEST_URL = version.resources?.bindings?.find((binding) => binding.name === "OPENHOME_PUBLIC_GUEST_URL")?.text || "";
        prepareConfiguration(values);
      }
      verifyTarget(version, values, adopt, rotateKey);
      if (!secrets) {
        const names = version.resources.bindings.map((binding) => binding.name);
        if (!["OPENHOME_SESSION_ENCRYPTION_KEY", "OPENHOME_PROVIDER_BUNDLE_PART_COUNT", "OPENHOME_PROVIDER_BUNDLE_PART_0"].every((name) => names.includes(name))) throw new Error("Existing Worker is missing runtime secrets; restore its private profile");
        values.OPENHOME_DEPLOYMENT_KEY_SHA256 = version.resources.bindings.find((binding) => binding.name === "OPENHOME_DEPLOYMENT_KEY_SHA256").text;
        prepareConfiguration(values);
      }
    }
  }
  for (const script of ["test", "lint", "build"]) run("npm", ["run", script]);
  const directory = mkdtempSync(resolve(tmpdir(), "openhome-deploy-"));
  try {
    const secretFile = resolve(directory, "secrets.json");
    if (secrets) writeFileSync(secretFile, JSON.stringify(secrets), { mode: 0o600 });
    if (!dryRun) run(wrangler, ["d1", "migrations", "apply", values.OPENHOME_CF_DATABASE_NAME || "open-home", "--remote", "--config", config]);
    run(wrangler, ["deploy", "--config", config, ...(secrets ? ["--secrets-file", secretFile] : []), ...(dryRun ? ["--dry-run"] : [])]);
    if (!dryRun) {
      const deployments = JSON.parse(run(wrangler, ["deployments", "list", "--json", "--config", config], true));
      const latest = deployments.toSorted((a, b) => a.created_on.localeCompare(b.created_on)).at(-1);
      if (!latest || latest.versions.length !== 1 || latest.versions[0].percentage !== 100) throw new Error("Could not confirm completed deployment");
      verifyTarget(JSON.parse(run(wrangler, ["versions", "view", latest.versions[0].version_id, "--json", "--config", config], true)), values);
      console.log("Deployment target and instance fingerprint confirmed.");
    }
  } finally { rmSync(directory, { recursive: true, force: true }); }
}

if (process.argv[1] && realpathSync(process.argv[1]) === import.meta.filename) {
  const args = process.argv.slice(2);
  if (args.some((arg) => arg.startsWith("--") && !["--dry-run", "--adopt-existing", "--rotate-key"].includes(arg))) {
    console.error("Unknown deployment option"); process.exitCode = 1;
  } else {
    try { await deploy(resolve(args.find((arg) => !arg.startsWith("--")) || defaultProfile), { dryRun: args.includes("--dry-run"), adopt: args.includes("--adopt-existing"), rotateKey: args.includes("--rotate-key") }); }
    catch (error) { console.error(error.message); process.exitCode = 1; }
  }
}
