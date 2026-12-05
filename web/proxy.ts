import { NextRequest, NextResponse } from "next/server.js";
import { guestOriginPath } from "./lib/guest-origin.ts";

export function proxy(request: NextRequest) {
  const path = guestOriginPath(request.url, process.env.OPENHOME_PUBLIC_GUEST_URL);
  if (path === undefined || path === request.nextUrl.pathname) return NextResponse.next();
  if (path === null) return new NextResponse("Not found", { status: 404 });
  const url = request.nextUrl.clone();
  url.pathname = path;
  return NextResponse.rewrite(url);
}
