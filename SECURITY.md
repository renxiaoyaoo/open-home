# Security

Temporary gate links are bearer capabilities scoped to selected doors,
1–5 owner-configured uses per door (default 2) and a server-enforced
60–180 minute expiry in 30-minute steps
(default 90). Owners can revoke them early. Regeneration revalidates current
access and creates independent authorization without extending existing links.
Never send a link to an unintended recipient: forwarding it transfers its
remaining authority. The visitor preserves the URL fragment for reload;
it never writes the secret to browser storage, query parameters or cookies. Grant targets and recoverable link secrets
are encrypted at rest; lookup uses
a keyed hash. Only an authenticated owner can copy a still-active link again.
Owner lists, visitor responses and audit events exclude raw link secrets and
provider credentials. Visitor responses also omit expiry, quotas, community
metadata and aggregated door identities. Only formally classified entrance
doors can be grouped; building/unit doors always remain separate. Unknown provider outcomes
retain their reserved allowance and must not trigger automatic retries.

Never publish phone numbers, one-time codes, provider sessions, upstream endpoints, signing keys, hardware addresses, deployment credentials, full provider responses, or captured application artifacts.

Sessions are encrypted with AES-256-GCM. Phone numbers are represented by a keyed HMAC fingerprint and a display mask. Removing an account deletes its encrypted session. Resource lists are queried on demand rather than stored in the database.

The current OpenHome Web deployment leaves authentication to the deployment boundary. Put it behind an identity-aware proxy, API gateway, VPN, or equivalent access control before exposing it to the internet. Native or otherwise untrusted remote clients require revocable device credentials before release. Report vulnerabilities through a private GitHub Security Advisory.
