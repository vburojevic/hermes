import { describe, expect, test } from "vitest";
import { isEnvelope, validatePush } from "./validate";

const envelope = { v: 1, epk: btoa("e".repeat(32)), box: btoa("b".repeat(40)) };
const token = "ab".repeat(32);
const alert = {
  token, environment: "development", topic: "co.caffeinatedcode.hermes.dev", push_type: "alert", priority: 10,
  collapse_id: "req-1", expiration: 1_800_000_000,
  payload: {
    aps: { alert: { title: "Hermes needs your OK", body: "Open Hermes to see it." }, "mutable-content": 1,
           category: "APPROVAL", "interruption-level": "time-sensitive", "relevance-score": 1, sound: "default" },
    hermes: envelope,
  },
};

describe("validatePush", () => {
  test("accepts a sealed alert, a withdraw and a Live Activity update", () => {
    expect(validatePush(alert).ok).toBe(true);
    expect(validatePush({ token, environment: "production", topic: "co.caffeinatedcode.hermes", push_type: "background",
      priority: 5, payload: { aps: { "content-available": 1 }, hermes: envelope } }).ok).toBe(true);
    expect(validatePush({ token, environment: "production", topic: "co.caffeinatedcode.hermes.push-type.liveactivity",
      push_type: "liveactivity", priority: 10, payload: { aps: { timestamp: 1, event: "update",
        "content-state": { phase: "needsYou", sealed: envelope }, alert: { title: "Hermes needs your OK",
        body: "Open Hermes to answer." }, sound: "default" } } }).ok).toBe(true);
  });

  test("accepts the Memory ask and the Board's card notices", () => {
    const kinds: [string, string, string][] = [
      ["Hermes wants to remember something", "MEMORY", "active"],
      ["A card needs you", "CARD", "time-sensitive"],
      ["A card is ready for review", "BOARD", "active"],
      ["A card stopped", "BOARD", "active"],
      ["A card is done", "BOARD", "passive"],
    ];
    for (const [title, category, level] of kinds) {
      const push = structuredClone(alert) as any;
      push.payload.aps.alert.title = title;
      push.payload.aps.category = category;
      push.payload.aps["interruption-level"] = level;
      expect(validatePush(push).ok).toBe(true);
    }
    const task = structuredClone(alert) as any;
    task.payload.aps.alert.title = "A task is blocked";
    expect(validatePush(task).ok).toBe(false);
  });

  test("refuses readable content", () => {
    const leak = structuredClone(alert);
    leak.payload.aps.alert.title = "Run rm -rf ./build on Home Server?";
    expect(validatePush(leak)).toEqual({ ok: false, error: "aps.alert.title must be a kind-only title" });
    const subtitle = structuredClone(alert) as any;
    subtitle.payload.aps.alert.subtitle = "Disk cleanup";
    expect(validatePush(subtitle).ok).toBe(false);
    const plain = structuredClone(alert) as any;
    plain.payload.hermes = { v: 1, epk: "x", box: "y", text: "hello" };
    expect(validatePush(plain).ok).toBe(false);
    const extra = structuredClone(alert) as any;
    extra.payload.note = "secret";
    expect(validatePush(extra).ok).toBe(false);
    const live = { token, environment: "production", topic: "co.caffeinatedcode.hermes.push-type.liveactivity",
      push_type: "liveactivity", payload: { aps: { timestamp: 1, event: "update",
        "content-state": { phase: "working", step: "Running rm -rf", sealed: envelope } } } };
    expect(validatePush(live).ok).toBe(false);
  });

  test("refuses other apps, bad tokens, oversized payloads", () => {
    expect(validatePush({ ...alert, topic: "com.example.app" }).ok).toBe(false);
    expect(validatePush({ ...alert, topic: "co.caffeinatedcode.hermes.push-type.liveactivity" }).ok).toBe(false);
    expect(validatePush({ ...alert, token: "zz" }).ok).toBe(false);
    expect(validatePush({ ...alert, collapse_id: "x".repeat(65) }).ok).toBe(false);
    const big = structuredClone(alert) as any;
    big.payload.hermes.box = btoa("b".repeat(4000));
    expect(validatePush(big)).toMatchObject({ ok: false });
    expect(validatePush({ ...alert, push_type: "background", priority: 10 }).ok).toBe(false);
    expect(validatePush({ ...alert, environment: "staging" }).ok).toBe(false);
  });

  test("accepts a push-to-start Live Activity that carries ids only", () => {
    const start = () => ({
      token, environment: "production", topic: "co.caffeinatedcode.hermes.push-type.liveactivity",
      push_type: "liveactivity", priority: 10, payload: { aps: {
        timestamp: 1, event: "start", "content-state": { phase: "working", sealed: envelope },
        "attributes-type": "TurnActivityAttributes",
        attributes: { gatewayID: "6F1C2A4E-1B2C-4D5E-8F90-0A1B2C3D4E5F", gatewayName: "", sessionID: "", chatTitle: "",
                      kind: "board", cardID: "t_1a2b", projectID: "p_9" },
        alert: { title: { "loc-key": "A Bot picked up a card" }, body: { "loc-key": "Open Hermes to see it." } },
        "stale-date": 900, "relevance-score": 50 } } }) as any;
    expect(validatePush(start()).ok).toBe(true);
    const refused: ((push: any) => void)[] = [
      (p) => { p.payload.aps.attributes.chatTitle = "Rotate the keys"; },
      (p) => { p.payload.aps.attributes.gatewayName = "Home Server"; },
      (p) => { p.payload.aps.attributes.title = "Rotate the keys"; },
      (p) => { p.payload.aps.attributes.gatewayID = "home"; },
      (p) => { p.payload.aps.attributes.kind = "turn"; },
      (p) => { p.payload.aps.attributes.cardID = "a card with words"; },
      (p) => { p.payload.aps["attributes-type"] = "OtherAttributes"; },
      (p) => { p.payload.aps.alert = { title: "A Bot picked up a card", body: "Open Hermes to see it." }; },
      (p) => { p.payload.aps.alert.title["loc-key"] = "Ada picked up Rotate the keys"; },
      (p) => { p.payload.aps.alert.title["loc-args"] = ["Ada"]; },
      (p) => { delete p.payload.aps.alert; },
      (p) => { p.payload.aps["content-state"].step = "Running rm -rf"; },
      (p) => { p.payload.aps.event = "begin"; },
    ];
    for (const change of refused) {
      const push = start();
      change(push);
      expect(validatePush(push).ok).toBe(false);
    }
  });

  test("accepts a badge-only alert and nothing more", () => {
    const badge = { token, environment: "production", topic: "co.caffeinatedcode.hermes", push_type: "alert",
      priority: 5, collapse_id: "badge", expiration: 1_800_000_000, payload: { aps: { badge: 3 } } };
    expect(validatePush(badge).ok).toBe(true);
    expect(validatePush({ ...badge, payload: { aps: { badge: 0 } } }).ok).toBe(true);
    expect(validatePush({ ...badge, payload: { aps: { badge: 9999 } } }).ok).toBe(true);
    // Shown at once, carrying an alert or a sealed notice: only the count rides without an envelope.
    expect(validatePush({ ...badge, priority: 10 })).toEqual({ ok: false, error: "a badge-only alert uses priority 5" });
    expect(validatePush({ ...badge, priority: undefined }).ok).toBe(false);
    const withAlert = structuredClone(alert) as any;
    withAlert.payload.aps.badge = 3;
    expect(validatePush(withAlert).ok).toBe(false);
    withAlert.priority = 5;
    expect(validatePush(withAlert).ok).toBe(false);
    expect(validatePush({ ...badge, payload: { aps: { badge: 3, alert: { title: "Hermes replied",
      body: "Open Hermes to see it." } } } }).ok).toBe(false);
    expect(validatePush({ ...badge, payload: { aps: { badge: 3 }, hermes: envelope } }).ok).toBe(false);
    expect(validatePush({ ...badge, payload: { aps: { badge: 3, sound: "default" } } }).ok).toBe(false);
    expect(validatePush({ ...badge, payload: { aps: { badge: 3, "content-available": 1 } } }).ok).toBe(false);
    expect(validatePush({ ...badge, payload: { aps: { badge: 3 }, note: "secret" } }).ok).toBe(false);
    for (const bad of [-1, 2.5, "3", 10_000, null, Number.NaN, true]) {
      expect(validatePush({ ...badge, payload: { aps: { badge: bad } } })).toMatchObject({ ok: false });
    }
    // Background pushes and Live Activities never carry a badge.
    expect(validatePush({ ...badge, push_type: "background", payload: { aps: { badge: 3 } } }).ok).toBe(false);
    expect(validatePush({ ...badge, push_type: "background",
      payload: { aps: { "content-available": 1, badge: 3 }, hermes: envelope } }).ok).toBe(false);
    expect(validatePush({ token, environment: "production", topic: "co.caffeinatedcode.hermes.push-type.liveactivity",
      push_type: "liveactivity", priority: 5, payload: { aps: { timestamp: 1, event: "update", badge: 3,
        "content-state": { phase: "working", sealed: envelope } } } }).ok).toBe(false);
  });

  test("envelopes", () => {
    expect(isEnvelope(envelope)).toBe(true);
    expect(isEnvelope({ ...envelope, v: 2 })).toBe(false);
    expect(isEnvelope({ v: 1, epk: btoa("short"), box: envelope.box })).toBe(false);
  });
});
