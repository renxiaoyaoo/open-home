import assert from "node:assert/strict";
import test from "node:test";
import { autoLiveActivity, dryerLiveActivity } from "../lib/live-activity-state.ts";

test("maps a running dryer to an expected completion without retaining provider fields", () => {
  const snapshot = dryerLiveActivity({ properties: [
    { code: "dryer.power", value: 1 },
    { code: "dryer.workStatus", value: 2 },
    { code: "dryer.currentDryingProgramId", value: 43 },
    { code: "dryer.remainingRunningTime", value: 127 },
  ] }, new Date("2026-11-04T10:00:00Z"));
  assert.deepEqual(snapshot, { event: "update", state: { title: "干衣机", state: "烘干中", detail: "大件烘", progress: 1 - 127 / 150, startedAt: new Date("2026-11-04T09:37:00Z"), expectedEnd: new Date("2026-11-04T12:07:00Z") } });
});

test("ends a dryer activity at a terminal device state", () => {
  assert.equal(dryerLiveActivity({ "dryer.power": 0, "dryer.workStatus": 6 }).event, "end");
  for (const status of [1, 5, 6, 7]) assert.equal(dryerLiveActivity({ "dryer.power": 1, "dryer.workStatus": status }).event, "end");
  for (const status of [3, 4, 8, 9]) {
    const paused = dryerLiveActivity({ "dryer.power": 1, "dryer.workStatus": status, "dryer.remainingRunningTime": 30 });
    assert.equal(paused.event, "update");
    assert.equal(paused.state.expectedEnd, null);
    assert.equal(paused.state.startedAt, null);
  }
});

test("maps the real-time vehicle status to a compact activity", () => {
  const snapshot = autoLiveActivity({ id: "vehicle", name: "车辆", powerState: "off", chargingState: "charging", tractionBatteryPercent: 64, remainingChargeMinutes: 35 }, new Date("2026-11-04T10:00:00Z"));
  assert.deepEqual(snapshot, { event: "update", state: { title: "车辆", state: "充电中", detail: "电量 64%", progress: 0.64, expectedEnd: new Date("2026-11-04T10:35:00Z") } });
});

test("keeps a started vehicle on the island without a battery progress bar", () => {
  const snapshot = autoLiveActivity({ id: "vehicle", name: "车辆", powerState: "on", chargingState: "idle", tractionBatteryPercent: 64, speedKph: 0 });
  assert.equal(snapshot.event, "update");
  assert.equal(snapshot.state.state, "已启动");
  assert.equal(snapshot.state.progress, null);
  assert.equal(snapshot.state.expectedEnd, null);
});

test("ends a vehicle activity after charging and driving stop", () => {
  assert.equal(autoLiveActivity({ id: "vehicle", name: "车辆", powerState: "off", chargingState: "idle" }).event, "end");
});
