export type GuestDoor = {
  id: string; name: string; communityName: string | null; entrance: boolean;
  remaining: number; pending: boolean; uncertain: boolean;
};
export type GuestGrant = {
  id: string; createdAt: number; expiresAt: number; durationMinutes: number; revokedAt: number | null;
  state: string; doors: GuestDoor[];
};
export type GuestAuditEvent = { at: number; kind: string; doorName: string | null; state: string | null; completedAt: number | null; remainingBefore: number | null; remainingAfter: number | null };
