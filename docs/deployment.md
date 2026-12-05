# Deployment

OpenHome supports Node.js/SQLite, Docker and Cloudflare Workers/D1. The same
provider bundle and instance key work across hosts; a database migration between
platforms is a separate operation. Provider values are supplied privately by the
deployer. The public repository contains only a neutral template and contract.

## First installation

From `web/`, install the locked dependencies and initialize private configuration:

```sh
npm ci
npm run deployment:init
```

This creates `web/.env.local` with a cryptographically random 32-byte instance
key and mode `0600`. Repeating initialization retains the file byte for byte.
An existing file with a missing/invalid key, or an existing local database without
its profile, stops initialization: restore the original configuration instead.
A supplied `OPENHOME_SESSION_ENCRYPTION_KEY` is retained when creating a profile.
Normal builds and deployments never generate keys.

Fill the target settings and choose one private bundle input in `.env.local`:

- `OPENHOME_PROVIDER_BUNDLE_FILE`: recommended; use a private JSON file such as
  `.env.provider.json`. Cloudflare resolves this relative to the profile; Node
  resolves it relative to the startup working directory and loads it once per
  process. Restart the server after changing its private configuration.
- `OPENHOME_PROVIDER_BUNDLE`: JSON supplied through the private environment.
- `OPENHOME_PROVIDER_BUNDLE_URL` and `OPENHOME_PROVIDER_BUNDLE_TOKEN`: optional
  HTTPS configuration service for Cloudflare installation/update only. Run
  `npm run deployment:init` again after filling these fields; it validates and
  pins the initial response as `OPENHOME_PROVIDER_BUNDLE_SHA256`. Ordinary
  deployment rejects changed content. To intentionally update it, clear the
  digest and repeat initialization with the intended authorized source.

Use [`deploy/provider-bundle.example.json`](../deploy/provider-bundle.example.json)
for the neutral core template and [`ProviderBundle`](../web/lib/provider-bundle.ts)
for the complete contract, including optional modules. Blank template fields are
intentionally unusable. Obtain protocol and client materials from an authorized
compatible source; they cannot be generated randomly. Neither an operator's
private repository nor a hosted bundle service is required. Do not commit actual
values, upstream branding, private bundle JSON, endpoints or tokens.

Validate private inputs without changing any platform state:

```sh
npm run deployment:check
```

A different profile path may follow either `deployment:init` or
`deployment:check` after `--`. Environment variables override file values.
Keep an encrypted backup of the profile and bundle separately from runtime
secrets. An encrypted backup also requires a separately recoverable decryption
identity. No particular private backup tool is required by OpenHome.

## Parameter sources

| Parameter | Source and lifecycle |
| --- | --- |
| `OPENHOME_SESSION_ENCRYPTION_KEY` | Generated once by initialization; preserve for the life of the instance. |
| `OPENHOME_PROVIDER_BUNDLE_FILE` or inline JSON | Private authorized compatibility configuration; no real values in public source. |
| Bundle URL, token and SHA-256 | Optional private distribution service; token is issued by that service, digest is pinned by initialization. |
| `OPENHOME_DATABASE_PATH` | Node only; default `./data/open-home.sqlite`. Preserve its directory. |
| `CLOUDFLARE_ACCOUNT_ID` | Account selected by the operator; available from Cloudflare. |
| `OPENHOME_CF_DATABASE_ID` | Returned when creating the instance's D1 database. Reuse this identifier. |
| `OPENHOME_CF_WORKER_NAME`, `OPENHOME_CF_DATABASE_NAME` | Deployment resource names; both default to `open-home`. Choose distinct names for independent instances. |
| `OPENHOME_CF_CUSTOM_DOMAIN`, `OPENHOME_CF_API_DOMAIN` | Optional Web/API hostnames managed by the operator. |
| `OPENHOME_PUBLIC_API_URL` | Explicit non-interactive `/api/v1` URL; Cloudflare can derive it from the API hostname. |
| `OPENHOME_PUBLIC_GUEST_URL` | Optional separate HTTPS origin for visitor links. Its root serves the visitor page without a redirect; owner/client APIs are blocked on this origin. |
| `OPENHOME_ACCESS_ENABLED` | Defaults to `0`; set to `1` after configuring the application's access boundary. It is not authentication. |
| `OPENHOME_BROWSER_IDENTITY_HEADER` | Trusted Web identity proxy header; defaults to `cf-access-jwt-assertion`. Never trust a header from arbitrary public callers. |
| APNs values | Optional complete group: key ID, Apple Team, app Bundle ID and base64-encoded `.p8` private key. Obtain from the operator's developer account. |

The API origin accepts revocable device bearer tokens; the protected Web origin
uses its trusted identity proxy. Keep these origins separate when browser login
is interactive. Hostname/access-boundary changes require an intentional migration.
Apple signing belongs to the native build, not the server deployment. See the
[iOS guide](../ios/README.md).

## Node.js and Docker

Node requires version 22.13 or newer. After configuring the private bundle and
access boundary, run from `web/`:

```sh
npm test
npm run lint
npm run build:node
npm run start:node
```

The server reads `.env.local` or its process environment. Persist the database
directory and terminate TLS at the deployment's reverse proxy. The Node start
command resolves private-file/database paths before the standalone server changes
its working directory. A remote bundle
service is not queried during ordinary server or device requests.

For Docker, use `deploy/docker/compose.example.yaml` or the existing Dockerfile.
The build context excludes private environment files and databases. Supply
runtime configuration through environment/secrets and retain the data volume.
When using a bundle file, mount it read-only and set its container path in
`OPENHOME_PROVIDER_BUNDLE_FILE`; do not bake it into the image. Independent
instances use independent volumes and keys. Recreating a container reuses its
existing configuration and data.

## Cloudflare: first deployment and local/CI commands

Create/select the D1 database and fill the account, database and address fields.
Authenticate Wrangler through the platform-provided credential, a scoped API
token or an existing operator login. Never put its value in Git or command args.
The deployment credential needs Worker/version read and deployment access, D1
migration access and route access when custom domains are configured.

```sh
npm run cf:deploy -- --dry-run
npm run cf:deploy
```

The command validates inputs, builds/tests, applies unapplied D1 migrations and
uploads code plus secrets in one deployment. Private deployment files are
protected temporary files and removed on success or failure. No per-secret
intermediate deployment is made. `web/wrangler.production.jsonc` is generated
and ignored. `--dry-run` packages only; it does not inspect or modify remote
resources, run remote migrations or prove live resource permissions.

The deployed Worker retains non-secret key/target fingerprints. Later deployments
check them before migrations or publication, then read deployment metadata back.
Wrong keys, databases, hostnames or access settings stop deployment. Authentication
failures never mean "create a new instance". For an older Worker without these
fingerprints, verify and supply its original private profile, then run
`npm run cf:deploy -- --adopt-existing` once. This explicit adoption cannot prove
an old write-only secret matches; the operator must restore the known original.
Subsequent deployments verify it automatically.

## Cloudflare GitHub automatic builds

Keep the existing GitHub connection and production branch. Configure Workers
Builds once:

- Root directory: `web`.
- Build command: empty (the deploy command already runs the checks/build).
- Deploy command: `npm run cf:deploy`.
- Build variables: target account, database identifier/name, Worker name and the
  same address/access settings used at first deployment.

For normal code updates, omit the instance key and all bundle/APNs secrets from
Build variables. The deployer reads the existing Worker metadata, verifies the
target and preserves runtime secrets. New or incomplete Workers stop instead of
inventing a key. A new Worker targeting a populated database also stops;
recovery of a deleted Worker requires the original private profile and explicit
`--adopt-existing`. To deliberately update private compatibility configuration,
supply the complete private profile through an authorized deployment environment.
Build variables and runtime Secrets are different scopes; changing one does not
implicitly populate the other. Branch previews must use a separately initialized
instance and database, not the production target.

A dedicated visitor origin is also retained from the existing Worker settings
when omitted from Build variables. Keep it in the encrypted deployment backup.
Adding or changing its hostname changes the deployment target fingerprint and
requires an intentional domain migration before ordinary automatic builds resume.
On Node/Docker, point the visitor hostname at the same server and provide the
same runtime variable; the application rewrites its root internally.

Other CI systems can run the same `npm run cf:deploy` command with a scoped
platform credential. No second GitHub Actions workflow or permanent helper
service is required.

## Recovery, rotation and repeated execution

Restore the database, its original profile and provider configuration, then use
the normal deployment command. Repeated deployment may produce new platform
version records; it must retain the instance key, resource bindings, encrypted
sessions and existing business data. Pin the source commit and package lockfile;
a remote bundle is additionally pinned by content digest.

The explicit key-rotation utility remains separate:
`node deploy/cloudflare/rotate-session-key.mjs <private-env-file> --yes`.
It changes the private profile and invalidates encrypted sessions/resource
handles. Ordinary deployment rejects the changed key. Publish the intended new key with `npm run cf:deploy -- <private-env-file>
--rotate-key`. The target settings must still match; this flag only permits the
explicit key change. Do not use rotation to repair missing configuration.
Back up the old profile and database before such a migration.

D1 migrations and Worker publication are not one transaction. A failed build
performs no migration; a publication failure after migration may leave the schema
advanced. Keep migrations compatible with the prior application and rerun the
same deployment inputs. Code rollback does not roll back the database.

Cloudflare refreshes registered Live Activities once per minute. On Node, run
`npm run live-activities:refresh` from a scheduler with the existing API URL and
instance key. APNs values stay on the runtime. Unchanged state is not sent again,
and a terminal dryer state ends its registered activity. Paid signing/delivery
requires separate verification.
