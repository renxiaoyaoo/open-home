// Self-contained browser function shared by the owner client and serialized
// into the isolated guest page. Keep its body free of module-scoped dependencies.
// Resume during the user's gesture; only create audible tones after confirmation.
export function prepareUnlockFeedback() {
  navigator.vibrate?.(15);
  let context: AudioContext | undefined;
  try { if (typeof AudioContext !== "undefined") { context = new AudioContext(); void context.resume().catch(() => undefined); } } catch { /* Visual feedback remains available. */ }
  return {
    success() {
      navigator.vibrate?.([45, 35, 70]);
      if (!context || context.state === "closed") return;
      try {
        const now = context.currentTime;
        for (const [frequency, offset] of [[660, 0], [880, 0.09]] as const) {
          const oscillator = context.createOscillator(); const gain = context.createGain();
          oscillator.frequency.value = frequency; oscillator.type = "sine";
          gain.gain.setValueAtTime(0.0001, now + offset);
          gain.gain.exponentialRampToValueAtTime(0.14, now + offset + 0.01);
          gain.gain.exponentialRampToValueAtTime(0.0001, now + offset + 0.12);
          oscillator.connect(gain).connect(context.destination);
          oscillator.start(now + offset); oscillator.stop(now + offset + 0.13);
        }
      } catch { /* A suspended/unavailable audio device must not alter the result. */ }
    },
    failure() { navigator.vibrate?.([90, 45, 90]); },
    dispose() { const current = context; if (current) window.setTimeout(() => { void current.close().catch(() => undefined); }, 350); },
  };
}
