import type { GuestGrant } from "./guest-contract.ts";

// The visitor gets only controls and outcomes, never the owner's configuration.
export function guestVisit(grant: GuestGrant) {
  const active = grant.state === "active";
  const grouped = grant.doors.filter(door => door.entrance);
  const actions = [
    ...(grouped.length ? [{ id: "entrance", label: "开大门", available: active && grouped.some(door => door.remaining > 0) && !grouped.some(door => door.pending), requiresConfirmation: grouped.some(door => door.uncertain) }] : []),
    ...grant.doors.filter(door => !door.entrance).map(door => ({ id: door.id, label: `开${door.name}`, available: active && door.remaining > 0 && !door.pending, requiresConfirmation: door.uncertain })),
  ];
  return { state: active ? "active" : "unavailable", actions: active ? actions : [], needsRefresh: active && grant.doors.some(door => door.pending || door.uncertain) };
}
export function guestOpenResult(value: { grant: GuestGrant; results: Array<{ state: string }> }) {
  const success = value.results.length > 0 && value.results.every(result => result.state === "success");
  const uncertain = value.results.some(result => result.state === "pending" || result.state === "unknown");
  const partial = value.results.some(result => result.state === "success");
  return {
    view: guestVisit(value.grant),
    success,
    message: success ? "开门请求已确认" : uncertain ? "请先确认门是否已开，再继续操作。" : partial ? "开门请求未全部确认，请先查看门是否已开。" : value.grant.state !== "active" ? "临时门禁已失效" : "开门未成功，请重试。",
    keepRequestKey: value.results.some(result => result.state === "pending"),
  };
}
