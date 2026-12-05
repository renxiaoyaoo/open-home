import { existsSync } from "node:fs";
import { resolve } from "node:path";

// Resolve private files and durable data before the standalone server changes cwd.
const profile = resolve(".env.local");
if (existsSync(profile)) process.loadEnvFile(profile);
process.env.OPENHOME_DATABASE_PATH = resolve(process.env.OPENHOME_DATABASE_PATH || "data/open-home.sqlite");
if (process.env.OPENHOME_PROVIDER_BUNDLE_FILE) process.env.OPENHOME_PROVIDER_BUNDLE_FILE = resolve(process.env.OPENHOME_PROVIDER_BUNDLE_FILE);
await import("../.next/standalone/server.js");
