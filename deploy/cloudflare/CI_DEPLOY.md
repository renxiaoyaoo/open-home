# CI deploy to Cloudflare (production)

This document describes how `main` is built and deployed by GitHub Actions.
It lists only variable and secret *names*. No value — no domain, account
identifier, endpoint, token, or key — belongs in this repository, in any log,
or in any chat record. Values are entered by Ren (or the credential owner)
into the GitHub `production` Environment.

## What runs when

| Trigger | Workflow | Jobs |
| --- | --- | --- |
| Pull request, any push | `ci` | `web`: `npm ci`, test, lint, `build:node`, Cloudflare build |
| Push to `main` | `ci` | `web`, then `deploy` (only after `web` passes) |
| Manual `workflow_dispatch` | `rollback` | `rollback`: redeploy a verified historical SHA |

The `deploy` job runs only on pushes to `main`. Pull requests — including
fork PRs — never reach it and never receive production secrets. If any check
fails, the deploy job is skipped automatically.

## Approval and concurrency

- Both `deploy` and `rollback` use the `production` Environment, whose
  required reviewer is `renxiaoyaoo`. Every production deploy or rollback
  waits for that approval in GitHub Actions before it starts; merging to
  `main` alone does not deploy unattended.
- Both jobs share the `production-deploy` concurrency group with
  `cancel-in-progress: false`, so production deploys never run in parallel.
- The workflow default permission is `contents: read`. No job requests more.

## How deploy works

The `deploy` job calls the repository deploy entry, `deploy/cloudflare/deploy.sh`,
which runs in order: `prepare-config` → test → lint → build → D1 migrations →
`sync-secrets` → `wrangler deploy`. Any step failing exits non-zero and stops
the deploy; the generated `wrangler.production.jsonc` is gitignored and never
enters the repository.

## Production Environment variables

Set these as Environment variables (configuration, not secrets). Values are
not recorded here.

| Name | Meaning |
| --- | --- |
| `OPENHOME_CF_DATABASE_ID` | Required. D1 database id for the production database. |
| `OPENHOME_CF_DATABASE_NAME` | D1 database name. Defaults to `open-home` when unset. |
| `OPENHOME_ACCESS_ENABLED` | `1` enables the access API, anything else disables it. Set it explicitly to match the live site. |
| `OPENHOME_CF_CUSTOM_DOMAIN` | Custom domain for the web Worker (optional; must be a hostname). |
| `OPENHOME_CF_API_DOMAIN` | Custom domain for the API Worker (optional; must differ from the web domain). |
| `OPENHOME_PUBLIC_API_URL` | Explicit public API URL, or derived from the API domain when unset. Must be HTTPS. |

## Production Environment secrets

Set these as Environment secrets. Values are entered only by Ren or the
credential owner, and are never printed to logs.

| Name | Purpose |
| --- | --- |
| `CLOUDFLARE_API_TOKEN` | New CI-only token (see below). |
| `CLOUDFLARE_ACCOUNT_ID` | Account identifier matching that token. |
| `OPENHOME_PROVIDER_BUNDLE_URL` | HTTPS URL of the provider bundle service. |
| `OPENHOME_PROVIDER_BUNDLE_TOKEN` | Bearer token for the provider bundle service. |
| `OPENHOME_SESSION_ENCRYPTION_KEY` | Session encryption key. Preserve across releases. |
| `OPENHOME_APNS_KEY_ID` | APNs key id (ActivityKit group; all four or none). |
| `OPENHOME_APPLE_TEAM_ID` | Apple Team id (ActivityKit group). |
| `OPENHOME_IOS_BUNDLE_ID` | iOS bundle id (ActivityKit group). |
| `OPENHOME_APNS_PRIVATE_KEY_BASE64` | APNs private key, base64 (ActivityKit group). |

The ActivityKit values are only required when ActivityKit remote updates are
enabled; if any one of the four is set, all four must be set.

## Cloudflare API token

- Create a new token in the Cloudflare dashboard. Do not reuse the token on
  the Pi, and never use the Global API Key.
- Start from the "Edit Cloudflare Workers" template (Workers Scripts: Edit,
  Workers Routes: Edit) and add Account D1: Edit — the template alone does not
  include it, and `wrangler d1 migrations apply --remote` fails without it.
- Scope the token to the target Cloudflare account and the target Worker, D1
  database, and custom-domain zones only. Re-check the exact scope names
  against the current Wrangler documentation when creating the token.
- The token cannot be created from an existing API token (the account lacks
  API Tokens Write on that path); create it in the dashboard and paste the
  value into the `production` Environment secret.

## Failure visibility

GitHub Actions is the source of truth. A failed step keeps its non-zero exit
code, the job is marked failed, and GitHub sends its native failure
notification. The job summary names the failed stage and the commit; it never
contains a secret value. No external notification service is used.

## Rollback

Run the `rollback` workflow manually with a verified historical commit SHA
(40-character hex). It checks out that SHA and redeploys through the same
deploy entry, under the same `production` Environment protection and
concurrency lock.

D1 migrations are forward-only: this workflow never reverses a migration. A
rollback redeploys old code against the current database schema, so confirm
before approving that the chosen SHA is compatible with the schema already
applied. If a migration has already run and the Worker deploy failed, prefer
re-publishing a compatible version or adding a forward migration; never
attempt a speculative reverse migration.

## Before the first automatic deploy

1. Enter every variable and secret above into the `production` Environment.
2. Confirm the target account, Worker, D1 database, and domains match the
   values entered (they live only in the Environment, never in the repo).
3. Confirm the `production` Environment branch policy allows deploys from
   `main`.
4. Confirm the pending D1 migrations are forward- and backward-compatible
   with the code being deployed, and that a recoverable backup exists before
   the first automatic migration.
5. After the first merge to `main`, watch the Actions run: checks, approval,
   deploy, and a live smoke check.
