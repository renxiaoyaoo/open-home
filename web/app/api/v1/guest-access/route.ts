import { guestVisit } from "@/lib/guest-visit";
import { readGuestGrant } from "@/lib/guest-access";
import { guestError, guestJSON, guestToken } from "@/lib/guest-http";

export async function GET(request: Request) {
  try { return guestJSON(guestVisit(await readGuestGrant(guestToken(request)))); }
  catch (error) { return guestError(error); }
}
