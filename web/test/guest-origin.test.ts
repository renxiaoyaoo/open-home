import assert from "node:assert/strict";
import test from "node:test";
import { guestOriginPath, guestShareURL, publicGuestURL } from "../lib/guest-origin.ts";
import { proxy } from "../proxy.ts";
import { NextRequest } from "next/server.js";

test("dedicated visitor links preserve the bearer fragment without the API origin or path", () => {
  const original = process.env.OPENHOME_PUBLIC_GUEST_URL;
  process.env.OPENHOME_PUBLIC_GUEST_URL = "https://visit.example";
  try {
    assert.equal(guestShareURL("https://native.example/api/v1", "fixture-token"), "https://visit.example/#fixture-token");
    const root = proxy(new NextRequest("https://visit.example/"));
    assert.equal(root.status, 200);
    assert.equal(root.headers.get("x-middleware-rewrite"), "https://visit.example/api/v1/guest-access/visit");
    assert.equal(root.headers.get("location"), null, "the visitor must not be redirected to an API path");
    for (const path of ["/api/v1/client/activation-codes", "/api/v1/guest-grants", "/api/v1/doors", "/_next/data", "/unknown"]) {
      assert.equal(proxy(new NextRequest(`https://visit.example${path}`)).status, 404);
    }
    for (const path of ["/api/v1/guest-access", "/api/v1/guest-access/open", "/api/v1/guest-access/unlock-click.wav"]) {
      assert.equal(guestOriginPath(`https://visit.example${path}`, process.env.OPENHOME_PUBLIC_GUEST_URL), path);
    }
    assert.equal(guestOriginPath("https://owner.example/", process.env.OPENHOME_PUBLIC_GUEST_URL), undefined);
    delete process.env.OPENHOME_PUBLIC_GUEST_URL;
    assert.equal(guestShareURL("https://native.example/api/v1", "fixture-token"), "https://native.example/api/v1/guest-access/visit#fixture-token");
  } finally {
    if (original === undefined) delete process.env.OPENHOME_PUBLIC_GUEST_URL;
    else process.env.OPENHOME_PUBLIC_GUEST_URL = original;
  }
});

test("visitor configuration accepts only a separate HTTPS root origin", () => {
  assert.equal(publicGuestURL({ OPENHOME_PUBLIC_GUEST_URL: "https://visit.example/" }), "https://visit.example");
  for (const value of ["http://visit.example", "https://user:password@visit.example", "https://visit.example/path", "https://visit.example/?token=fixture", "https://visit.example/#fixture"]) {
    assert.throws(() => publicGuestURL({ OPENHOME_PUBLIC_GUEST_URL: value }));
  }
});
