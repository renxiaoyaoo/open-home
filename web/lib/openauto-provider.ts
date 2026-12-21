import { createCipheriv, createDecipheriv, createHash, randomBytes } from "node:crypto";
import { energyVehicleMetadata, namedVehicleSummary, normalizeDetailedVehicleEnergy, normalizeVehicleEnergy, vehicleDisplayName, vehicleListItems, type VehicleEnergy, type VehicleSummary } from "./openauto.ts";
import { autoRoute, providerBundle } from "./provider-bundle.ts";
import { decryptEnvelope, encryptEnvelope } from "./openauto-codec.js";
import { personalDisplayName } from "./account-name";

export type OpenAutoSession = { userId: string; superId?: string; signToken: string; encryToken: string; displayName?: string };
export type OpenAutoSnapshot = { summary: VehicleSummary; energy: VehicleEnergy };
type Json = Record<string, unknown>;

export class OpenAutoUpstreamError extends Error {
  constructor(readonly code: string, message: string) { super(message); this.name = "OpenAutoUpstreamError"; }
}

function md5(value: string) { return createHash("md5").update(value, "utf8").digest("hex").toUpperCase(); }
function sha1Mixed(value: string) { return [...createHash("sha1").update(value, "utf8").digest()].map((byte, index) => { const hex = byte.toString(16); return index % 2 ? hex.toLowerCase() : hex.toUpperCase(); }).join(""); }
function aesEncrypt(value: Json, key: string) { const cipher = createCipheriv("aes-128-cbc", Buffer.from(key, "hex"), Buffer.alloc(16)); return Buffer.concat([cipher.update(JSON.stringify(value), "utf8"), cipher.final()]).toString("hex").toUpperCase(); }
function aesDecrypt(value: string, key: string) { const decipher = createDecipheriv("aes-128-cbc", Buffer.from(key, "hex"), Buffer.alloc(16)); return JSON.parse(Buffer.concat([decipher.update(Buffer.from(value, "hex")), decipher.final()]).toString("utf8")) as Json; }
function sign(fields: Json, password: string) { const value = Object.keys(fields).sort().map((key) => `${key}=${String(fields[key])}`).join("&"); return sha1Mixed(`${value}&password=${password}`); }
function random() { return randomBytes(16).toString("hex").toUpperCase(); }
function finite(value: unknown) { const parsed = typeof value === "number" ? value : typeof value === "string" ? Number(value) : Number.NaN; return Number.isFinite(parsed) ? parsed : undefined; }
function text(value: unknown) { return typeof value === "string" && value.trim() ? value.trim() : undefined; }
function locationCoordinates(value: Json) {
  const candidates = [value, value.data, value.result, value.location].filter((item): item is Json => Boolean(item && typeof item === "object" && !Array.isArray(item)));
  for (const item of candidates) { const latitude = finite(item.vehicleLatitude ?? item.latitude ?? item.lat); const longitude = finite(item.vehicleLongitude ?? item.longitude ?? item.lng ?? item.lon); if (latitude !== undefined && longitude !== undefined) return { latitude, longitude }; }
  return undefined;
}
function climateTemperature(value: Json) {
  const candidates = [value, value.data, value.result, value.statusNow].filter((item): item is Json => Boolean(item && typeof item === "object" && !Array.isArray(item)));
  for (const item of candidates) { const temperature = finite(item.tempInCar ?? item.insideTemperature ?? item.carInnerTemperature); if (temperature !== undefined && ![-999, -9999].includes(temperature)) return temperature; }
  return undefined;
}
function aggregateEnergy(value: Json) {
  const nested = [value.data, value.result, value.allOilData, value.oilData];
  const candidates = [value, ...nested, ...(Array.isArray(value.data) ? value.data : [])].filter((item): item is Json => Boolean(item && typeof item === "object" && !Array.isArray(item)));
  return candidates.find((item) => item.recentOilData !== undefined || item.sumOilData !== undefined || item.selfList !== undefined) || value;
}

export class DirectOpenAutoProvider {
  private readonly config = providerBundle().auto;
  private readonly session?: OpenAutoSession;
  constructor(session?: OpenAutoSession) { this.session = session; if (!this.config) throw new Error("OpenAuto provider is not configured"); }
  private client(name: string, fallback = "") { return this.config!.client[name] || fallback; }
  private deviceFields(value: Json) {
    Object.assign(value, { ostype: this.client("ostype", "and"), imei: this.client("imei"), mac: this.client("mac"), model: this.client("model"), sdk: this.client("sdk"), serviceTime: String(Date.now()), mod: this.client("mod") });
    value.checkcode = createHash("sha256").update(JSON.stringify(value), "utf8").digest("hex");
    return value;
  }
  private inner(now = Date.now()) { return { deviceName: this.client("deviceName"), deviceType: this.client("deviceType", "0"), imeiMD5: this.client("imeiMD5"), mobileBrand: this.client("mobileBrand"), mobileModel: this.client("mobileModel"), networkOperator: this.client("networkOperator"), networkType: this.client("networkType", "wifi"), osType: this.client("osType", "Android"), osVersion: this.client("osVersion"), random: random(), softType: this.client("softType", "0"), timeStamp: String(now), version: this.client("version") }; }
  private async post(route: string, body: Json) {
    const response = await fetch(`${this.config!.baseUrl}${route}`, { method: "POST", headers: { "content-type": "application/json; charset=UTF-8", "accept-encoding": "identity", "user-agent": this.client("userAgent", "okhttp/4.12.0"), version: this.client("version"), platform: this.client("platform", "ANDROID"), BrandFlag: this.client("brandFlag") }, body: JSON.stringify({ request: encryptEnvelope(JSON.stringify(body)) }), cache: "no-store" });
    if (!response.ok) throw new Error(`OpenAuto request failed (${response.status})`);
    const wrapped = await response.json() as { response?: string };
    if (!wrapped.response) throw new Error("OpenAuto response is invalid");
    return JSON.parse(decryptEnvelope(wrapped.response)) as Json;
  }
  private tokenRequest(inner: Json) {
    if (!this.session) throw new Error("Account is not signed in");
    const reqTimestamp = String(Date.now()); const contentKey = md5(this.session.encryToken); const password = md5(this.session.signToken); const identifier = this.session.superId || this.session.userId; const targetBrand = this.client("targetBrand"); const appChannel = this.client("appChannel"); const vehicleBrand = this.client("vehicleBrand", targetBrand); const imeiMD5 = this.client("imeiMD5");
    const fields = { ...inner, appChannel, identifier, identifierType: 1, imeiMD5, objective: inner.vin || "", reqTimestamp, targetBrand, vehicleBrand };
    return { request: this.deviceFields({ appChannel, encryData: aesEncrypt(inner, contentKey), identifier, identifierType: 1, imeiMD5, objective: inner.vin || "", outModelTypes: null, reqTimestamp, sign: sign(fields, password), softType: null, targetBrand, vehicleBrand, version: null }), contentKey };
  }
  async passwordLogin(phone: string, password: string): Promise<OpenAutoSession> {
    if (!/^1\d{10}$/.test(phone) || !password) throw new Error("手机号或密码无效");
    const now = Date.now(); const reqTimestamp = String(now); const loginInner: Json = { appInnerVersion: this.client("version"), appVersion: this.client("appVersion"), bluetoothMac: this.client("bluetoothMac"), city: this.client("city"), configVersion: this.client("configVersion"), deviceType: this.client("deviceType", "0"), devicename: this.client("deviceName"), imeiMD5: this.client("imeiMD5"), isAuto: this.client("isAuto", "0"), latitude: this.client("latitude"), longitude: this.client("longitude"), mobileBrand: this.client("mobileBrand"), mobileModel: this.client("mobileModel"), networkOperator: this.client("networkOperator"), networkType: this.client("networkType", "wifi"), osType: this.client("osType", "Android"), osVersion: this.client("osVersion"), random: random(), softType: this.client("softType", "0"), timeStamp: reqTimestamp };
    const appChannel = this.client("appChannel"); const targetBrand = this.client("targetBrand"); const imeiMD5 = this.client("imeiMD5"); const key = md5(md5(password)); const fields = { ...loginInner, appChannel, identifier: phone, loginType: 0, reqTimestamp, targetBrand };
    const response = await this.post(autoRoute("login"), { appChannel, encryData: aesEncrypt(loginInner, key), identifier: phone, imeiMD5, isAuto: this.client("isAuto", "0"), loginType: 0, reqTimestamp, sign: sign(fields, md5(password)), targetBrand });
    if (String(response.code) !== "0") throw new Error(String(response.message || "账号登录失败"));
    const decoded = aesDecrypt(String(response.respondData || ""), key); const token = (decoded.token || {}) as Json; const relations = (token.superBindRelationDtoMap || {}) as Record<string, Json>; const superId = String(token.superId || ""); const userId = String(relations[targetBrand]?.userId || superId); const signToken = String(token.signToken || ""); const encryToken = String(token.encryToken || token.encryptToken || "");
    if (!userId || !signToken || !encryToken) throw new Error("登录响应缺少会话信息");
    const session: OpenAutoSession = { userId, superId: superId || undefined, signToken, encryToken, displayName: personalDisplayName(decoded) || "OpenAuto 账号" };
    if (session.displayName === "OpenAuto 账号") session.displayName = await new DirectOpenAutoProvider(session).profileName().catch(() => undefined) || session.displayName;
    return session;
  }
  /** Nickname from the upstream personal-info route, when the bundle
   * configures one (auto.routes.profile). Login responses do not always
   * carry nickName; this is the refresh path for those accounts. */
  async profileName(): Promise<string | undefined> {
    if (!this.config!.routes.profile) return undefined;
    const inner = { ...this.inner() }; const built = this.tokenRequest(inner);
    const response = await this.post(autoRoute("profile"), built.request);
    if (String(response.code) !== "0") return undefined;
    return personalDisplayName(aesDecrypt(String(response.respondData || ""), built.contentKey)) || undefined;
  }
  private async rawVehicles() { const inner = { appUiName: "", ...this.inner() }; const built = this.tokenRequest(inner); const response = await this.post(autoRoute("vehicles"), built.request); if (String(response.code) !== "0") throw new OpenAutoUpstreamError(String(response.code ?? "unknown"), String(response.message || "车辆加载失败")); const decoded = aesDecrypt(String(response.respondData || ""), built.contentKey); return vehicleListItems(decoded) as Json[]; }
  private publicVehicles(items: Json[]) { return items.filter((item) => item.vin).map((item) => ({ id: String(item.vin), name: vehicleDisplayName(item) })); }
  async vehicles() { return this.publicVehicles(await this.rawVehicles()); }
  private async rawSummary(vehicleId: string) {
    const inner = { ...this.inner(), energyType: this.client("energyType", "0"), tboxVersion: this.client("tboxVersion", "3"), vin: vehicleId }; const built = this.tokenRequest(inner); const response = await this.post(autoRoute("latestCondition"), built.request); if (String(response.code) !== "0") throw new Error(String(response.message || "车辆状态加载失败")); return aesDecrypt(String(response.respondData || ""), built.contentKey);
  }
  private async energyRequest(route: "recentEnergy" | "historicalEnergy", vehicleId: string, vehicle: Json, extra: Json = {}) {
    const metadata = energyVehicleMetadata(vehicle, { autoType: this.client("autoType"), tboxVersion: this.client("tboxVersion") });
    const inner = { ...this.inner(), vin: vehicleId, ...metadata, ...extra };
    const built = this.tokenRequest(inner); const response = await this.post(autoRoute(route), built.request);
    if (String(response.code) !== "0") throw new Error(String(response.message || "能耗数据加载失败"));
    return aesDecrypt(String(response.respondData || ""), built.contentKey);
  }
  private async locationName(vehicleId: string) {
    const route = this.config!.routes.location;
    if (!route) return undefined;
    const inner = { ...this.inner(), vin: vehicleId }; const built = this.tokenRequest(inner); const response = await this.post(autoRoute("location"), built.request);
    if (String(response.code) !== "0") return undefined;
    const decoded = aesDecrypt(String(response.respondData || ""), built.contentKey);
    const embedded = text(decoded.locationName) || text(decoded.locationAddress) || text(decoded.address) || text(decoded.poiName);
    if (embedded) return embedded;
    const coordinates = locationCoordinates(decoded);
    const resolver = this.config!.locationResolver;
    if (coordinates && resolver?.baseUrl && resolver.key) {
      const url = new URL(resolver.baseUrl); url.searchParams.set("location", `${coordinates.latitude},${coordinates.longitude}`); url.searchParams.set("key", resolver.key); url.searchParams.set("get_poi", "1");
      const resolved = await fetch(url, { cache: "no-store" }).then((item) => item.ok ? item.json() as Promise<Json> : undefined).catch(() => undefined);
      const result = resolved?.result as Json | undefined; const formatted = result?.formatted_addresses as Json | undefined; const pois = Array.isArray(result?.pois) ? result.pois as Json[] : [];
      const named = text(formatted?.recommend) || text(pois[0]?.title) || text(result?.address);
      if (named) return named;
    }
    if (!coordinates) return undefined;
    return `${coordinates.latitude.toFixed(5)}, ${coordinates.longitude.toFixed(5)}`;
  }
  private async cabinTemperature(vehicleId: string) {
    const inner = { ...this.inner(), vin: vehicleId }; const built = this.tokenRequest(inner); const response = await this.post(autoRoute("climateStatus"), built.request);
    if (String(response.code) !== "0") return undefined;
    return climateTemperature(aesDecrypt(String(response.respondData || ""), built.contentKey));
  }
  private async buildSummary(vehicleId: string, vehicle: Json, raw: Json): Promise<OpenAutoSnapshot> {
    const summary = namedVehicleSummary(raw, vehicle, vehicleId); const fallbackEnergy = normalizeVehicleEnergy(raw);
    const [location, climate, historical, recent] = await Promise.allSettled([
      this.locationName(vehicleId),
      this.cabinTemperature(vehicleId),
      this.energyRequest("historicalEnergy", vehicleId, vehicle),
      this.energyRequest("recentEnergy", vehicleId, vehicle, { type: "NEAREST_KM" }),
    ]);
    if (location.status === "fulfilled" && location.value) summary.locationName = location.value;
    if (climate.status === "fulfilled") summary.cabinTemperatureC = climate.value ?? summary.cabinTemperatureC;
    if (historical.status === "rejected") {
      console.warn("OpenAuto aggregate energy failed", { message: historical.reason instanceof Error ? historical.reason.message : "unknown error" });
      return { summary, energy: fallbackEnergy };
    }
    const overview = aggregateEnergy(historical.value); const ranked = normalizeDetailedVehicleEnergy(overview, overview, summary.odometerKm);
    if (recent.status === "rejected") {
      console.warn("OpenAuto recent energy failed", { message: recent.reason instanceof Error ? recent.reason.message : "unknown error" });
      return { summary, energy: { ...fallbackEnergy, ...ranked, recentTrend: ranked.recentTrend.length ? ranked.recentTrend : fallbackEnergy.recentTrend } };
    }
    const detailed = normalizeDetailedVehicleEnergy(recent.value, overview, summary.odometerKm);
    const detailedValues = Object.fromEntries(Object.entries(detailed).filter(([, value]) => value !== undefined && (!Array.isArray(value) || value.length > 0))) as unknown as VehicleEnergy;
    return { summary, energy: { ...fallbackEnergy, ...ranked, ...detailedValues, rankPercent: ranked.rankPercent, cumulativeRankPercent: ranked.cumulativeRankPercent, recentTrend: ranked.recentTrend.length ? ranked.recentTrend : detailed.recentTrend.length ? detailed.recentTrend : fallbackEnergy.recentTrend } };
  }
  async summary(vehicleId: string): Promise<OpenAutoSnapshot> {
    const [raw, items] = await Promise.all([this.rawSummary(vehicleId), this.rawVehicles()]);
    return await this.buildSummary(vehicleId, items.find((item) => String(item.vin) === vehicleId) || {}, raw);
  }
  async liveStatus(vehicleId: string) {
    const [raw, items] = await Promise.all([this.rawSummary(vehicleId), this.rawVehicles().catch(() => [] as Json[])]);
    return namedVehicleSummary(raw, items.find((item) => String(item.vin) === vehicleId), vehicleId);
  }
  async bootstrap() {
    const items = await this.rawVehicles(); const vehicles = this.publicVehicles(items); const vehicleId = vehicles[0]?.id;
    if (!vehicleId) return { vehicles, snapshot: undefined };
    const raw = await this.rawSummary(vehicleId);
    return { vehicles, snapshot: { summary: namedVehicleSummary(raw, items.find((item) => String(item.vin) === vehicleId), vehicleId), energy: normalizeVehicleEnergy(raw) } };
  }
}
