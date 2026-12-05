// Kept separate so Node bootstrap and migration parity tests use the same contract.
export const GUEST_SCHEMA = `
CREATE TABLE IF NOT EXISTS guest_grants (
  id TEXT PRIMARY KEY NOT NULL,
  token_hash TEXT NOT NULL UNIQUE,
  encrypted_doors TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  revoked_at INTEGER,
  encrypted_token TEXT
);
CREATE TABLE IF NOT EXISTS guest_attempts (
  id TEXT PRIMARY KEY NOT NULL,
  grant_id TEXT NOT NULL REFERENCES guest_grants(id),
  door_id TEXT NOT NULL,
  request_key TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('pending','success','failed','unknown','denied')),
  created_at INTEGER NOT NULL,
  completed_at INTEGER,
  UNIQUE(grant_id, door_id, request_key)
);
CREATE INDEX IF NOT EXISTS guest_attempts_allowance ON guest_attempts(grant_id, door_id, state);
`;
