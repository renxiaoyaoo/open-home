import { assertClientAccess } from "@/lib/central";
import { configuredPublicAPIURL } from "@/lib/client-auth";
import { createGuestGrant, listGuestGrants } from "@/lib/guest-access";
import { guestBody, guestError, guestJSON } from "@/lib/guest-http";

export async function GET(request: Request) {
  try { await assertClientAccess(request); return guestJSON(await listGuestGrants()); }
  catch (error) { return guestError(error); }
}
export async function POST(request: Request) {
  try { await assertClientAccess(request); return guestJSON(await createGuestGrant(await guestBody(request), configuredPublicAPIURL(request.url))); }
  catch (error) { return guestError(error); }
}
