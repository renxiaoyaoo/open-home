import { authenticateDevice } from "@/lib/client-auth";
import { jsonError } from "@/lib/http";
import { registerPushToStart, removePushToStart } from "@/lib/live-activities";

export async function POST(request: Request) {
  try {
    const { deviceID } = await authenticateDevice(request);
    return Response.json({ ok: true, data: await registerPushToStart(deviceID, await request.json()) });
  } catch (error) { return jsonError(error); }
}

export async function DELETE(request: Request) {
  try {
    const { deviceID } = await authenticateDevice(request);
    return Response.json({ ok: true, data: await removePushToStart(deviceID) });
  } catch (error) { return jsonError(error); }
}
