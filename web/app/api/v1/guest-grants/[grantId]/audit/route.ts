import { assertClientAccess } from "@/lib/central";
import { guestAudit } from "@/lib/guest-access";
import { guestError, guestJSON } from "@/lib/guest-http";

export async function GET(request: Request, context: { params: Promise<{ grantId: string }> }) {
  try { await assertClientAccess(request); return guestJSON(await guestAudit((await context.params).grantId)); }
  catch (error) { return guestError(error); }
}
