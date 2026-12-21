const nicknameKeys = ["nickName", "nickname", "userNickName", "memberNickName", "realNickName", "nick", "displayName"] as const;
const usernameKeys = ["userName", "username", "accountName", "memberName", "realName", "name"] as const;
const genericNames = new Set(["OpenAuto 账号", "已连接账号", "账号"]);

/** True for a full mobile number or its masked form (138****1234). Such a
 * value is an identifier, never a nickname, and must not be shown as one. */
export function isPhoneLikeName(value: string | null | undefined): boolean {
  if (!value) return false;
  const compact = value.trim().replace(/[\s-]/g, "");
  return /^1\d{10}$/.test(compact) || /^\d{3}\*{2,}\d{4}$/.test(compact);
}

function usableName(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const name = value.trim();
  if (!name || genericNames.has(name) || isPhoneLikeName(name)) return null;
  return name.slice(0, 64);
}

/** Breadth-first over every nested object/array, so a nickname buried in
 * e.g. token.superBindRelationDtoMap.<brand> is still found. Nickname keys
 * anywhere beat username keys anywhere, and phone-shaped candidates are
 * skipped instead of shadowing a real nickname deeper in the payload. */
export function personalDisplayName(value: unknown): string | null {
  const records: Record<string, unknown>[] = [];
  const queue: Array<{ node: unknown; depth: number }> = [{ node: value, depth: 0 }];
  while (queue.length) {
    const { node, depth } = queue.shift()!;
    if (!node || typeof node !== "object" || depth > 6) continue;
    if (Array.isArray(node)) {
      for (const item of node) queue.push({ node: item, depth: depth + 1 });
      continue;
    }
    const record = node as Record<string, unknown>;
    records.push(record);
    for (const child of Object.values(record)) {
      if (child && typeof child === "object") queue.push({ node: child, depth: depth + 1 });
    }
  }
  for (const keys of [nicknameKeys, usernameKeys]) {
    for (const record of records) {
      for (const key of keys) {
        const name = usableName(record[key]);
        if (name) return name;
      }
    }
  }
  return null;
}
