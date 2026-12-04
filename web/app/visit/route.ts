import { randomUUID } from "node:crypto";
import { guestPage } from "@/lib/guest-page";
import { guestHeaders } from "@/lib/guest-http";

export async function GET() {
  const nonce = randomUUID().replaceAll("-", "");
  return new Response(guestPage(nonce), { headers: {
    ...guestHeaders,
    "Content-Type": "text/html; charset=utf-8",
    "Content-Security-Policy": `default-src 'none'; script-src 'nonce-${nonce}'; style-src 'nonce-${nonce}'; connect-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'`,
    "X-Robots-Tag": "noindex, nofollow, noarchive",
    "Permissions-Policy": "camera=(), microphone=(), geolocation=()",
  } });
}
