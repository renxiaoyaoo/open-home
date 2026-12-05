import { NextResponse } from "next/server";
import { GuestAccessError } from "./guest-access.ts";
import { jsonError } from "./http.ts";

export const guestHeaders = { "Cache-Control": "no-store", "Referrer-Policy": "no-referrer", "X-Content-Type-Options": "nosniff" };
export function guestJSON(data: unknown) { return NextResponse.json({ ok: true, data }, { headers: guestHeaders }); }
export function guestError(error: unknown) {
  if (error instanceof GuestAccessError) return NextResponse.json({ ok: false, message: error.message }, { status: error.status, headers: guestHeaders });
  const response = jsonError(error);
  for (const [key, value] of Object.entries(guestHeaders)) response.headers.set(key, value);
  return response;
}
export function guestToken(request: Request) { return request.headers.get("authorization")?.replace(/^Bearer\s+/i, "") ?? ""; }
export async function guestBody(request: Request) {
  if (Number(request.headers.get("content-length")) > 16_384) throw new GuestAccessError("请求过大", 413);
  const reader = request.body?.getReader();
  if (!reader) throw new GuestAccessError("请求格式无效");
  const chunks: Uint8Array[] = []; let length = 0;
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      length += value.byteLength;
      if (length > 16_384) { await reader.cancel(); throw new GuestAccessError("请求过大", 413); }
      chunks.push(value);
    }
  } finally { reader.releaseLock(); }
  const text = Buffer.concat(chunks).toString("utf8");
  try { return JSON.parse(text); } catch { throw new GuestAccessError("请求格式无效"); }
}
