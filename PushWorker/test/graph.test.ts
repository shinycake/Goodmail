import { createExecutionContext, env, waitOnExecutionContext } from "cloudflare:test";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { signerFor } from "../src/apns";
import { Alerts } from "../src/fallback";
import { handledPushes } from "../src/handled";
import worker, { type Env } from "../src/index";
import { verifiedSubscription } from "../src/graph";
import { GRAPH_API, MICROSOFT_TOKEN_URL, OutlookGrants } from "../src/outlook";
import { OutlookAlerts, RETRY_DELAYS_MS } from "../src/outlook-alerts";
import { timer } from "../src/timer";
import { generateApnsKey } from "./keys";
import { noteTimeLimit, requestsWithoutTimeLimit } from "./time-limits";

const SUBSCRIPTION = "0f8fad5b-d9cb-469f-a165-70867728950e";
const OTHER_SUBSCRIPTION = "7c9e6679-7425-40de-944b-e07fc1f90ae7";
const CLIENT_STATE = "c".repeat(64);
const ACCOUNT = "3F2504E0-4F89-11D3-9A0C-0305E82C3301";
const DEVICE = "a".repeat(64);

let testEnv: Env;
let apnsCalls: { url: string; body: unknown; type: string | null }[];
let apnsStatus: number;
/** The fake mailbox's messages by ID, as Graph answers `$select=subject,from,isRead,parentFolderId,receivedDateTime`. */
let messages: Map<string, Record<string, unknown>>;
let refreshes: string[];
/** The refresh token Microsoft hands out for one refreshed with `token`. */
let rotated: (token: string) => string;
/** A refresh with this token that Microsoft answers only once `until` settles. */
let slow: { token: string; until: Promise<void> } | undefined;
/** Refresh tokens Microsoft no longer honors. */
let revoked: Set<string>;
/** Whether sending an alert to APNs fails before any answer, as on a network error. */
let alertsThrow: boolean;
/** How many more alerts APNs answers with a 500 before it takes them. */
let alertsRefused: number;
/** How many more times Graph fails to hand a message over. */
let messagesUnreadable: number;
/** The time by the clock `OutlookAlerts` is given, and how much of it reading a message takes. */
let clock: number;
let readingTakes: number;

const APP_TOKEN = "M.app-refresh-token";

function message(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    subject: "Lunch?",
    from: { emailAddress: { name: "Dana Levi", address: "dana@example.com" } },
    isRead: false,
    parentFolderId: "inbox-id",
    receivedDateTime: "2026-11-16T18:00:00Z",
    ...overrides,
  };
}

beforeAll(async () => {
  testEnv = { ...env, APNS_PRIVATE_KEY: (await generateApnsKey()).pem };
});

beforeEach(async () => {
  handledPushes.clear();
  await env.DB.prepare("DELETE FROM graph_subscriptions").run();
  await env.DB.prepare("DELETE FROM graph_grants").run();
  apnsCalls = [];
  apnsStatus = 200;
  messages = new Map([["m1", message()]]);
  refreshes = [];
  rotated = () => "M.rotated";
  slow = undefined;
  revoked = new Set();
  alertsThrow = false;
  alertsRefused = 0;
  messagesUnreadable = 0;
  clock = 1_800_000_000_000;
  readingTakes = 0;
  vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
    noteTimeLimit(input, init);
    const request = new Request(input, init);
    if (request.url === MICROSOFT_TOKEN_URL) {
      const token = String((await request.formData()).get("refresh_token"));
      refreshes.push(token);
      if (!token.startsWith("M.")) return Response.json({ error: "invalid_grant" }, { status: 400 });
      if (slow?.token === token) await slow.until;
      if (revoked.has(token)) return Response.json({ error: "invalid_grant" }, { status: 400 });
      return Response.json({ access_token: "eyJ.access", expires_in: 3599, refresh_token: rotated(token) });
    }
    if (request.url.startsWith(`${GRAPH_API}/me/mailFolders/inbox`)) return Response.json({ id: "inbox-id" });
    if (request.url.startsWith(`${GRAPH_API}/me/messages/`)) {
      clock += readingTakes;
      if (messagesUnreadable-- > 0) return new Response(null, { status: 503 });
      const id = decodeURIComponent(new URL(request.url).pathname.split("/").pop() ?? "");
      const found = messages.get(id);
      return found ? Response.json(found) : Response.json({ error: { code: "ErrorItemNotFound" } }, { status: 404 });
    }
    if (!request.url.includes("push.apple.com")) throw new Error(`unexpected fetch ${request.url}`);
    if (alertsThrow && request.headers.get("apns-push-type") === "alert") throw new TypeError("Network connection lost");
    apnsCalls.push({ url: request.url, body: await request.json(), type: request.headers.get("apns-push-type") });
    if (request.headers.get("apns-push-type") === "alert" && alertsRefused-- > 0) return new Response(null, { status: 500 });
    return new Response(apnsStatus === 410 ? JSON.stringify({ reason: "Unregistered" }) : null, { status: apnsStatus });
  });
});

afterEach(() => {
  expect(requestsWithoutTimeLimit()).toEqual([]);
  vi.restoreAllMocks();
});

async function send(request: Request): Promise<Response> {
  const context = createExecutionContext();
  const response = await worker.fetch(request, testEnv, context);
  await waitOnExecutionContext(context);
  return response;
}

function subscriptions(method: "POST" | "DELETE", body: Record<string, unknown>): Promise<Response> {
  return send(new Request("https://push.example.test/v1/graph/subscriptions", { method, body: JSON.stringify(body) }));
}

function registration(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    subscriptionId: SUBSCRIPTION,
    clientState: CLIENT_STATE,
    account: ACCOUNT,
    deviceToken: DEVICE,
    environment: "sandbox",
    expiresAt: Date.now() + 3_600_000,
    ...overrides,
  };
}

function notify(...notifications: Record<string, unknown>[]): Promise<Response> {
  return send(
    new Request("https://push.example.test/v1/graph", { method: "POST", body: JSON.stringify({ value: notifications }) }),
  );
}

function grant(refreshToken = APP_TOKEN, clientState = CLIENT_STATE): Promise<Response> {
  return send(
    new Request("https://push.example.test/v1/graph/grants", {
      method: "POST",
      body: JSON.stringify({ subscriptionId: SUBSCRIPTION, clientState, refreshToken }),
    }),
  );
}

/** A subscription with the app's token, ready for notifications. */
async function subscribed() {
  await subscriptions("POST", registration());
  expect((await grant()).status).toBe(204);
  refreshes = [];
}

function created(id: string, clientState = CLIENT_STATE, changeType = "created"): Record<string, unknown> {
  return { subscriptionId: SUBSCRIPTION, clientState, changeType, resourceData: { id } };
}

async function stored() {
  const { results } = await env.DB.prepare("SELECT * FROM graph_subscriptions ORDER BY subscription_id").all();
  return results;
}

describe("Graph validation", () => {
  it("echoes the validation token as plain text", async () => {
    const response = await send(
      new Request("https://push.example.test/v1/graph?validationToken=Validation%3A%20Testing", { method: "POST" }),
    );
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toBe("text/plain");
    expect(await response.text()).toBe("Validation: Testing");
  });
});

describe("Graph subscription registration", () => {
  it("stores the hash of the clientState, never the clientState", async () => {
    expect((await subscriptions("POST", registration())).status).toBe(204);
    const rows = await stored();
    expect(rows).toMatchObject([{ subscription_id: SUBSCRIPTION, account: ACCOUNT, device_token: DEVICE }]);
    expect(JSON.stringify(rows)).not.toContain(CLIENT_STATE);
  });

  it("renews with the same clientState, and refuses another", async () => {
    await subscriptions("POST", registration());
    const later = Date.now() + 7_200_000;
    expect((await subscriptions("POST", registration({ expiresAt: later }))).status).toBe(204);
    const stolen = registration({ clientState: "d".repeat(64), deviceToken: "b".repeat(64) });
    expect((await subscriptions("POST", stolen)).status).toBe(403);
    expect(await stored()).toMatchObject([{ device_token: DEVICE, expires_at: later }]);
  });

  it("drops subscriptions more than a day past expiry", async () => {
    await subscriptions("POST", registration({ subscriptionId: OTHER_SUBSCRIPTION, expiresAt: Date.now() - 2 * 86_400_000 }));
    await subscriptions("POST", registration());
    expect(await stored()).toMatchObject([{ subscription_id: SUBSCRIPTION }]);
  });

  it("unregisters only with the right clientState", async () => {
    await subscriptions("POST", registration());
    await subscriptions("DELETE", { subscriptionId: SUBSCRIPTION, clientState: "d".repeat(64) });
    expect(await stored()).toHaveLength(1);
    expect((await subscriptions("DELETE", { subscriptionId: SUBSCRIPTION, clientState: CLIENT_STATE })).status).toBe(204);
    expect(await stored()).toHaveLength(0);
  });

  it("rejects malformed registrations", async () => {
    for (const bad of [
      { subscriptionId: "not-a-guid" },
      { clientState: "short" },
      { account: "has spaces" },
      { deviceToken: "xyz" },
      { environment: "staging" },
      { expiresAt: "tomorrow" },
    ]) {
      expect((await subscriptions("POST", registration(bad))).status).toBe(400);
    }
    expect(await stored()).toHaveLength(0);
  });
});

describe("a Graph subscription's watch token", () => {
  const WATCH = "c".repeat(64);

  it("is stored with the subscription, and cleared by a renewal without it", async () => {
    expect((await subscriptions("POST", registration({ watchToken: WATCH }))).status).toBe(204);
    expect(await stored()).toMatchObject([{ watch_token: WATCH }]);
    expect((await verifiedSubscription(env.DB, SUBSCRIPTION, CLIENT_STATE))?.device).toEqual({
      token: DEVICE,
      environment: "sandbox",
      watchToken: WATCH,
    });

    await subscriptions("POST", registration());
    expect(await stored()).toMatchObject([{ watch_token: null }]);
  });

  it("is refused when it isn't a token", async () => {
    expect((await subscriptions("POST", registration({ watchToken: 42 }))).status).toBe(400);
    expect(await stored()).toHaveLength(0);
  });
});

describe("Outlook grants", () => {
  it("stores the app's token sealed, for the account of the subscription its clientState proves", async () => {
    await subscriptions("POST", registration());
    expect((await grant()).status).toBe(204);
    const row = await env.DB.prepare("SELECT * FROM graph_grants").first<Record<string, string>>();
    expect(row?.account).toBe(ACCOUNT);
    expect(JSON.stringify(row)).not.toContain(APP_TOKEN);
    expect(JSON.stringify(row).toLowerCase()).not.toContain("outlook.com");
  });

  it("answers a token it already holds without asking Microsoft", async () => {
    await subscribed();
    expect((await grant()).status).toBe(204);
    expect(refreshes).toEqual([]);
  });

  it("refuses a token for a subscription that isn't the caller's, or one Microsoft refuses", async () => {
    await subscriptions("POST", registration());
    expect((await grant(APP_TOKEN, "d".repeat(64))).status).toBe(403);
    expect((await grant("not-a-token")).status).toBe(401);
    expect(await env.DB.prepare("SELECT * FROM graph_grants").first()).toBeNull();
  });

  it("forgets the token when the account's last subscription goes", async () => {
    await subscribed();
    await subscriptions("DELETE", { subscriptionId: SUBSCRIPTION, clientState: CLIENT_STATE });
    expect(await env.DB.prepare("SELECT * FROM graph_grants").first()).toBeNull();
  });
});

describe("Graph notifications", () => {
  it("sends one alert per subscription in a batch, with the newest email's sender and subject", async () => {
    await subscribed();
    messages.set("m2", message({ subject: "Earlier", receivedDateTime: "2026-11-16T17:00:00Z" }));
    expect((await notify(created("m1"), created("m2"))).status).toBe(202);
    expect(apnsCalls).toHaveLength(1);
    expect(apnsCalls[0]?.url).toBe(`https://api.sandbox.push.apple.com/3/device/${DEVICE}`);
    expect(apnsCalls[0]?.body).toEqual({
      aps: { alert: { title: "Dana Levi", body: "Lunch?" }, sound: "default", "mutable-content": 1 },
      accountID: ACCOUNT,
      alert: expect.stringMatching(/^[0-9a-f-]{36}$/),
    });
  });

  it("alerts for mail sent to oneself that lands unread in the Inbox, as Apple Mail does", async () => {
    await subscribed();
    messages.set("own", message({ from: { emailAddress: { name: "Me", address: "me@outlook.com" } } }));
    await notify(created("own"));
    expect(apnsCalls).toHaveLength(1);
    expect(apnsCalls[0]?.body).toMatchObject({ aps: { alert: { title: "Me" } } });
  });

  it("stays quiet for mail already read, moved out of the Inbox, or gone", async () => {
    await subscribed();
    messages.set("read", message({ isRead: true }));
    messages.set("moved", message({ parentFolderId: "archive-id" }));
    await notify(created("read"), created("moved"), created("gone"));
    expect(apnsCalls).toHaveLength(0);
  });

  it("tells the device to take down alerts when mail was read, moved or deleted, and alerts for none of it", async () => {
    await subscribed();
    await notify(created("m1", CLIENT_STATE, "updated"), created("gone", CLIENT_STATE, "deleted"));
    expect(apnsCalls).toEqual([
      {
        url: `https://api.sandbox.push.apple.com/3/device/${DEVICE}`,
        body: { aps: { "content-available": 1 }, accountID: ACCOUNT, handled: 1 },
        type: "background",
      },
    ]);
  });

  it("alerts only for created mail, since Graph also reports changes to mail that just arrived", async () => {
    await subscribed();
    await notify(created("m1"), created("m1", CLIENT_STATE, "updated"));
    expect(apnsCalls.map((call) => call.type)).toEqual(["alert"]);
  });

  it("sends nothing for an account whose token it doesn't hold, since it can't read the mail", async () => {
    await subscriptions("POST", registration());
    await notify(created("m1"));
    expect(apnsCalls).toHaveLength(0);
  });

  it("keeps the newest refresh token Microsoft hands out", async () => {
    await subscribed();
    await notify(created("m1"));
    // The grant's own refresh already handed out a newer one, which the notification used.
    expect(refreshes).toEqual(["M.rotated"]);
    const { OutlookGrants } = await import("../src/outlook");
    expect((await new OutlookGrants(env.DB, testEnv.EMAIL_HMAC_SECRET).grant(ACCOUNT))?.refreshToken).toBe("M.rotated");
  });

  it("refreshes the account's token once for a batch that names each of its devices' subscriptions", async () => {
    await subscribed();
    const OTHER_DEVICE = "b".repeat(64);
    await subscriptions("POST", registration({ subscriptionId: OTHER_SUBSCRIPTION, deviceToken: OTHER_DEVICE }));
    await notify(created("m1"), { ...created("m1"), subscriptionId: OTHER_SUBSCRIPTION });
    expect(refreshes).toEqual(["M.rotated"]);
    expect(apnsCalls.map((call) => call.url.split("/").pop()).sort()).toEqual([DEVICE, OTHER_DEVICE]);
  });

  it("keeps a token the app sends while an older one is being refreshed", async () => {
    rotated = (token) => `${token}+1`;
    await subscribed();
    const gate = Promise.withResolvers<void>();
    slow = { token: `${APP_TOKEN}+1`, until: gate.promise };
    const notified = notify(created("m1"));
    await vi.waitUntil(() => refreshes.includes(`${APP_TOKEN}+1`));
    // Signed in again while the notification's refresh was under way.
    expect((await grant("M.signed-in-again")).status).toBe(204);
    gate.resolve();
    await notified;
    const { OutlookGrants } = await import("../src/outlook");
    const grants = new OutlookGrants(env.DB, testEnv.EMAIL_HMAC_SECRET);
    expect((await grants.grant(ACCOUNT))?.refreshToken).toBe("M.signed-in-again+1");
    expect(await grants.holds(ACCOUNT, "M.signed-in-again")).toBe(true);
    // The next notification reads with the new sign-in, not an access token from the old one.
    refreshes = [];
    await notify(created("m1"));
    expect(refreshes).toEqual(["M.signed-in-again+1"]);
  });

  it("keeps a new sign-in when Microsoft refuses the one it replaced", async () => {
    rotated = (token) => `${token}+1`;
    await subscribed();
    const gate = Promise.withResolvers<void>();
    slow = { token: `${APP_TOKEN}+1`, until: gate.promise };
    revoked.add(`${APP_TOKEN}+1`);
    const notified = notify(created("m1"));
    await vi.waitUntil(() => refreshes.includes(`${APP_TOKEN}+1`));
    expect((await grant("M.signed-in-again")).status).toBe(204);
    gate.resolve();
    await notified;
    const { OutlookGrants } = await import("../src/outlook");
    expect((await new OutlookGrants(env.DB, testEnv.EMAIL_HMAC_SECRET).grant(ACCOUNT))?.refreshToken).toBe(
      "M.signed-in-again+1",
    );
  });

  it("keeps the refresh token a parallel refresh stored first", async () => {
    await subscribed();
    const { OutlookGrants } = await import("../src/outlook");
    const grants = new OutlookGrants(env.DB, testEnv.EMAIL_HMAC_SECRET);
    const refreshed = await grants.grant(ACCOUNT);
    await grants.rotate(ACCOUNT, refreshed!, "M.first");
    await grants.rotate(ACCOUNT, refreshed!, "M.second");
    expect((await grants.grant(ACCOUNT))?.refreshToken).toBe("M.first");
  });

  it("ignores a notification with the wrong clientState or an unknown subscription", async () => {
    await subscribed();
    await notify(
      { subscriptionId: SUBSCRIPTION, clientState: "d".repeat(64) },
      { subscriptionId: OTHER_SUBSCRIPTION, clientState: CLIENT_STATE },
    );
    expect(apnsCalls).toHaveLength(0);
  });

  it("acknowledges a malformed body without sending", async () => {
    await subscriptions("POST", registration());
    const response = await send(new Request("https://push.example.test/v1/graph", { method: "POST", body: "nope" }));
    expect(response.status).toBe(202);
    expect(apnsCalls).toHaveLength(0);
  });

  it("removes a token APNs reports as gone", async () => {
    await subscribed();
    apnsStatus = 410;
    await notify(created("m1"));
    expect(await stored()).toHaveLength(0);
  });
});

describe("trying a Graph notification's mail again", () => {
  const WATCH = "e".repeat(64);

  /**
   * Alerts the subscription's device for what a batch named. Each wait between tries is recorded and passes at once
   * by the clock, with `meanwhile` happening in it. A watch's own wait for its iPhone never ends here.
   */
  async function alert(created: string[], changed = false, meanwhile: () => void = () => {}): Promise<number[]> {
    const waits: number[] = [];
    const tries = new OutlookAlerts(
      async (ms) => {
        waits.push(ms);
        clock += ms;
        meanwhile();
      },
      () => clock,
    );
    const subscription = await verifiedSubscription(env.DB, SUBSCRIPTION, CLIENT_STATE);
    const grants = new OutlookGrants(env.DB, testEnv.EMAIL_HMAC_SECRET);
    const topics = { app: testEnv.APNS_TOPIC, watch: testEnv.APNS_WATCH_TOPIC };
    const never = () => new Promise<void>(() => {});
    const alerts = new Alerts(env.DB, signerFor(testEnv), topics, testEnv.EMAIL_HMAC_SECRET, () => {}, never);
    await tries.alert(testEnv, alerts, grants, subscription!, { created, changed });
    return waits;
  }

  it("alerts at once when the mail can be read and APNs takes the alert", async () => {
    await subscribed();
    expect(await alert(["m1"])).toEqual([]);
    expect(apnsCalls.map((call) => call.type)).toEqual(["alert"]);
  });

  it("sends the alert again when APNs didn't take it, as the same alert, and stops once it did", async () => {
    await subscribed();
    alertsRefused = 1;
    expect(await alert(["m1"])).toEqual(RETRY_DELAYS_MS.slice(0, 1));
    expect(apnsCalls.map((call) => call.type)).toEqual(["alert", "alert"]);
    const ids = apnsCalls.map((call) => (call.body as { alert: string }).alert);
    expect(ids[1]).toBe(ids[0]);
  });

  it("sends the alert again when the send broke off before APNs answered", async () => {
    await subscribed();
    alertsThrow = true;
    const waits = await alert(["m1"], false, () => (alertsThrow = false));
    expect(waits).toEqual(RETRY_DELAYS_MS.slice(0, 1));
    expect(apnsCalls.map((call) => call.type)).toEqual(["alert"]);
  });

  it("reads the mail again when Graph couldn't hand it over yet", async () => {
    await subscribed();
    messagesUnreadable = 1;
    expect(await alert(["m1"])).toEqual(RETRY_DELAYS_MS.slice(0, 1));
    expect(apnsCalls.map((call) => call.type)).toEqual(["alert"]);
  });

  it("doesn't send the alert again for mail read meanwhile", async () => {
    await subscribed();
    alertsRefused = 1;
    const waits = await alert(["m1"], false, () => messages.set("m1", message({ isRead: true })));
    expect(waits).toHaveLength(1);
    expect(apnsCalls.map((call) => call.type)).toEqual(["alert"]);
  });

  it("tells the device to take down alerts before it tries again, when other mail changed, and gives up after its last try", async () => {
    await subscribed();
    alertsRefused = Infinity;
    expect(await alert(["m1"], true)).toEqual(RETRY_DELAYS_MS);
    expect(apnsCalls.map((call) => call.type)).toEqual(["alert", "background", "alert", "alert"]);
  });

  it("gives up on mail Graph never hands over, with no alert", async () => {
    await subscribed();
    messagesUnreadable = Infinity;
    expect(await alert(["m1"])).toEqual(RETRY_DELAYS_MS);
    expect(apnsCalls).toEqual([]);
  });

  it("tells the device to take down alerts without waiting when the batch named no new mail", async () => {
    await subscribed();
    expect(await alert([], true)).toEqual([]);
    expect(apnsCalls.map((call) => call.type)).toEqual(["background"]);
  });

  it("makes no try it might not finish in the time a Worker has after it answered", async () => {
    await subscribed();
    messagesUnreadable = Infinity;
    // Two tries this slow leave less than a wait and a try at its slowest.
    readingTakes = 9_000;
    expect(await alert(["m1"])).toEqual(RETRY_DELAYS_MS.slice(0, 1));
  });

  for (const seconds of [1, 4]) {
    it(`makes every try for a device with a watch that it makes for one without, with tries of ${seconds} s`, async () => {
      await subscriptions("POST", registration({ watchToken: WATCH }));
      expect((await grant()).status).toBe(204);
      readingTakes = seconds * 1_000;
      // No try is given up to keep time for the watch's copy: a try skipped loses the alert on both for certain.
      for (const failing of ["reading", "sending"]) {
        messagesUnreadable = failing === "reading" ? Infinity : 0;
        alertsRefused = failing === "sending" ? Infinity : 0;
        await subscriptions("POST", registration({ watchToken: WATCH }));
        const withWatch = await alert(["m1"]);
        await subscriptions("POST", registration());
        expect(withWatch).toEqual(await alert(["m1"]));
        expect(withWatch).toEqual(RETRY_DELAYS_MS);
      }
    });
  }
});

describe("a Graph notification whose alert didn't go out at first", () => {
  /** The waits the Worker made, which pass at once here. */
  let waits: number[];

  beforeEach(() => {
    waits = [];
    vi.spyOn(timer, "wait").mockImplementation(async (ms) => {
      waits.push(ms);
    });
  });

  it("sends the alert again a moment later, after telling the device what else changed", async () => {
    await subscribed();
    alertsRefused = 1;
    expect((await notify(created("m1"), created("m2", CLIENT_STATE, "deleted"))).status).toBe(202);
    expect(apnsCalls.map((call) => call.type)).toEqual(["alert", "background", "alert"]);
    expect(waits).toEqual(RETRY_DELAYS_MS.slice(0, 1));
  });

  it("reads the mail again a moment later when Graph couldn't hand it over", async () => {
    await subscribed();
    messagesUnreadable = 1;
    expect((await notify(created("m1"))).status).toBe(202);
    expect(apnsCalls.map((call) => call.type)).toEqual(["alert"]);
    expect(apnsCalls[0]?.body).toMatchObject({ aps: { alert: { title: "Dana Levi", body: "Lunch?" } } });
    expect(waits).toEqual(RETRY_DELAYS_MS.slice(0, 1));
  });
});
