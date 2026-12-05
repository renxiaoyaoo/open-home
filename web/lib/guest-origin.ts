export function publicGuestURL(environment: Record<string, string | undefined> = process.env) {
  const value = environment.OPENHOME_PUBLIC_GUEST_URL;
  if (!value) return "";
  const url = new URL(value);
  if (url.protocol !== "https:" || url.username || url.password || url.pathname !== "/" || url.search || url.hash) {
    throw new Error("OpenHome guest URL must be an HTTPS origin without a path, credentials, query, or fragment");
  }
  return url.origin;
}

export function guestShareURL(publicAPIURL: string, token: string) {
  const url = new URL(publicGuestURL() || `${publicAPIURL.replace(/\/$/, "")}/guest-access/visit`);
  url.hash = token;
  return url.toString();
}

// A dedicated visitor origin must never expose owner or native-client APIs.
export function guestOriginPath(requestURL: string, guestURL: string | undefined) {
  const url = new URL(requestURL);
  if (!guestURL || url.origin !== new URL(guestURL).origin) return undefined;
  if (url.pathname === "/") return "/api/v1/guest-access/visit";
  if (["/api/v1/guest-access", "/api/v1/guest-access/visit", "/api/v1/guest-access/open", "/api/v1/guest-access/unlock-click.wav"].includes(url.pathname)) return url.pathname;
  return null;
}
