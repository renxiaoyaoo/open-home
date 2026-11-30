import assert from "node:assert/strict";
import test from "node:test";
import { guestOpenResult, guestVisit } from "../lib/guest-visit.ts";
import type { GuestGrant } from "../lib/guest-contract.ts";

const grant: GuestGrant = {
  id: "private-grant", createdAt: 1, expiresAt: 9999999999999, durationMinutes: 90,
  revokedAt: null, canCopy: true, state: "active",
  doors: [
    { id: "private-east", name: "隐私东门", communityName: "隐私小区", entrance: true, maxUses: 3, remaining: 2, pending: false, uncertain: false },
    { id: "private-west", name: "隐私西门", communityName: "隐私小区", entrance: true, maxUses: 1, remaining: 0, pending: false, uncertain: false },
    { id: "unit", name: "单元门", communityName: "隐私小区", entrance: false, maxUses: 5, remaining: 4, pending: false, uncertain: false },
  ],
};

test("visitor contract exposes only actionable controls and outcomes", () => {
  const view = guestVisit(grant);
  assert.deepEqual(view.actions.map(({ id, label, available }) => ({ id, label, available })), [
    { id: "entrance", label: "开大门", available: true },
    { id: "unit", label: "开单元门", available: true },
  ]);
  const result = guestOpenResult({ grant, results: [{ state: "success" }, { state: "failed" }] });
  assert.equal(result.success, false, "partial opening must not report complete success");
  for (const value of [view, result]) {
    const text = JSON.stringify(value);
    for (const privateValue of ["expiresAt", "durationMinutes", "createdAt", "remaining", "maxUses", "canCopy", "private-grant", "private-east", "private-west", "隐私东门", "隐私西门", "隐私小区"]) {
      assert.equal(text.includes(privateValue), false, privateValue);
    }
  }
  assert.deepEqual(guestVisit({ ...grant, state: "expired" }), { state: "unavailable", actions: [], needsRefresh: false });
  assert.equal(guestOpenResult({ grant, results: [{ state: "unknown" }] }).success, false);
  assert.equal(guestOpenResult({ grant, results: [{ state: "pending" }] }).keepRequestKey, true);
});
