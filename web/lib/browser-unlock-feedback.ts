// Shared by the owner client and serialized into the isolated visitor page.
// Unlock audio during the gesture, but play the bundled latch only on success.
export function prepareUnlockFeedback() {
  navigator.vibrate?.(15);
  let context: AudioContext | undefined;
  const controller = new AbortController();
  let playback = Promise.resolve();
  let sample: Promise<AudioBuffer | undefined> = Promise.resolve(undefined);
  try {
    if (typeof AudioContext !== "undefined") {
      context = new AudioContext();
      void context.resume().catch(() => undefined);
      const current = context;
      sample = fetch("/api/v1/guest-access/unlock-click.wav", { signal: controller.signal, credentials: "same-origin", referrerPolicy: "no-referrer" })
        .then(response => { if (!response.ok) throw new Error("Sound unavailable"); return response.arrayBuffer(); })
        .then(data => current.decodeAudioData(data)).catch(() => undefined);
    }
  } catch { /* Visual feedback remains available. */ }
  return {
    success() {
      navigator.vibrate?.([45, 35, 70]);
      playback = sample.then(async buffer => {
        if (!buffer || !context || context.state === "closed") return;
        const source = context.createBufferSource();
        source.buffer = buffer;
        source.connect(context.destination);
        await new Promise<void>(resolve => {
          source.onended = () => resolve();
          source.start();
          window.setTimeout(resolve, (buffer.duration + 0.2) * 1000);
        });
      }).catch(() => undefined);
    },
    failure() { navigator.vibrate?.([90, 45, 90]); },
    dispose() {
      void playback.then(() => {
        controller.abort();
        if (context) void context.close().catch(() => undefined);
      });
    },
  };
}
