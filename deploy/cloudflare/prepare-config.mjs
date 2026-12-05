import { realpathSync, readFileSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, resolve } from "node:path";
import { digest, readProfile, validateKey } from "../config.mjs";
import { publicGuestURL } from "../../web/lib/guest-origin.ts";

const root = dirname(fileURLToPath(import.meta.url));
const hostnamePattern = /^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/i;

export function cloudflareRoutes(environment = process.env) {
  const guestURL = publicGuestURL(environment);
  const domains = [environment.OPENHOME_CF_CUSTOM_DOMAIN, environment.OPENHOME_CF_API_DOMAIN, guestURL ? new URL(guestURL).hostname : ""].filter(Boolean);
  for (const domain of domains) {
    if (!hostnamePattern.test(domain)) throw new Error("Cloudflare custom domains must be hostnames");
  }
  if (new Set(domains.map((domain) => domain.toLowerCase())).size !== domains.length) throw new Error("Web, API and guest domains must be different");
  return domains.map((pattern) => ({ pattern, custom_domain: true }));
}

export function publicAPIURL(environment = process.env) {
  const explicit = environment.OPENHOME_PUBLIC_API_URL;
  const value = explicit || (environment.OPENHOME_CF_API_DOMAIN ? `https://${environment.OPENHOME_CF_API_DOMAIN}/api/v1` : "");
  if (!value) return "";
  const url = new URL(value);
  if (url.protocol !== "https:" || url.username || url.password || url.search || url.hash) {
    throw new Error("OpenHome public API URL must be an HTTPS URL without credentials, query, or fragment");
  }
  url.pathname = `${url.pathname.replace(/\/$/, "") || ""}/`;
  return url.toString().replace(/\/$/, "");
}

export function targetFingerprint(environment) {
  return digest(JSON.stringify({
    account: environment.CLOUDFLARE_ACCOUNT_ID,
    worker: environment.OPENHOME_CF_WORKER_NAME || "open-home",
    database: environment.OPENHOME_CF_DATABASE_ID,
    databaseName: environment.OPENHOME_CF_DATABASE_NAME || "open-home",
    routes: cloudflareRoutes(environment).map((route) => route.pattern.toLowerCase()).sort(),
    api: publicAPIURL(environment),
    access: environment.OPENHOME_ACCESS_ENABLED === "1",
    identityHeader: environment.OPENHOME_BROWSER_IDENTITY_HEADER || "cf-access-jwt-assertion",
  }));
}

export function prepareConfiguration(environment = process.env) {
  const databaseId = environment.OPENHOME_CF_DATABASE_ID;
  const databaseName = environment.OPENHOME_CF_DATABASE_NAME || "open-home";
  const apiEnabled = environment.OPENHOME_ACCESS_ENABLED === "1" ? "1" : "0";
  if (!/^[a-f0-9]{32}$/i.test(environment.CLOUDFLARE_ACCOUNT_ID || "")) throw new Error("Set CLOUDFLARE_ACCOUNT_ID to select the deployment account");
  if (!/^[a-f0-9-]{36}$/i.test(databaseId || "")) throw new Error("Set OPENHOME_CF_DATABASE_ID from the target D1 database");
  if (!/^[a-z0-9][a-z0-9-]{0,62}$/.test(environment.OPENHOME_CF_WORKER_NAME || "open-home")) throw new Error("Invalid Worker name");
  if (!/^[a-zA-Z0-9_-]+$/.test(databaseName)) throw new Error("Invalid database name");
  const fingerprint = environment.OPENHOME_SESSION_ENCRYPTION_KEY ? digest(validateKey(environment.OPENHOME_SESSION_ENCRYPTION_KEY)) : environment.OPENHOME_DEPLOYMENT_KEY_SHA256 || "";
  const routes = cloudflareRoutes(environment);
  const apiURL = publicAPIURL(environment);
  if (apiEnabled === "1" && !apiURL) throw new Error("Set the public native API URL when API access is enabled");
  const routeConfiguration = routes.length ? `"routes": ${JSON.stringify(routes)},` : "";
  const template = readFileSync(resolve(root, "wrangler.template.jsonc"), "utf8");
  writeFileSync(
    resolve(root, "../../web/wrangler.production.jsonc"),
    template
      .replace("__ACCOUNT_ID__", environment.CLOUDFLARE_ACCOUNT_ID)
      .replace("__WORKER_NAME__", environment.OPENHOME_CF_WORKER_NAME || "open-home")
      .replace("__KEY_SHA256__", fingerprint)
      .replace("__TARGET_SHA256__", targetFingerprint(environment))
      .replace("__IDENTITY_HEADER__", JSON.stringify(environment.OPENHOME_BROWSER_IDENTITY_HEADER || "cf-access-jwt-assertion"))
      .replace("__DATABASE_ID__", databaseId)
      .replace("__DATABASE_NAME__", databaseName)
      .replace("__API_ENABLED__", apiEnabled)
      .replace("__PUBLIC_API_URL__", JSON.stringify(apiURL))
      .replace("__PUBLIC_GUEST_URL__", JSON.stringify(publicGuestURL(environment)))
      .replace("__WORKERS_DEV__", JSON.stringify(Boolean(apiURL && new URL(apiURL).hostname.endsWith(".workers.dev"))))
      .replace("__ROUTES__", routeConfiguration),
  );
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) prepareConfiguration(readProfile());
