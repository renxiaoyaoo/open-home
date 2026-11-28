import { readGuestGrant } from "@/lib/guest-access";
import { guestError, guestJSON, guestToken } from "@/lib/guest-http";

export async function GET(request: Request) {
  try { return guestJSON(await readGuestGrant(guestToken(request))); }
  catch (error) { return guestError(error); }
}
