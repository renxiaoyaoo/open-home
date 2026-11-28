import { openGuestDoors } from "@/lib/guest-access";
import { guestBody, guestError, guestJSON, guestToken } from "@/lib/guest-http";

export async function POST(request: Request) {
  try { return guestJSON(await openGuestDoors(guestToken(request), await guestBody(request), request.headers.get("idempotency-key") ?? "")); }
  catch (error) { return guestError(error); }
}
