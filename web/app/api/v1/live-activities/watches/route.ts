import { authenticateDevice } from "@/lib/client-auth";
import { jsonError } from "@/lib/http";
import { registerLiveActivityWatch, removeLiveActivityWatch } from "@/lib/live-activities";

export async function POST(request: Request) {
  try {
    const { deviceID } = await authenticateDevice(request);
    return Response.json({ ok: true, data: await registerLiveActivityWatch(deviceID, await request.json()) });
  } catch (error) { return jsonError(error); }
}

export async function DELETE(request: Request) {
  try {
    const { deviceID } = await authenticateDevice(request);
    const body = await request.json() as { provider?: unknown };
    return Response.json({ ok: true, data: await removeLiveActivityWatch(deviceID, body.provider) });
  } catch (error) { return jsonError(error); }
}
