import assert from "node:assert/strict";
import test from "node:test";
import { prepareUnlockFeedback } from "../lib/browser-unlock-feedback.ts";

test("opening feedback remains silent until confirmation and closes audio on success or failure", (t) => {
  const original = new Map(["navigator", "window", "AudioContext"].map((key) => [key, Object.getOwnPropertyDescriptor(globalThis, key)]));
  t.mock.timers.enable({ apis: ["setTimeout"] });
  let tones = 0; let closed = 0; const haptics: unknown[] = [];
  class Context {
    state = "running"; currentTime = 0; destination = {};
    async resume() {}
    async close() { closed++; this.state = "closed"; }
    createOscillator() { return { frequency: { value: 0 }, type: "sine", connect: () => ({ connect: () => undefined }), start: () => { tones++; }, stop: () => undefined }; }
    createGain() { return { gain: { setValueAtTime() {}, exponentialRampToValueAtTime() {} } }; }
  }
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: { vibrate: (value: unknown) => haptics.push(value) } });
  Object.defineProperty(globalThis, "window", { configurable: true, value: { setTimeout } });
  Object.defineProperty(globalThis, "AudioContext", { configurable: true, value: Context });
  try {
    const failed = prepareUnlockFeedback();
    assert.equal(tones, 0);
    failed.failure(); failed.dispose();
    t.mock.timers.tick(350);
    assert.equal(tones, 0, "failed opening must never play a success tone");
    assert.equal(closed, 1);
    const success = prepareUnlockFeedback();
    assert.equal(tones, 0, "request dispatch is not confirmation");
    success.success(); success.dispose();
    assert.equal(tones, 2);
    t.mock.timers.tick(350); assert.equal(closed, 2);
    assert.ok(haptics.length >= 4);
    Object.defineProperty(globalThis, "AudioContext", { configurable: true, value: class { constructor() { throw new Error("No audio device"); } } });
    assert.doesNotThrow(() => { const silent = prepareUnlockFeedback(); silent.success(); silent.dispose(); });
  } finally {
    for (const [key, descriptor] of original) {
      if (descriptor) Object.defineProperty(globalThis, key, descriptor);
      else Reflect.deleteProperty(globalThis, key);
    }
    t.mock.timers.reset();
  }
});
