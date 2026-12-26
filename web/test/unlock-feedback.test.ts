import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { prepareUnlockFeedback } from "../lib/browser-unlock-feedback.ts";

test("browser and native clients ship the same mechanical unlock sound", () => {
  const browser = readFileSync(new URL("../public/api/v1/guest-access/unlock-click.wav", import.meta.url));
  const native = readFileSync(new URL("../../ios/OpenHome/Resources/unlock-click.wav", import.meta.url));
  assert.deepEqual(browser, native);
  assert.equal(browser.toString("ascii", 0, 4), "RIFF");
  assert.equal(browser.toString("ascii", 8, 12), "WAVE");
  let pcm: Buffer | undefined;
  for (let offset = 12; offset + 8 <= browser.length;) {
    const size = browser.readUInt32LE(offset + 4);
    if (browser.toString("ascii", offset, offset + 4) === "data") { pcm = browser.subarray(offset + 8, offset + 8 + size); break; }
    offset += 8 + size + size % 2;
  }
  assert.ok(pcm, "The file must contain PCM samples");
  let peak = 0; let energy = 0;
  for (let offset = 0; offset + 1 < pcm.length; offset += 2) {
    const sample = pcm.readInt16LE(offset); peak = Math.max(peak, Math.abs(sample)); energy += sample * sample;
  }
  // Normalized to ~0.95 full scale (task 703: the latch was too
  // quiet at peak 0.429); keep it loud but never clipping.
  assert.ok(peak > 29000 && peak < 32767 && Math.sqrt(energy / (pcm.length / 2)) > 1500, "The latch must be loud (~0.95 peak) without clipping");
});

test("opening feedback stays silent until success and releases audio after the latch ends", async () => {
  const original = new Map(["navigator", "window", "AudioContext", "fetch"].map(key => [key, Object.getOwnPropertyDescriptor(globalThis, key)]));
  let sounds = 0; let closed = 0; let ended: (() => void) | undefined; const haptics: unknown[] = [];
  class Context {
    state = "running"; destination = {};
    async resume() {}
    async close() { closed++; this.state = "closed"; }
    async decodeAudioData() { return { duration: 0.55 }; }
    createBufferSource() { return { buffer: undefined, connect() {}, set onended(value: () => void) { ended = value; }, start() { sounds++; } }; }
  }
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: { vibrate: (value: unknown) => haptics.push(value) } });
  Object.defineProperty(globalThis, "window", { configurable: true, value: { setTimeout: () => 0 } });
  Object.defineProperty(globalThis, "AudioContext", { configurable: true, value: Context });
  Object.defineProperty(globalThis, "fetch", { configurable: true, value: async () => ({ ok: true, arrayBuffer: async () => new ArrayBuffer(0) }) });
  const flush = async () => { for (let i = 0; i < 12; i++) await Promise.resolve(); };
  try {
    const failed = prepareUnlockFeedback();
    await flush(); assert.equal(sounds, 0);
    failed.failure(); failed.dispose(); await flush();
    assert.equal(sounds, 0, "failed opening must not play the latch");
    assert.equal(closed, 1);
    const success = prepareUnlockFeedback();
    await flush(); assert.equal(sounds, 0, "dispatch is not confirmation");
    success.success(); success.dispose(); await flush();
    assert.equal(sounds, 1);
    assert.equal(closed, 1, "keep audio alive for the entire sample");
    ended?.(); await flush(); assert.equal(closed, 2);
    assert.ok(haptics.length >= 4);
    Object.defineProperty(globalThis, "AudioContext", { configurable: true, value: class { constructor() { throw new Error("No audio device"); } } });
    assert.doesNotThrow(() => { const silent = prepareUnlockFeedback(); silent.success(); silent.dispose(); });
    await flush();
  } finally {
    for (const [key, descriptor] of original) {
      if (descriptor) Object.defineProperty(globalThis, key, descriptor);
      else Reflect.deleteProperty(globalThis, key);
    }
  }
});
