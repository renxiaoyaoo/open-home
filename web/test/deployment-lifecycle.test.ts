import assert from "node:assert/strict";
import test from "node:test";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { spawnSync } from "node:child_process";
import { deploymentSecrets, digest, initialize, readProfile } from "../../deploy/config.mjs";
import { targetFingerprint } from "../../deploy/cloudflare/prepare-config.mjs";
import { verifyTarget } from "../../deploy/cloudflare/deploy.mjs";
import { openSession, sealSession } from "../lib/session-crypto.ts";

const root = resolve(import.meta.dirname, "../..");
const temporary = () => mkdtempSync(join(tmpdir(), "openhome-deployment-test-"));
const fakeBundle = () => JSON.stringify(JSON.parse(readFileSync(join(root, "deploy/provider-bundle.example.json"), "utf8")), (_key, value) => value === "" ? "fixture" : value);
const key = "a1".repeat(32);
const target = { CLOUDFLARE_ACCOUNT_ID: "0".repeat(32), OPENHOME_CF_DATABASE_ID: "00000000-0000-0000-0000-000000000000", OPENHOME_SESSION_ENCRYPTION_KEY: key };
const version = (values = target) => ({ resources: { bindings: [
  { name: "DB", type: "d1", id: values.OPENHOME_CF_DATABASE_ID },
  { name: "OPENHOME_DEPLOYMENT_KEY_SHA256", type: "plain_text", text: digest(Buffer.from(key, "hex")) },
  { name: "OPENHOME_DEPLOYMENT_TARGET_SHA256", type: "plain_text", text: targetFingerprint(values) },
] } });

test("initialization is repeatable, restrictive and preserves encrypted state", () => {
  const directory = temporary(); const file = join(directory, ".env.local");
  try {
    assert.equal(initialize(file, {}), true);
    const first = readFileSync(file, "utf8");
    assert.equal(statSync(file).mode & 0o777, 0o600);
    const values = readProfile(file, {});
    process.env.OPENHOME_SESSION_ENCRYPTION_KEY = values.OPENHOME_SESSION_ENCRYPTION_KEY;
    const session = sealSession({ fixture: "retained" });
    assert.equal(initialize(file, {}), false);
    assert.equal(readFileSync(file, "utf8"), first);
    assert.deepEqual(openSession(session), { fixture: "retained" });
    assert.equal(readProfile(file, { OPENHOME_ACCESS_ENABLED: "1" }).OPENHOME_ACCESS_ENABLED, "1");
    writeFileSync(file, "OPENHOME_SESSION_ENCRYPTION_KEY=\n");
    assert.throws(() => initialize(file, {}), /restore an existing/);
    assert.equal(readFileSync(file, "utf8"), "OPENHOME_SESSION_ENCRYPTION_KEY=\n");
    rmSync(file); mkdirSync(join(directory, "data"));
    writeFileSync(join(directory, "data/open-home.sqlite"), "existing fixture database");
    assert.throws(() => initialize(file, {}), /Existing database/);
    assert.equal(existsSync(file), false);
  } finally { delete process.env.OPENHOME_SESSION_ENCRYPTION_KEY; rmSync(directory, { recursive: true, force: true }); }
});

test("private file input is complete, deterministic and never contains its source credentials", async () => {
  const directory = temporary(); const profile = join(directory, ".env.local");
  try {
    writeFileSync(join(directory, ".env.provider.json"), fakeBundle());
    const values = { ...target, OPENHOME_PROVIDER_BUNDLE_FILE: ".env.provider.json" };
    const first = await deploymentSecrets(values, profile);
    assert.deepEqual(await deploymentSecrets(values, profile), first);
    assert.equal(JSON.parse(first.OPENHOME_PROVIDER_BUNDLE_PART_0).schemaVersion, 1);
    assert.equal("OPENHOME_PROVIDER_BUNDLE_FILE" in first, false);
    await assert.rejects(deploymentSecrets({ ...values, OPENHOME_APNS_KEY_ID: "fixture" }, profile), /all four/);
    await assert.rejects(deploymentSecrets({ ...values, OPENHOME_PROVIDER_BUNDLE: "{}" }, profile), /exactly one/);
    await assert.rejects(deploymentSecrets({ ...target, OPENHOME_PROVIDER_BUNDLE: "{}" }), /incomplete/);
    // Native/Node runtime can consume the same private file without a bundle service.
    process.env.OPENHOME_PROVIDER_BUNDLE_FILE = join(directory, ".env.provider.json");
    const { providerBundle } = await import("../lib/provider-bundle.ts");
    assert.equal(providerBundle().device.credentials.deviceId, "fixture");
    const large = JSON.parse(fakeBundle()); large.device.client.source = "中🙂".repeat(1200);
    writeFileSync(join(directory, ".env.provider.json"), JSON.stringify(large));
    const split = await deploymentSecrets(values, profile);
    const parts = Array.from({ length: Number(split.OPENHOME_PROVIDER_BUNDLE_PART_COUNT) }, (_, i) => split[`OPENHOME_PROVIDER_BUNDLE_PART_${i}`]);
    assert.ok(parts.length > 1);
    assert.ok(parts.every((part) => Buffer.byteLength(part) <= 4400));
    assert.deepEqual(JSON.parse(parts.join("")), large);
  } finally { delete process.env.OPENHOME_PROVIDER_BUNDLE_FILE; rmSync(directory, { recursive: true, force: true }); }
});

test("remote input is pinned and bounded before any deployment", async () => {
  const fetch = globalThis.fetch;
  const source = fakeBundle();
  const values = { ...target, OPENHOME_PROVIDER_BUNDLE_URL: "https://config.example/bundle", OPENHOME_PROVIDER_BUNDLE_TOKEN: "fixture-token", OPENHOME_PROVIDER_BUNDLE_SHA256: digest(source) };
  try {
    globalThis.fetch = async () => new Response(source);
    await deploymentSecrets(values);
    await assert.rejects(deploymentSecrets({ ...values, OPENHOME_PROVIDER_BUNDLE_SHA256: "f".repeat(64) }), /digest mismatch/);
    const unpinned = { ...values, OPENHOME_PROVIDER_BUNDLE_SHA256: "" };
    await assert.rejects(deploymentSecrets(unpinned), /Pin the remote/);
    await deploymentSecrets(unpinned, undefined, true);
    assert.equal(unpinned.OPENHOME_PROVIDER_BUNDLE_SHA256, digest(source));
    globalThis.fetch = async () => new Response("x".repeat(131073));
    await assert.rejects(deploymentSecrets(values), /128 KiB/);
  } finally { globalThis.fetch = fetch; }
});

test("existing deployment rejects key, database, hostname and partial push changes", () => {
  assert.doesNotThrow(() => verifyTarget(version(), target));
  const buildOnly = { CLOUDFLARE_ACCOUNT_ID: target.CLOUDFLARE_ACCOUNT_ID, OPENHOME_CF_DATABASE_ID: target.OPENHOME_CF_DATABASE_ID };
  assert.doesNotThrow(() => verifyTarget(version(), buildOnly));
  assert.throws(() => verifyTarget(version(), { ...target, OPENHOME_SESSION_ENCRYPTION_KEY: "b2".repeat(32) }), /key differs/);
  assert.doesNotThrow(() => verifyTarget(version(), { ...target, OPENHOME_SESSION_ENCRYPTION_KEY: "b2".repeat(32) }, false, true));
  assert.throws(() => verifyTarget(version(), { ...target, OPENHOME_CF_DATABASE_ID: "different" }), /Database target/);
  assert.throws(() => verifyTarget(version(), { ...target, OPENHOME_CF_CUSTOM_DOMAIN: "changed.example" }), /target settings changed/);
  const legacy = { resources: { bindings: [{ name: "DB", id: target.OPENHOME_CF_DATABASE_ID }] } };
  assert.throws(() => verifyTarget(legacy, target), /adopt-existing/);
  assert.doesNotThrow(() => verifyTarget(legacy, target, true));
  const push = version(); push.resources.bindings.push({ name: "OPENHOME_APNS_KEY_ID", type: "secret_text", text: "" });
  assert.throws(() => verifyTarget(push, target), /APNs settings/);
});

test("deployment resumes after failure and CF Builds reuses runtime secrets without a private profile", async () => {
  const directory = temporary(); const fakeRoot = join(directory, "project"); const commands = join(directory, "commands.jsonl");
  try {
    for (const sub of ["deploy", "deploy/cloudflare", "web", "web/lib", "web/node_modules/.bin", "bin", "temp"]) mkdirSync(join(fakeRoot, sub), { recursive: true });
    for (const file of ["deploy/config.mjs", "deploy/cloudflare/deploy.mjs", "deploy/cloudflare/prepare-config.mjs", "deploy/cloudflare/wrangler.template.jsonc", "web/lib/provider-bundle.ts", "web/lib/guest-origin.ts", "web/.env.example"]) copyFileSync(join(root, file), join(fakeRoot, file));
    writeFileSync(join(fakeRoot, "web/package.json"), '{"type":"module"}');
    const script = `#!${process.execPath}\nimport fs from 'node:fs';\nconst args=process.argv.slice(2);fs.appendFileSync(process.env.FAKE_COMMANDS,JSON.stringify(args)+'\\n');
const state=process.env.FAKE_STATE;let prior=fs.existsSync(state)?JSON.parse(fs.readFileSync(state,'utf8')):null;
if(args[0]==='deployments'){if(!prior){console.error('[code: 10007]');process.exit(1)}console.log(JSON.stringify([{created_on:'2026-01-01',versions:[{version_id:'fixture',percentage:100}]}]))}
else if(args[0]==='versions') console.log(JSON.stringify(prior.version));
else if(args[0]==='d1' && args[1]==='execute') console.log(JSON.stringify([{results:[{count:process.env.FAKE_EXISTING_DATABASE?1:0}]}]));
else if(args[0]==='deploy'){
if(process.env.FAKE_FAIL){process.exit(1)}
const config=JSON.parse(fs.readFileSync(args[args.indexOf('--config')+1],'utf8'));
const i=args.indexOf('--secrets-file');const secrets=i<0?prior.secrets:JSON.parse(fs.readFileSync(args[i+1],'utf8'));
const bindings=[...Object.entries(config.vars).map(([name,text])=>({name,type:'plain_text',text})),{name:'DB',id:config.d1_databases[0].database_id},...Object.keys(secrets).map(name=>({name,type:'secret_text'}))];
fs.writeFileSync(state,JSON.stringify({version:{resources:{bindings}},secrets}));}
`;
    writeFileSync(join(fakeRoot, "web/node_modules/.bin/wrangler"), script, { mode: 0o700 });
    writeFileSync(join(fakeRoot, "bin/npm"), `#!${process.execPath}\nif(Object.keys(process.env).some(name=>name.startsWith("OPENHOME_")))process.exit(1);\n`, { mode: 0o700 });
    const profile = join(fakeRoot, "web/.env.local");
    writeFileSync(profile, Object.entries({ ...target, OPENHOME_PUBLIC_GUEST_URL: "https://visit.example", OPENHOME_PROVIDER_BUNDLE: fakeBundle() }).map(([name, value]) => `${name}='${value}'`).join("\n"));
    const env: NodeJS.ProcessEnv = { PATH: `${join(fakeRoot, "bin")}:${process.env.PATH}`, HOME: directory, TMPDIR: join(fakeRoot, "temp"), FAKE_STATE: join(directory, "state.json"), FAKE_COMMANDS: commands };
    const run = (extra = {}) => spawnSync(process.execPath, ["--experimental-strip-types", join(fakeRoot, "deploy/cloudflare/deploy.mjs")], { env: { ...env, ...extra }, encoding: "utf8" });
    assert.equal(run({ FAKE_EXISTING_DATABASE: "1" }).status, 1);
    assert.equal(existsSync(env.FAKE_STATE!), false);
    const first = run(); assert.equal(first.status, 0, first.stderr);
    const before = readFileSync(env.FAKE_STATE!, "utf8");
    assert.equal(run({ FAKE_FAIL: "1" }).status, 1);
    assert.equal(readFileSync(env.FAKE_STATE!, "utf8"), before);
    assert.equal(run().status, 0);
    rmSync(profile);
    const codeOnly = run({ CLOUDFLARE_ACCOUNT_ID: target.CLOUDFLARE_ACCOUNT_ID, OPENHOME_CF_DATABASE_ID: target.OPENHOME_CF_DATABASE_ID });
    assert.equal(codeOnly.status, 0, codeOnly.stderr);
    assert.equal(readFileSync(env.FAKE_STATE!, "utf8"), before);
    const calls = readFileSync(commands, "utf8").trim().split("\n").map((line) => JSON.parse(line) as string[]);
    assert.equal(calls.some((call) => call[0] === "secret"), false);
    assert.equal(calls.filter((call) => call[0] === "deploy").at(-1)!.includes("--secrets-file"), false);
    const logs = first.stdout + first.stderr + codeOnly.stdout + codeOnly.stderr;
    assert.equal(logs.includes(key), false);
    assert.equal(logs.includes("fixture-token"), false);
    assert.deepEqual(readdirSync(join(fakeRoot, "temp")), []);
    assert.equal(existsSync(profile), false);
  } finally { rmSync(directory, { recursive: true, force: true }); }
});

test("Node startup resolves private and database paths before standalone changes directory", () => {
  const directory = temporary();
  try {
    mkdirSync(join(directory, "scripts")); mkdirSync(join(directory, ".next/standalone"), { recursive: true });
    copyFileSync(join(root, "web/scripts/start-node.mjs"), join(directory, "scripts/start-node.mjs"));
    writeFileSync(join(directory, ".env.local"), "OPENHOME_PROVIDER_BUNDLE_FILE=./.env.provider.json\nOPENHOME_DATABASE_PATH=./data.sqlite\n");
    writeFileSync(join(directory, ".env.provider.json"), fakeBundle());
    writeFileSync(join(directory, ".next/standalone/package.json"), '{"type":"commonjs"}');
    writeFileSync(join(directory, ".next/standalone/server.js"), `const fs=require('node:fs');process.chdir(__dirname);JSON.parse(fs.readFileSync(process.env.OPENHOME_PROVIDER_BUNDLE_FILE));fs.writeFileSync(process.env.OPENHOME_DATABASE_PATH,'fixture');`);
    const result = spawnSync(process.execPath, ["scripts/start-node.mjs"], { cwd: directory, env: { PATH: process.env.PATH }, encoding: "utf8" });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(readFileSync(join(directory, "data.sqlite"), "utf8"), "fixture");
    assert.equal(existsSync(join(directory, ".next/standalone/data.sqlite")), false);
  } finally { rmSync(directory, { recursive: true, force: true }); }
});
