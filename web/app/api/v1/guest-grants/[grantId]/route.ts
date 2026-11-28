import { assertClientAccess } from "@/lib/central";
import { revokeGuestGrant } from "@/lib/guest-access";
import { guestError, guestJSON } from "@/lib/guest-http";

export async function DELETE(request: Request, context: { params: Promise<{ grantId: string }> }) {
  try { await assertClientAccess(request); return guestJSON(await revokeGuestGrant((await context.params).grantId)); }
  catch (error) { return guestError(error); }
}
