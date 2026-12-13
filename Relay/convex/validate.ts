// What the relay accepts. The relay must never carry readable content: every alert is one of the
// kind-only titles below, everything else rides in the sealed `hermes` envelope (or the sealed Live
// Activity state), and only the Hermes app's topics are allowed. The one alert without an envelope
// is a badge-only one, `{aps: {badge}}` at priority 5 and nothing else: the plugin setting the app
// icon's count while the app is away (docs/notifications.md §2, Reading). Pure functions, unit-tested.

export const ALERT_TITLES = new Set([
  "Hermes needs your OK",
  "Hermes has a question",
  "Hermes needs a password",
  "Hermes replied",
  "A scheduled task finished",
  "A scheduled task failed",
  "New message",
  "Background work finished",
  "Push notifications are on",
  // "Save to memory?" (docs/memory.md)
  "Hermes wants to remember something",
  // The Board's cards (docs/board.md §5): never "task", which is a scheduled job in the app.
  "A card needs you",
  "A card is ready for review",
  "A card stopped",
  "A card is done",
  // What Hermes Learned (docs/learned.md): a tidy that changed something.
  "Hermes tidied its skills",
]);
export const ALERT_BODIES = new Set(["Open Hermes to see it.", "Open Hermes to answer."]);
// A Live Activity that a push starts (Board work, docs/notifications.md §4.3) names its alert by
// `loc-key`, which the app's string catalog has: these titles only.
export const START_TITLES = new Set(["A Bot picked up a card"]);
export const CATEGORIES = new Set(["APPROVAL", "QUESTION", "REPLY", "MESSAGE", "TASK", "OPEN", "MEMORY", "CARD", "BOARD"]);
export const LEVELS = new Set(["passive", "active", "time-sensitive"]);
export const PHASES = new Set(["working", "needsYou", "done"]);
export const DEFAULT_TOPICS = ["co.caffeinatedcode.hermes", "co.caffeinatedcode.hermes.dev"];
export const MAX_PAYLOAD_BYTES = 4096;
export const MAX_BADGE = 9999;

export type PushType = "alert" | "background" | "liveactivity";

export interface Push {
  token: string;
  environment: "development" | "production";
  topic: string;
  push_type: PushType;
  priority: 5 | 10;
  collapse_id?: string;
  expiration?: number;
  payload: Record<string, unknown>;
}

export type Checked = { ok: true; push: Push } | { ok: false; error: string };

const isObject = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

const onlyKeys = (value: Record<string, unknown>, allowed: string[]) =>
  Object.keys(value).every((key) => allowed.includes(key));

function base64Length(value: unknown): number {
  if (typeof value !== "string" || !/^[A-Za-z0-9+/]+={0,2}$/.test(value) || value.length % 4 !== 0) return -1;
  return (value.length / 4) * 3 - (value.endsWith("==") ? 2 : value.endsWith("=") ? 1 : 0);
}

/** `{v: 1, epk: <32 bytes>, box: <nonce 12 + tag 16 + ciphertext>}` and nothing else. */
export function isEnvelope(value: unknown): boolean {
  return (
    isObject(value) &&
    onlyKeys(value, ["v", "epk", "box"]) &&
    value.v === 1 &&
    base64Length(value.epk) === 32 &&
    base64Length(value.box) >= 28
  );
}

function checkAlert(alert: unknown): string | null {
  if (!isObject(alert) || !onlyKeys(alert, ["title", "body"])) return "aps.alert must be {title, body}";
  if (!ALERT_TITLES.has(String(alert.title))) return "aps.alert.title must be a kind-only title";
  if (!ALERT_BODIES.has(String(alert.body))) return "aps.alert.body must be a kind-only line";
  return null;
}

/** A badge-only alert: `{aps: {badge: 0…9999}}` at priority 5, nothing shown, nothing else carried. */
function checkBadge(payload: Record<string, unknown>, aps: Record<string, unknown>, priority: number): string | null {
  if (!onlyKeys(payload, ["aps"]) || Object.keys(aps).length !== 1)
    return "a badge-only alert holds aps.badge and nothing else";
  const badge = aps.badge;
  if (typeof badge !== "number" || !Number.isInteger(badge) || badge < 0 || badge > MAX_BADGE)
    return `badge must be a whole number from 0 to ${MAX_BADGE}`;
  if (priority !== 5) return "a badge-only alert uses priority 5";
  return null;
}

function checkPayload(type: PushType, payload: Record<string, unknown>, priority: number): string | null {
  const aps = payload.aps;
  if (!isObject(aps)) return "payload.aps is required";
  if (type === "alert") {
    if (aps.badge !== undefined) return checkBadge(payload, aps, priority);
    if (!onlyKeys(payload, ["aps", "hermes"])) return "payload may only hold aps and hermes";
    if (!isEnvelope(payload.hermes)) return "payload.hermes must be a sealed envelope";
    if (!onlyKeys(aps, ["alert", "mutable-content", "category", "interruption-level", "relevance-score", "sound"]))
      return "aps holds a field the relay doesn't forward";
    const problem = checkAlert(aps.alert);
    if (problem) return problem;
    if (aps["mutable-content"] !== 1) return "alerts must be mutable-content";
    if (!CATEGORIES.has(String(aps.category))) return "unknown category";
    if (!LEVELS.has(String(aps["interruption-level"]))) return "unknown interruption level";
    if (aps.sound !== undefined && aps.sound !== "default") return "sound must be default";
    if (aps["relevance-score"] !== undefined && typeof aps["relevance-score"] !== "number") return "bad relevance";
    return null;
  }
  if (type === "background") {
    if (!onlyKeys(payload, ["aps", "hermes"])) return "payload may only hold aps and hermes";
    if (!isEnvelope(payload.hermes)) return "payload.hermes must be a sealed envelope";
    if (Object.keys(aps).length !== 1 || aps["content-available"] !== 1) return "background aps must be {content-available: 1}";
    return null;
  }
  // Live Activity: only the phase is in the clear; the widget opens `sealed`.
  if (!onlyKeys(payload, ["aps"])) return "Live Activity payload may only hold aps";
  if (aps.event === "start") return checkStart(aps);
  if (!onlyKeys(aps, ["timestamp", "event", "content-state", "stale-date", "relevance-score", "alert", "sound", "dismissal-date"]))
    return "aps holds a field the relay doesn't forward";
  if (aps.event !== "update" && aps.event !== "end") return "event must be start, update or end";
  if (typeof aps.timestamp !== "number") return "timestamp is required";
  const state = aps["content-state"];
  if (!isObject(state) || !onlyKeys(state, ["phase", "sealed"]) || !PHASES.has(String(state.phase)) || !isEnvelope(state.sealed))
    return "content-state must be {phase, sealed}";
  if (aps.alert !== undefined) {
    const problem = checkAlert(aps.alert);
    if (problem) return problem;
  }
  if (aps.sound !== undefined && aps.sound !== "default") return "sound must be default";
  return null;
}

const UUID = /^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$/;
const CARD_ID = /^[A-Za-z0-9._:-]{1,80}$/;

/** A push-to-start Live Activity: ids in the attributes and nothing readable, its alert by `loc-key`. */
function checkStart(aps: Record<string, unknown>): string | null {
  if (!onlyKeys(aps, ["timestamp", "event", "content-state", "stale-date", "relevance-score", "alert", "attributes-type", "attributes"]))
    return "aps holds a field the relay doesn't forward";
  if (typeof aps.timestamp !== "number") return "timestamp is required";
  const state = aps["content-state"];
  if (!isObject(state) || !onlyKeys(state, ["phase", "sealed"]) || !PHASES.has(String(state.phase)) || !isEnvelope(state.sealed))
    return "content-state must be {phase, sealed}";
  if (aps["attributes-type"] !== "TurnActivityAttributes") return "attributes-type must be TurnActivityAttributes";
  const attributes = aps.attributes;
  if (!isObject(attributes) || !onlyKeys(attributes, ["gatewayID", "gatewayName", "sessionID", "chatTitle", "kind", "cardID", "projectID"]))
    return "attributes hold a field the relay doesn't forward";
  if (!UUID.test(String(attributes.gatewayID))) return "attributes.gatewayID must be the app's id";
  if (attributes.gatewayName !== "" || attributes.sessionID !== "" || attributes.chatTitle !== "")
    return "attributes carry ids only";
  if (attributes.kind !== "board" || !CARD_ID.test(String(attributes.cardID))) return "attributes must name a card";
  if (attributes.projectID !== undefined && !CARD_ID.test(String(attributes.projectID))) return "attributes.projectID must be an id";
  const alert = aps.alert;
  if (!isObject(alert) || !onlyKeys(alert, ["title", "body"]) || !isObject(alert.title) || !isObject(alert.body)
    || !onlyKeys(alert.title, ["loc-key"]) || !onlyKeys(alert.body, ["loc-key"]))
    return "a started Live Activity's alert must be {title: {loc-key}, body: {loc-key}}";
  if (!START_TITLES.has(String(alert.title["loc-key"]))) return "aps.alert.title must be a kind-only title";
  if (!ALERT_BODIES.has(String(alert.body["loc-key"]))) return "aps.alert.body must be a kind-only line";
  return null;
}

export function validatePush(body: unknown, allowedTopics: string[] = DEFAULT_TOPICS): Checked {
  if (!isObject(body)) return { ok: false, error: "body must be a JSON object" };
  if (!onlyKeys(body, ["token", "environment", "topic", "push_type", "priority", "collapse_id", "expiration", "payload"]))
    return { ok: false, error: "unknown field" };
  const token = String(body.token ?? "").toLowerCase();
  if (!/^[0-9a-f]{64,400}$/.test(token)) return { ok: false, error: "token must be hex" };
  const environment = body.environment;
  if (environment !== "development" && environment !== "production")
    return { ok: false, error: "environment must be development or production" };
  const type = body.push_type;
  if (type !== "alert" && type !== "background" && type !== "liveactivity")
    return { ok: false, error: "push_type must be alert, background or liveactivity" };
  const topic = String(body.topic ?? "");
  const base = type === "liveactivity" ? topic.replace(/\.push-type\.liveactivity$/, "") : topic;
  if (!allowedTopics.includes(base) || (type === "liveactivity") !== topic.endsWith(".push-type.liveactivity"))
    return { ok: false, error: "topic is not a Hermes app" };
  const priority = body.priority ?? (type === "background" ? 5 : 10);
  if (priority !== 5 && priority !== 10) return { ok: false, error: "priority must be 5 or 10" };
  if (type === "background" && priority !== 5) return { ok: false, error: "background pushes use priority 5" };
  const collapse = body.collapse_id;
  if (collapse !== undefined && (typeof collapse !== "string" || new TextEncoder().encode(collapse).length > 64))
    return { ok: false, error: "collapse_id must be a string of at most 64 bytes" };
  const expiration = body.expiration;
  if (expiration !== undefined && (!Number.isInteger(expiration) || (expiration as number) < 0))
    return { ok: false, error: "expiration must be unix seconds" };
  if (!isObject(body.payload)) return { ok: false, error: "payload must be an object" };
  const size = new TextEncoder().encode(JSON.stringify(body.payload)).length;
  if (size > MAX_PAYLOAD_BYTES) return { ok: false, error: `payload is ${size} bytes; APNs takes ${MAX_PAYLOAD_BYTES}` };
  const problem = checkPayload(type, body.payload, priority as number);
  if (problem) return { ok: false, error: problem };
  return {
    ok: true,
    push: {
      token, environment, topic, push_type: type, priority: priority as 5 | 10,
      ...(collapse !== undefined ? { collapse_id: collapse as string } : {}),
      ...(expiration !== undefined ? { expiration: expiration as number } : {}),
      payload: body.payload,
    },
  };
}
