# Security

Temporary delivery links are bearer capabilities scoped to selected doors,
two uses per door and a server-enforced 60–180 minute expiry in 30-minute steps
(default 90). Owners can revoke them early. Regeneration revalidates current
access and creates independent authorization without extending existing links.
Never send a link to an unintended recipient: forwarding it transfers its
remaining authority. Grant targets are encrypted at rest; raw link secrets and
provider credentials are excluded from audit events. Unknown provider outcomes
retain their reserved allowance and must not trigger automatic retries.

Never publish phone numbers, one-time codes, provider sessions, upstream endpoints, signing keys, hardware addresses, deployment credentials, full provider responses, or captured application artifacts.

Sessions are encrypted with AES-256-GCM. Phone numbers are represented by a keyed HMAC fingerprint and a display mask. Removing an account deletes its encrypted session. Resource lists are queried on demand rather than stored in the database.

The current OpenHome Web deployment leaves authentication to the deployment boundary. Put it behind an identity-aware proxy, API gateway, VPN, or equivalent access control before exposing it to the internet. Native or otherwise untrusted remote clients require revocable device credentials before release. Report vulnerabilities through a private GitHub Security Advisory.
