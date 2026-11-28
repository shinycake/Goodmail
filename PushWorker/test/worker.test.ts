import { createExecutionContext, env, waitOnExecutionContext } from "cloudflare:test";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { base64Decode } from "../src/encoding";
import { GMAIL_API, GOOGLE_TOKEN_URL, historyPosition } from "../src/gmail";
import { checkedThrough, claimAlert, LEASE_MS } from "../src/gmail-progress";
import { GOOGLE_JWKS_URL } from "../src/google";
import { GmailGrants } from "../src/grants";
import { handledPushes } from "../src/handled";
import worker, { type Env } from "../src/index";
import { accountId, devicesFor } from "../src/store";
import { APNS_TIMEOUT_MS } from "../src/time-limits";
import { timer } from "../src/timer";
import { generateApnsKey, generateGoogleKey, idTokenClaims, jwksResponse, signGoogleToken, type TestGoogleKey } from "./keys";
import { noteTimeLimit, requestsWithoutTimeLimit, timedOut } from "./time-limits";

const EMAIL = "someone@gmail.com";
const DEVICE = "a".repeat(64);
const OTHER_DEVICE = "b".repeat(64);

let google: TestGoogleKey;
let apnsPublicKey: CryptoKey;
let testEnv: Env;

interface ApnsCall {
  url: string;
  headers: Headers;
  body: unknown;
}
let apnsCalls: ApnsCall[];
/** What the fake APNs answers for a device token; 200 unless set. */
let apnsReplies: Map<string, Response>;
/** The fake mailbox: each email Gmail's history added to the Inbox, with the history ID it was added at. */
let mailbox: { id: string; addedAt: number; message: Record<string, unknown> }[];
/** The history IDs the fake Gmail was asked to list history from, in turn. */
let historyStarts: string[];
/** Answers for the next history requests, in turn; each is handed the mailbox's own answer to give or replace. */
let historyAnswers: ((mailbox: Response) => Promise<Response>)[];
/** The device tokens APNs can't be reached for: the connection breaks before any answer. */
let apnsUnreachable: Set<string>;
/** Answers for the next alerts the fake APNs is sent, in turn; without one it answers at once from `apnsReplies`. */
let apnsAnswers: (() => Promise<Response>)[];
/** The waits the Worker made, in turn. They pass at once, after whatever `whileWaiting` has happen in them. */
let waits: number[];
let whileWaiting: () => Promise<void>;

beforeAll(async () => {
  google = await generateGoogleKey("worker-test-key");
  const apns = await generateApnsKey();
  apnsPublicKey = apns.publicKey;
  testEnv = { ...env, APNS_PRIVATE_KEY: apns.pem };
});

beforeEach(async () => {
  await env.DB.batch([
    env.DB.prepare("DELETE FROM devices"),
    env.DB.prepare("DELETE FROM deliveries"),
    env.DB.prepare("DELETE FROM gmail_alert_leases"),
    env.DB.prepare("DELETE FROM graph_subscriptions"),
    env.DB.prepare("DELETE FROM gmail_grants"),
  ]);
  // The app's token for the account, so the relay can read what each notification brought.
  await new GmailGrants(env.DB, testEnv.EMAIL_HMAC_SECRET).store(
    await accountId(EMAIL, testEnv.EMAIL_HMAC_SECRET),
    "1//app-token",
    false,
    "1",
    0,
  );
  apnsCalls = [];
  apnsReplies = new Map();
  mailbox = [];
  historyStarts = [];
  historyAnswers = [];
  apnsAnswers = [];
  apnsUnreachable = new Set();
  waits = [];
  whileWaiting = async () => {};
  vi.spyOn(timer, "wait").mockImplementation(async (ms) => {
    waits.push(ms);
    await whileWaiting();
  });
  // The quiet pushes for changes that brought no mail are spaced 20 seconds apart (handled.test.ts covers them).
  vi.spyOn(handledPushes, "send").mockResolvedValue();
  vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
    noteTimeLimit(input, init);
    const request = new Request(input, init);
    const url = new URL(request.url);
    if (request.url === GOOGLE_JWKS_URL) return jwksResponse([google]);
    if (request.url === GOOGLE_TOKEN_URL) return Response.json({ access_token: "ya29.app", expires_in: 3599 });
    if (request.url.startsWith(`${GMAIL_API}/history`)) {
      const start = url.searchParams.get("startHistoryId") ?? "";
      historyStarts.push(start);
      const added = mailbox.filter((mail) => mail.addedAt > Number(start));
      const listed = Response.json({
        history: added.map((mail) => ({ id: String(mail.addedAt), messagesAdded: [{ message: { id: mail.id } }] })),
      });
      return historyAnswers.shift()?.(listed) ?? listed;
    }
    if (request.url.startsWith(`${GMAIL_API}/messages/`)) {
      const found = mailbox.find((mail) => mail.id === decodeURIComponent(url.pathname.split("/").pop() ?? ""));
      return found ? Response.json(found.message) : new Response(null, { status: 404 });
    }
    if (request.url.includes("push.apple.com")) {
      const token = request.url.split("/").pop() ?? "";
      if (apnsUnreachable.has(token)) throw new TypeError("Network connection lost");
      apnsCalls.push({ url: request.url, headers: request.headers, body: await request.json() });
      return (await apnsAnswers.shift()?.()) ?? apnsReplies.get(token)?.clone() ?? new Response(null, { status: 200 });
    }
    throw new Error(`unexpected fetch ${request.url}`);
  });
});

afterEach(() => {
  expect(requestsWithoutTimeLimit()).toEqual([]);
  vi.restoreAllMocks();
});

const now = () => Math.floor(Date.now() / 1000);

/** An unread email from Dana reaches the fake Inbox, added at `historyId`. */
function arrive(historyId: number, subject = "Lunch?") {
  const message = {
    id: `m${historyId}`,
    labelIds: ["INBOX", "UNREAD"],
    internalDate: "1800000000000",
    payload: { headers: [{ name: "From", value: '"Dana Levi" <dana@example.com>' }, { name: "Subject", value: subject }] },
  };
  mailbox.push({ id: message.id, addedAt: historyId, message });
}

/** An email in the fake Inbox is read, as on another device. */
function read(historyId: number) {
  const mail = mailbox.find((found) => found.addedAt === historyId);
  if (mail) mail.message.labelIds = ["INBOX"];
}

/** The history IDs of the notifications that alerted, in turn. */
const alerted = () => apnsCalls.map((call) => (call.body as { historyId: string }).historyId);

/** The subjects of the alerts APNs was sent, in turn, whatever it answered. */
const subjects = () => apnsCalls.map((call) => (call.body as { aps: { alert: { body: string } } }).aps.alert.body);

const account = () => accountId(EMAIL, testEnv.EMAIL_HMAC_SECRET);

/** The history ID the account is checked through. */
const checked = async () => Number(await checkedThrough(env.DB, await account()));

/** A request that took the lease on the alert for the email added at `historyId` and never came back. */
async function abandonLease(historyId: number) {
  expect((await claimAlert(env.DB, await account(), historyPosition(String(historyId)), Date.now())).kind).toBe("won");
}

/** As long passes as a lease lasts. */
async function leasesExpire() {
  await env.DB.prepare("UPDATE gmail_alert_leases SET at = at - ?1").bind(LEASE_MS).run();
}

/** An answer of the fake APNs that waits to be let through. */
function heldAnswer(status = 200) {
  const gate = Promise.withResolvers<void>();
  apnsAnswers.push(async () => {
    await gate.promise;
    return new Response(null, { status });
  });
  return { arrive: gate.resolve };
}

/** A listing of the fake mailbox's history that Gmail made when asked and hands over only when let through. */
function heldListing() {
  const gate = Promise.withResolvers<void>();
  historyAnswers.push(async (listed) => {
    await gate.promise;
    return listed;
  });
  return { arrive: gate.resolve };
}

/** Runs a request through the Worker, including the work it hands to `waitUntil`. */
async function send(request: Request): Promise<Response> {
  const context = createExecutionContext();
  const response = await worker.fetch(request, testEnv, context);
  await waitOnExecutionContext(context);
  return response;
}

async function idToken(email = EMAIL, audience = testEnv.GOOGLE_CLIENT_ID): Promise<string> {
  return signGoogleToken(google, idTokenClaims(email, audience, now()));
}

async function devicesRequest(method: "POST" | "DELETE", body: Record<string, unknown>): Promise<Response> {
  const request = new Request("https://push.example.test/v1/devices", { method, body: JSON.stringify(body) });
  return send(request);
}

async function register(deviceToken = DEVICE, environment = "sandbox", email = EMAIL): Promise<Response> {
  return devicesRequest("POST", { idToken: await idToken(email), deviceToken, environment });
}

async function pubSubPush(historyId: string | number, email = EMAIL, claims: Record<string, unknown> = {}) {
  return send(await pubSubPushRequest(historyId, email, claims));
}

async function pubSubPushRequest(historyId: string | number, email = EMAIL, claims: Record<string, unknown> = {}) {
  const token = await signGoogleToken(google, {
    ...idTokenClaims(testEnv.PUBSUB_SERVICE_ACCOUNT, testEnv.PUBSUB_AUDIENCE, now()),
    ...claims,
  });
  const data = btoa(JSON.stringify({ emailAddress: email, historyId }));
  const body = JSON.stringify({ message: { data, messageId: "1", publishTime: "2026-11-12T00:00:00Z" }, subscription: "s" });
  return new Request(testEnv.PUBSUB_AUDIENCE, {
    method: "POST",
    headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
    body,
  });
}

async function storedDevices() {
  const { results } = await env.DB.prepare("SELECT * FROM devices ORDER BY device_token").all();
  return results;
}

describe("device registration", () => {
  it("stores the HMAC of the address, never the address itself", async () => {
    expect((await register(DEVICE, "sandbox", "Someone@Gmail.com")).status).toBe(204);
    const rows = await storedDevices();
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      account: await accountId(EMAIL, testEnv.EMAIL_HMAC_SECRET),
      device_token: DEVICE,
      environment: "sandbox",
    });
    expect(JSON.stringify(rows).toLowerCase()).not.toContain("someone");
    expect(rows[0]?.account).toMatch(/^[0-9a-f]{64}$/);
  });

  it("updates the environment when the same device registers again", async () => {
    await register(DEVICE, "sandbox");
    await register(DEVICE, "production");
    expect(await storedDevices()).toMatchObject([{ device_token: DEVICE, environment: "production" }]);
  });

  it("unregisters a device", async () => {
    await register(DEVICE);
    await register(OTHER_DEVICE);
    const response = await devicesRequest("DELETE", { idToken: await idToken(), deviceToken: DEVICE });
    expect(response.status).toBe(204);
    expect(await storedDevices()).toMatchObject([{ device_token: OTHER_DEVICE }]);
  });

  it("rejects an ID token for another client", async () => {
    const response = await devicesRequest("POST", {
      idToken: await idToken(EMAIL, "another-client"),
      deviceToken: DEVICE,
      environment: "sandbox",
    });
    expect(response.status).toBe(401);
    expect(await storedDevices()).toHaveLength(0);
  });

  it("rejects a bad device token or environment", async () => {
    expect((await register("not-hex")).status).toBe(400);
    expect((await register(DEVICE, "staging")).status).toBe(400);
    expect(await storedDevices()).toHaveLength(0);
  });
});

describe("Pub/Sub push", () => {
  it("sends an alert with the email's sender and subject to APNs, with a signed provider token", async () => {
    await register(DEVICE, "sandbox");
    await register(OTHER_DEVICE, "production");
    arrive(4242);
    expect((await pubSubPush("4242")).status).toBe(204);

    expect(apnsCalls.map((call) => call.url).sort()).toEqual([
      `https://api.push.apple.com/3/device/${OTHER_DEVICE}`,
      `https://api.sandbox.push.apple.com/3/device/${DEVICE}`,
    ]);
    const call = apnsCalls[0] as ApnsCall;
    expect(call.headers.get("apns-push-type")).toBe("alert");
    expect(call.headers.get("apns-topic")).toBe("com.idanbirman.goodmail");
    expect(call.headers.get("apns-priority")).toBe("10");
    expect(call.body).toEqual({
      aps: { alert: { title: "Dana Levi", body: "Lunch?" }, sound: "default", "mutable-content": 1 },
      account: EMAIL,
      historyId: "4242",
      alert: expect.stringMatching(/^[0-9a-f-]{36}$/),
    });

    const jwt = /^bearer (.+)$/.exec(call.headers.get("authorization") ?? "")?.[1] ?? "";
    const [header, claims, signature] = jwt.split(".") as [string, string, string];
    const decode = (segment: string) => JSON.parse(new TextDecoder().decode(base64Decode(segment)));
    expect(decode(header)).toEqual({ alg: "ES256", kid: testEnv.APNS_KEY_ID });
    expect(decode(claims)).toEqual({ iss: testEnv.APNS_TEAM_ID, iat: expect.any(Number) });
    expect(Math.abs(decode(claims).iat - now())).toBeLessThan(5);
    const valid = await crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      apnsPublicKey,
      base64Decode(signature),
      new TextEncoder().encode(`${header}.${claims}`),
    );
    expect(valid).toBe(true);
  });

  it("accepts historyId as a JSON number, as Gmail may send it", async () => {
    await register();
    arrive(4242);
    await pubSubPush(4242);
    expect(alerted()).toEqual(["4242"]);
  });

  it("drops a duplicate delivery and a historyId that isn't newer", async () => {
    await register();
    arrive(100);
    await pubSubPush("100");
    await pubSubPush("100");
    await pubSubPush("99");
    arrive(101);
    await pubSubPush("101");
    expect(alerted()).toEqual(["100", "101"]);
    // Neither dropped notification looked at the mailbox.
    expect(historyStarts).toEqual(["1", "100"]);
  });

  it("compares history IDs numerically, not by string length", async () => {
    await register();
    arrive(999);
    await pubSubPush("999");
    arrive(1000);
    await pubSubPush("1000");
    expect(apnsCalls).toHaveLength(2);
  });

  it("alerts once for an email's burst of notifications, and for a second email seconds later", async () => {
    await register();
    arrive(40, "Welcome");
    await pubSubPush("40");
    await pubSubPush("41");
    await pubSubPush("42");
    arrive(43, "Your sign-in code");
    await pubSubPush("43");
    expect(alerted()).toEqual(["40", "43"]);
    expect(apnsCalls.map((call) => (call.body as { aps: { alert: { body: string } } }).aps.alert.body)).toEqual([
      "Welcome",
      "Your sign-in code",
    ]);
  });

  it("alerts once for an email the check before its own notification already found", async () => {
    await register();
    arrive(50, "Welcome");
    // The second email landed before the first notification's check, which reads the mailbox as it is by then.
    arrive(52, "Your sign-in code");
    await pubSubPush("50");
    await pubSubPush("52");
    await pubSubPush("53");
    expect(alerted()).toEqual(["50"]);
    expect(apnsCalls[0]?.body).toMatchObject({ aps: { alert: { body: "Your sign-in code" } } });
    // The account is checked through the email that alerted, so only the notification after it looked again.
    expect(historyStarts).toEqual(["1", "52"]);
  });

  it("alerts once when two notifications read the same new email at once", async () => {
    await register();
    arrive(60);
    const bothAsked = Promise.withResolvers<void>();
    const once = async (mailbox: Response) => {
      await bothAsked.promise;
      return mailbox;
    };
    historyAnswers.push(once, once);
    const pushes = [pubSubPush("60"), pubSubPush("61")];
    await vi.waitUntil(() => historyStarts.length === 2);
    // The one that lost waits for the other, whose alert is out and recorded within its first wait.
    whileWaiting = async () => void (await vi.waitUntil(async () => (await checked()) === 60));
    bothAsked.resolve();
    // Whichever alerted, the other waited a moment for it, then told the device something changed.
    expect((await Promise.all(pushes)).map((response) => response.status)).toEqual([204, 204]);
    expect(apnsCalls).toHaveLength(1);
    expect(handledPushes.send).toHaveBeenCalledTimes(1);
    await pubSubPush("62");
    expect(apnsCalls).toHaveLength(1);
  });

  it("sends the redelivery when the send failed while a later notification of the burst was handled", async () => {
    await register();
    arrive(70);
    const refusal = heldAnswer(503);
    const first = pubSubPush("70");
    await vi.waitUntil(() => apnsCalls.length === 1);
    // The email's label change, announced while its alert is on its way: whether the alert arrives isn't known yet, so
    // this notification is asked for again too.
    expect((await pubSubPush("71")).status).toBe(503);
    refusal.arrive();
    expect((await first).status).toBe(503);
    expect((await pubSubPush("70")).status).toBe(204);
    expect((await pubSubPush("71")).status).toBe(204);
    expect(alerted()).toEqual(["70", "70"]);
  });

  it("alerts once for an email whose alert is on its way while a newer email's alert fails", async () => {
    await register();
    await pubSubPush("59");
    arrive(60, "First");
    const slow = heldAnswer();
    const first = pubSubPush("60");
    await vi.waitUntil(() => apnsCalls.length === 1);
    // A second notification lists the mailbox while it holds only the first email, and gets the listing late.
    const stale = heldListing();
    const second = pubSubPush("61");
    await vi.waitUntil(() => historyStarts.length === 3);
    // A newer email arrives, and its alert fails.
    arrive(62, "Second");
    apnsAnswers.push(async () => new Response(null, { status: 503 }));
    expect((await pubSubPush("62")).status).toBe(503);
    // The stale listing's newest email is the first, whose alert is still on its way: it isn't sent a second time.
    stale.arrive();
    expect((await second).status).toBe(503);
    slow.arrive();
    expect((await first).status).toBe(204);
    expect(subjects()).toEqual(["First", "Second"]);
    // Pub/Sub delivers the other two again, and the newer email alerts.
    expect((await pubSubPush("61")).status).toBe(204);
    expect((await pubSubPush("62")).status).toBe(204);
    expect(subjects()).toEqual(["First", "Second", "Second"]);
  });

  it("alerts once for an email whose alert is on its way when a newer one was read after its alert failed", async () => {
    await register();
    await pubSubPush("59");
    arrive(60, "First");
    const slow = heldAnswer();
    const first = pubSubPush("60");
    await vi.waitUntil(() => apnsCalls.length === 1);
    arrive(62, "Second");
    apnsAnswers.push(async () => new Response(null, { status: 503 }));
    expect((await pubSubPush("62")).status).toBe(503);
    // The newer email is read elsewhere, so the next check finds the first email the newest to alert for.
    read(62);
    expect((await pubSubPush("63")).status).toBe(503);
    slow.arrive();
    expect((await first).status).toBe(204);
    expect((await pubSubPush("63")).status).toBe(204);
    expect((await pubSubPush("62")).status).toBe(204);
    expect(subjects()).toEqual(["First", "Second"]);
    expect(await checked()).toBe(63);
  });

  it("sends no alert for an older email a check listed before a newer one arrived and alerted", async () => {
    await register();
    arrive(60, "First");
    const stale = heldListing();
    const first = pubSubPush("61");
    await vi.waitUntil(() => historyStarts.length === 1);
    arrive(62, "Second");
    expect((await pubSubPush("62")).status).toBe(204);
    // The device catches up on the first email from the second's alert; the late check has nothing left to send, and
    // doesn't take the account back to where it read.
    stale.arrive();
    expect((await first).status).toBe(204);
    expect(subjects()).toEqual(["Second"]);
    expect(await checked()).toBe(62);
  });

  it("acknowledges every notification of an email's burst, though its alert takes longer than one wait", async () => {
    await register();
    arrive(60);
    const slow = heldAnswer();
    const first = pubSubPush("60");
    await vi.waitUntil(() => apnsCalls.length === 1);
    // APNs takes the alert while the two notifications behind it are in their second wait.
    whileWaiting = async () => {
      if (waits.length < 3) return;
      slow.arrive();
      await first;
    };
    const behind = await Promise.all([pubSubPush("61"), pubSubPush("62")]);
    expect(behind.map((response) => response.status)).toEqual([204, 204]);
    expect((await first).status).toBe(204);
    expect(apnsCalls).toHaveLength(1);
    expect(handledPushes.send).toHaveBeenCalledTimes(2);
  });

  it("asks for an email's notifications again while a request that died holds its alert, then alerts once", async () => {
    await register();
    arrive(90);
    await abandonLease(90);
    expect((await pubSubPush("90")).status).toBe(503);
    // It gave the request that holds the lease longer than a send can take before it asked Pub/Sub to come back.
    expect(waits).toEqual(Array.from({ length: (APNS_TIMEOUT_MS + 1_000) / 1_000 }, () => 1_000));
    expect((await pubSubPush("91")).status).toBe(503);
    expect(apnsCalls).toHaveLength(0);
    await leasesExpire();
    expect((await pubSubPush("90")).status).toBe(204);
    expect((await pubSubPush("91")).status).toBe(204);
    expect(alerted()).toEqual(["90"]);
  });

  it("asks for the notification again when the alert failed and its lease couldn't be given back", async () => {
    await register();
    arrive(92);
    apnsReplies.set(DEVICE, new Response(null, { status: 503 }));
    await env.DB.exec(
      "CREATE TRIGGER leases_fail BEFORE DELETE ON gmail_alert_leases BEGIN SELECT RAISE(ABORT, 'leases unavailable'); END",
    );
    try {
      expect((await pubSubPush("92")).status).toBe(503);
    } finally {
      await env.DB.exec("DROP TRIGGER leases_fail");
    }
    apnsReplies.clear();
    // The lease is still held, so the redelivery waits for it to run out before it sends.
    expect((await pubSubPush("92")).status).toBe(503);
    await leasesExpire();
    expect((await pubSubPush("92")).status).toBe(204);
    expect(alerted()).toEqual(["92", "92"]);
  });

  it("sends the alert again as the same alert, apart for iOS, when it went out and the account couldn't be moved on", async () => {
    await register();
    await pubSubPush("20");
    arrive(21);
    await env.DB.exec(
      "CREATE TRIGGER deliveries_fail BEFORE UPDATE ON deliveries BEGIN SELECT RAISE(ABORT, 'deliveries unavailable'); END",
    );
    try {
      expect((await pubSubPush("21")).status).toBe(503);
    } finally {
      await env.DB.exec("DROP TRIGGER deliveries_fail");
    }
    expect(alerted()).toEqual(["21"]);
    // The lease is still held, so the redelivery sends nothing until it has run out.
    expect((await pubSubPush("21")).status).toBe(503);
    expect(alerted()).toEqual(["21"]);
    await leasesExpire();
    expect((await pubSubPush("21")).status).toBe(204);
    expect(alerted()).toEqual(["21", "21"]);
    expect(await checked()).toBe(21);
    // One alert to the relay and the watch's fallback. Two to iOS, so the second shows quietly beside the first.
    const [first, second] = apnsCalls;
    expect((second!.body as { alert: string }).alert).toBe((first!.body as { alert: string }).alert);
    expect(second!.headers.get("apns-collapse-id")).not.toBe(first!.headers.get("apns-collapse-id"));
  });

  it("looks again from where it last could when Gmail couldn't be read, though a later notification came meanwhile", async () => {
    await register();
    await pubSubPush("10");
    arrive(11);
    // The notification for the new email, which Gmail answers with an error only after the next one was handled.
    const gmailAnswers = Promise.withResolvers<void>();
    historyAnswers.push(async () => {
      await gmailAnswers.promise;
      return new Response(null, { status: 500 });
    });
    const first = pubSubPush("12");
    await vi.waitUntil(() => historyStarts.length === 2);
    expect((await pubSubPush("13")).status).toBe(204);
    gmailAnswers.resolve();
    expect((await first).status).toBe(503);
    // Pub/Sub delivers the first again: the later one already alerted for its mail.
    expect((await pubSubPush("12")).status).toBe(204);
    expect(alerted()).toEqual(["13"]);
    expect(historyStarts).toEqual(["1", "10", "10"]);
  });

  it("records nothing for a notification Gmail couldn't be read for, so its redelivery is checked", async () => {
    await register();
    arrive(50);
    historyAnswers.push(async () => new Response(null, { status: 503 }));
    expect((await pubSubPush("50")).status).toBe(503);
    expect(apnsCalls).toHaveLength(0);
    expect((await pubSubPush("50")).status).toBe(204);
    expect(alerted()).toEqual(["50"]);
  });

  it("asks for a notification again when Gmail didn't answer in time, and alerts for the redelivery", async () => {
    await register();
    arrive(51);
    historyAnswers.push(async () => {
      throw timedOut();
    });
    expect((await pubSubPush("51")).status).toBe(503);
    expect((await pubSubPush("51")).status).toBe(204);
    expect(alerted()).toEqual(["51"]);
  });

  it("says in the log what came of each notification, naming the account by the start of its hash", async () => {
    const log = vi.spyOn(console, "log");
    await register();
    arrive(80);
    await pubSubPush("80");
    await pubSubPush("80");
    await pubSubPush("81");
    historyAnswers.push(async () => new Response(null, { status: 404 }));
    await pubSubPush("82");
    arrive(83);
    historyAnswers.push(async () => new Response(null, { status: 500 }));
    await pubSubPush("83");
    apnsReplies.set(DEVICE, new Response(null, { status: 500 }));
    await pubSubPush("83");
    await abandonLease(83);
    await pubSubPush("83");
    await leasesExpire();
    apnsReplies.set(DEVICE, Response.json({ reason: "Unregistered" }, { status: 410 }));
    await pubSubPush("83");
    await pubSubPush("84");
    const hash = (await account()).slice(0, 8);
    const outcomes = [
      "alerted",
      "alreadyChecked",
      "nothingNew",
      "behind",
      "unreadable",
      "undelivered",
      "beingAlerted",
      "devicesGone",
      "unwatched",
    ];
    expect(log.mock.calls.map(([line]) => line)).toEqual(
      outcomes.map(
        (outcome) => `Gmail notification for ${hash}: ${outcome}`,
      ),
    );
  });

  it("sends nothing for an account without devices, and starts its first device after what arrived meanwhile", async () => {
    await register(DEVICE, "sandbox", "other@gmail.com");
    arrive(5, "Before anyone watched");
    expect((await pubSubPush("5")).status).toBe(204);
    expect(apnsCalls).toHaveLength(0);
    expect(historyStarts).toEqual([]);
    await register();
    arrive(6, "Lunch?");
    await pubSubPush("7");
    expect(historyStarts).toEqual(["5"]);
    expect(subjects()).toEqual(["Lunch?"]);
  });

  it("removes a token APNs reports as gone (410)", async () => {
    await register(DEVICE);
    await register(OTHER_DEVICE);
    apnsReplies.set(DEVICE, Response.json({ reason: "Unregistered", timestamp: 1 }, { status: 410 }));
    arrive(7);
    await pubSubPush("7");
    expect(apnsCalls).toHaveLength(2);
    expect(await storedDevices()).toMatchObject([{ device_token: OTHER_DEVICE }]);
  });

  it("removes a token APNs reports as BadDeviceToken", async () => {
    await register(DEVICE);
    apnsReplies.set(DEVICE, Response.json({ reason: "BadDeviceToken" }, { status: 400 }));
    arrive(8);
    await pubSubPush("8");
    expect(await storedDevices()).toHaveLength(0);
  });

  it("is done with a notification whose every device is gone, holding nothing for the email", async () => {
    await register(DEVICE);
    await register(OTHER_DEVICE);
    for (const token of [DEVICE, OTHER_DEVICE]) apnsReplies.set(token, Response.json({ reason: "Unregistered" }, { status: 410 }));
    arrive(8);
    expect((await pubSubPush("8")).status).toBe(204);
    expect(await storedDevices()).toHaveLength(0);
    expect(await checked()).toBe(8);
    expect(await env.DB.prepare("SELECT * FROM gmail_alert_leases").first()).toBeNull();
  });

  it("keeps a token after other APNs failures", async () => {
    await register(DEVICE);
    apnsReplies.set(DEVICE, Response.json({ reason: "TooManyRequests" }, { status: 429 }));
    arrive(9);
    await pubSubPush("9");
    expect(await storedDevices()).toHaveLength(1);
  });

  it("asks for redelivery when every send fails, and sends the redelivery", async () => {
    await register(DEVICE);
    apnsReplies.set(DEVICE, new Response(null, { status: 503 }));
    arrive(20);
    expect((await pubSubPush("20")).status).toBe(503);
    apnsReplies.clear();
    expect((await pubSubPush("20")).status).toBe(204);
    expect(alerted()).toEqual(["20", "20"]);
    // Both tries are one alert to the relay and its watch fallback. To iOS they are two, so the second can't take
    // the place of the first, were that to have reached the iPhone after all.
    const ids = apnsCalls.map((call) => (call.body as { alert: string }).alert);
    const collapsed = apnsCalls.map((call) => call.headers.get("apns-collapse-id"));
    expect(ids[1]).toBe(ids[0]);
    expect(collapsed[1]).not.toBe(collapsed[0]);
  });

  it("asks for redelivery when signing or the connection to APNs breaks, and sends the redelivery", async () => {
    await register(DEVICE);
    arrive(21);
    const broken = { ...testEnv, APNS_PRIVATE_KEY: "not a key" };
    const push = await pubSubPushRequest("21");
    expect((await worker.fetch(push, broken, createExecutionContext())).status).toBe(503);
    expect((await pubSubPush("21")).status).toBe(204);
    expect(apnsCalls).toHaveLength(1);
  });

  it("is done with a notification when one device got the alert and the send to another broke off", async () => {
    await register(DEVICE);
    await register(OTHER_DEVICE);
    apnsUnreachable.add(DEVICE);
    arrive(22);
    expect((await pubSubPush("22")).status).toBe(204);
    apnsUnreachable.clear();
    // Nothing asks for the notification again, which would alert the device that has the alert a second time.
    expect((await pubSubPush("22")).status).toBe(204);
    expect(apnsCalls.map((call) => call.url.split("/").pop())).toEqual([OTHER_DEVICE]);
  });

  it("checks no further when the alert reached no device, so older pushes still drop", async () => {
    await register(DEVICE);
    arrive(30);
    await pubSubPush("30");
    arrive(31);
    apnsReplies.set(DEVICE, new Response(null, { status: 500 }));
    expect((await pubSubPush("31")).status).toBe(503);
    apnsReplies.clear();
    await pubSubPush("30");
    await pubSubPush("31");
    expect(alerted()).toEqual(["30", "31", "31"]);
  });

  it("is done with a notification when one device got the alert and another failed", async () => {
    await register(DEVICE);
    await register(OTHER_DEVICE);
    apnsReplies.set(DEVICE, new Response(null, { status: 500 }));
    arrive(40);
    expect((await pubSubPush("40")).status).toBe(204);
    await pubSubPush("40");
    expect(apnsCalls).toHaveLength(2);
  });

  it("rejects a push from another service account or audience, or without a token", async () => {
    await register();
    arrive(10);
    expect((await pubSubPush("10", EMAIL, { email: "intruder@example.iam.gserviceaccount.com" })).status).toBe(401);
    expect((await pubSubPush("10", EMAIL, { aud: "https://elsewhere.example.test/" })).status).toBe(401);
    const unsigned = new Request(testEnv.PUBSUB_AUDIENCE, { method: "POST", body: "{}" });
    expect((await send(unsigned)).status).toBe(401);
    expect(apnsCalls).toHaveLength(0);
  });

  it("acknowledges a malformed message without sending", async () => {
    await register();
    const token = await signGoogleToken(google, idTokenClaims(testEnv.PUBSUB_SERVICE_ACCOUNT, testEnv.PUBSUB_AUDIENCE, now()));
    const request = new Request(testEnv.PUBSUB_AUDIENCE, {
      method: "POST",
      headers: { authorization: `Bearer ${token}` },
      body: JSON.stringify({ message: { data: btoa("not json") } }),
    });
    expect((await send(request)).status).toBe(204);
    expect(apnsCalls).toHaveLength(0);
  });
});

describe("a device's watch token", () => {
  const WATCH = "c".repeat(64);

  it("is stored with the device's registration", async () => {
    const response = await devicesRequest("POST", {
      idToken: await idToken(),
      deviceToken: DEVICE,
      environment: "sandbox",
      watchToken: WATCH.toUpperCase(),
    });
    expect(response.status).toBe(204);
    expect(await storedDevices()).toMatchObject([{ device_token: DEVICE, watch_token: WATCH }]);
    expect(await devicesFor(env.DB, await accountId(EMAIL, testEnv.EMAIL_HMAC_SECRET))).toEqual([
      { token: DEVICE, environment: "sandbox", watchToken: WATCH },
    ]);
  });

  it("is left empty by a registration without one, and cleared by one that stops carrying it", async () => {
    await register(DEVICE);
    expect(await storedDevices()).toMatchObject([{ watch_token: null }]);
    await devicesRequest("POST", { idToken: await idToken(), deviceToken: DEVICE, environment: "sandbox", watchToken: WATCH });
    await register(DEVICE);
    expect(await storedDevices()).toMatchObject([{ watch_token: null }]);
    expect(await devicesFor(env.DB, await accountId(EMAIL, testEnv.EMAIL_HMAC_SECRET))).toEqual([
      { token: DEVICE, environment: "sandbox" },
    ]);
  });

  it("is refused when it isn't a token", async () => {
    const response = await devicesRequest("POST", {
      idToken: await idToken(),
      deviceToken: DEVICE,
      environment: "sandbox",
      watchToken: "not-a-token",
    });
    expect(response.status).toBe(400);
    expect(await storedDevices()).toHaveLength(0);
  });
});
