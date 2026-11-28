import { createExecutionContext, env, waitOnExecutionContext } from "cloudflare:test";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { GMAIL_API, GOOGLE_TOKEN_URL, historyPosition, MOST_PAGES } from "../src/gmail";
import { checkedThrough } from "../src/gmail-progress";
import { GOOGLE_JWKS_URL } from "../src/google";
import { handledPushes as spacing } from "../src/handled";
import worker, { type Env } from "../src/index";
import { accountId } from "../src/store";
import { generateApnsKey, generateGoogleKey, idTokenClaims, jwksResponse, signGoogleToken, type TestGoogleKey } from "./keys";
import { noteTimeLimit, requestsWithoutTimeLimit } from "./time-limits";

const EMAIL = "someone@gmail.com";
const DEVICE = "a".repeat(64);
const GRANT = "1//app-refresh-token";
/** The token of another sign-in to the same account, as a second device has. */
const OTHER_GRANT = "1//other-refresh-token";
const FULL_SCOPE = "openid https://www.googleapis.com/auth/userinfo.email https://mail.google.com/";

let google: TestGoogleKey;
let testEnv: Env;
let apnsPushes: number;
/** What the fake token endpoint answers for GRANT and OTHER_GRANT, and how often it was asked. */
let tokenReply: () => Response;
let refreshes: number;
/** What the fake history endpoint answers for a page (null for the first), the start IDs and pages it was asked for. */
let historyReply: (pageToken: string | null) => Response;
let historyStarts: string[];
let historyPages: (string | null)[];
/** The history ID the fake profile says the mailbox is at. */
let profileHistoryId: string;
/** The messages Gmail was asked for, by ID, in turn. */
let messagesRead: string[];
/** The fake mailbox's messages by ID, as Gmail answers `format=metadata`. */
let messages: Map<string, Record<string, unknown>>;
/** The messages Gmail fails to hand over, by ID. */
let failing: Set<string>;
/** The last alert APNs was sent. */
let lastAlert: unknown;
/** The quiet pushes that say mail was dealt with (handled.ts), which are no alerts. */
let quietPushes: unknown[];

function gmailMessage(labelIds: string[], from = '"Dana Levi" <dana@example.com>', subject = "Lunch?", at = "1800000000000") {
  return {
    labelIds,
    internalDate: at,
    payload: { headers: [{ name: "From", value: from }, { name: "Subject", value: subject }] },
  };
}

beforeAll(async () => {
  google = await generateGoogleKey("grant-test-key");
  testEnv = { ...env, APNS_PRIVATE_KEY: (await generateApnsKey()).pem };
});

beforeEach(async () => {
  spacing.clear();
  await env.DB.batch(
    ["devices", "deliveries", "gmail_alert_leases", "gmail_grants"].map((table) => env.DB.prepare(`DELETE FROM ${table}`)),
  );
  apnsPushes = 0;
  historyStarts = [];
  historyPages = [];
  profileHistoryId = "10";
  messagesRead = [];
  messages = new Map([["m1", gmailMessage(["INBOX", "UNREAD"])]]);
  failing = new Set();
  lastAlert = undefined;
  quietPushes = [];
  refreshes = 0;
  tokenReply = () => Response.json({ access_token: "ya29.app", expires_in: 3599, scope: FULL_SCOPE });
  historyReply = () => Response.json({ history: [{ id: "12", messagesAdded: [{ message: { id: "m1" } }] }] });
  vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
    noteTimeLimit(input, init);
    const request = new Request(input, init);
    const url = new URL(request.url);
    if (request.url === GOOGLE_JWKS_URL) return jwksResponse([google]);
    if (request.url.includes("push.apple.com") && request.headers.get("apns-push-type") === "background") {
      expect(request.headers.get("apns-priority")).toBe("5");
      quietPushes.push(await request.json());
      return new Response(null, { status: 200 });
    }
    if (request.url.includes("push.apple.com")) {
      apnsPushes += 1;
      lastAlert = await request.json();
      return new Response(null, { status: 200 });
    }
    if (request.url === GOOGLE_TOKEN_URL) {
      const form = await request.formData();
      if (form.get("refresh_token") !== GRANT && form.get("refresh_token") !== OTHER_GRANT) {
        return Response.json({ error: "invalid_grant" }, { status: 400 });
      }
      refreshes += 1;
      return tokenReply();
    }
    if (request.url === `${GMAIL_API}/profile`) return Response.json({ emailAddress: EMAIL, historyId: profileHistoryId });
    if (url.pathname.endsWith("/users/me/history")) {
      const pageToken = url.searchParams.get("pageToken");
      if (pageToken === null) historyStarts.push(url.searchParams.get("startHistoryId") ?? "");
      historyPages.push(pageToken);
      expect(url.searchParams.get("labelId")).toBe("INBOX");
      expect(url.searchParams.get("historyTypes")).toBe("messageAdded");
      return historyReply(pageToken);
    }
    if (url.pathname.includes("/users/me/messages/")) {
      expect(url.searchParams.get("format")).toBe("metadata");
      const id = decodeURIComponent(url.pathname.split("/").pop() ?? "");
      messagesRead.push(id);
      if (failing.has(id)) return new Response(null, { status: 500 });
      const found = messages.get(id);
      return found ? Response.json(found) : new Response(null, { status: 404 });
    }
    throw new Error(`unexpected fetch ${request.url}`);
  });
});

afterEach(() => {
  expect(requestsWithoutTimeLimit()).toEqual([]);
  vi.restoreAllMocks();
});

const now = () => Math.floor(Date.now() / 1000);

async function send(path: string, method: string, body: unknown, headers: Record<string, string> = {}) {
  const context = createExecutionContext();
  const request = new Request(`https://push.example.test${path}`, { method, headers, body: JSON.stringify(body) });
  const response = await worker.fetch(request, testEnv, context);
  await waitOnExecutionContext(context);
  return response;
}

async function idToken(email = EMAIL): Promise<string> {
  return signGoogleToken(google, idTokenClaims(email, testEnv.GOOGLE_CLIENT_ID, now()));
}

async function registerDevice() {
  expect((await send("/v1/devices", "POST", { idToken: await idToken(), deviceToken: DEVICE, environment: "sandbox" })).status).toBe(204);
}

async function pubSub(historyId: number) {
  const token = await signGoogleToken(google, idTokenClaims(testEnv.PUBSUB_SERVICE_ACCOUNT, testEnv.PUBSUB_AUDIENCE, now()));
  const data = btoa(JSON.stringify({ emailAddress: EMAIL, historyId }));
  return send("/v1/pubsub", "POST", { message: { data } }, { authorization: `Bearer ${token}` });
}

/** The history ID the account is checked through. */
async function checked() {
  return checkedThrough(env.DB, await accountId(EMAIL, testEnv.EMAIL_HMAC_SECRET));
}

/** The history's records, each adding one message at the ID before the colon: `added("12:m1", "13:m2")`. */
function added(...records: string[]) {
  return records.map((record) => {
    const [id, message] = record.split(":");
    return { id, messagesAdded: [{ message: { id: message } }] };
  });
}

async function storedGrant() {
  return env.DB.prepare("SELECT * FROM gmail_grants").first<{ account: string; refresh_token: string }>();
}

/** A device, a grant, and a first notification that brought no mail, so later ones have a history ID to check from. */
async function primed() {
  await registerDevice();
  expect((await send("/v1/gmail/grants", "POST", { refreshToken: GRANT })).status).toBe(204);
  const mailbox = historyReply;
  historyReply = () => Response.json({});
  await pubSub(11);
  historyReply = mailbox;
  historyStarts = [];
  historyPages = [];
  quietPushes = [];
  spacing.clear();
}

describe("Gmail grants", () => {
  it("stores the app's token encrypted, under the account its profile names", async () => {
    expect((await send("/v1/gmail/grants", "POST", { refreshToken: GRANT })).status).toBe(204);
    const row = await storedGrant();
    expect(row?.account).toBe(await accountId(EMAIL, testEnv.EMAIL_HMAC_SECRET));
    expect(row?.refresh_token).not.toContain(GRANT);
  });

  it("answers a token it already holds without asking Google again", async () => {
    expect((await send("/v1/gmail/grants", "POST", { refreshToken: GRANT })).status).toBe(204);
    expect((await send("/v1/gmail/grants", "POST", { refreshToken: GRANT })).status).toBe(204);
    expect(refreshes).toBe(1);
  });

  it("refuses a token that can't read Gmail history, and never stores it", async () => {
    tokenReply = () => Response.json({ access_token: "ya29.profile", expires_in: 3599, scope: "openid email" });
    expect((await send("/v1/gmail/grants", "POST", { refreshToken: GRANT })).status).toBe(400);
    expect(await storedGrant()).toBeNull();
  });

  it("refuses a refresh token Google doesn't accept", async () => {
    expect((await send("/v1/gmail/grants", "POST", { refreshToken: "1//not-real" })).status).toBe(401);
    expect(await storedGrant()).toBeNull();
  });

  it("forgets the token, without revoking the app's sign-in, when the account's last device leaves", async () => {
    await primed();
    expect((await send("/v1/devices", "DELETE", { idToken: await idToken(), deviceToken: DEVICE })).status).toBe(204);
    expect(await storedGrant()).toBeNull();
  });
});

describe("Pub/Sub push with a grant", () => {
  it("alerts with the new email's sender and subject, checking from the last history ID", async () => {
    await primed();
    expect((await pubSub(12)).status).toBe(204);
    expect(apnsPushes).toBe(1);
    expect(historyStarts).toEqual(["11"]);
    expect(lastAlert).toEqual({
      aps: { alert: { title: "Dana Levi", body: "Lunch?" }, sound: "default", "mutable-content": 1 },
      account: EMAIL,
      historyId: "12",
      alert: expect.stringMatching(/^[0-9a-f-]{36}$/),
    });
  });

  it("alerts for the newest of several new emails", async () => {
    await primed();
    messages.set("m2", gmailMessage(["INBOX", "UNREAD"], "Noa <noa@example.com>", "Later", "1800000005000"));
    historyReply = () =>
      Response.json({ history: [{ id: "12", messagesAdded: [{ message: { id: "m1" } }, { message: { id: "m2" } }] }] });
    await pubSub(12);
    expect(lastAlert).toMatchObject({ aps: { alert: { title: "Noa", body: "Later" } } });
  });

  it("alerts for the email the history added last, whatever date it carries", async () => {
    await primed();
    messages.set("m2", gmailMessage(["INBOX", "UNREAD"], "Noa <noa@example.com>", "Dated later", "1800000005000"));
    historyReply = () =>
      Response.json({
        history: [
          { id: "12", messagesAdded: [{ message: { id: "m2" } }] },
          { id: "13", messagesAdded: [{ message: { id: "m1" } }] },
        ],
      });
    await pubSub(13);
    expect(lastAlert).toMatchObject({ aps: { alert: { title: "Dana Levi", body: "Lunch?" } } });
  });

  it("asks for the notification again when a history record doesn't say where it is", async () => {
    await primed();
    historyReply = () => Response.json({ history: [{ messagesAdded: [{ message: { id: "m1" } }] }] });
    expect((await pubSub(13)).status).toBe(503);
    expect(apnsPushes).toBe(0);
  });

  it("alerts for no read, archive, delete or label change, and tells the device to take down what it no longer needs", async () => {
    await primed();
    historyReply = () => Response.json({ historyId: "13" });
    expect((await pubSub(13)).status).toBe(204);
    expect(apnsPushes).toBe(0);
    expect(quietPushes).toEqual([{ aps: { "content-available": 1 }, account: EMAIL, historyId: "13", handled: 1 }]);
  });

  it("sends no quiet push beside an alert, whose own catch-up takes down what was dealt with", async () => {
    await primed();
    historyReply = () => Response.json({ history: [{ id: "13", messagesAdded: [{ message: { id: "m1" } }] }] });
    expect((await pubSub(13)).status).toBe(204);
    expect(apnsPushes).toBe(1);
    expect(quietPushes).toEqual([]);
  });

  it("alerts for mail sent to oneself that lands unread in the Inbox, as Apple Mail does", async () => {
    await primed();
    messages.set("own", gmailMessage(["INBOX", "UNREAD", "SENT"]));
    historyReply = () => Response.json({ history: [{ id: "13", messagesAdded: [{ message: { id: "own" } }] }] });
    expect((await pubSub(13)).status).toBe(204);
    expect(apnsPushes).toBe(1);
  });

  it("sends nothing for mail read or archived already, or gone", async () => {
    await primed();
    messages.set("read", gmailMessage(["INBOX"]));
    messages.set("archived", gmailMessage(["UNREAD"]));
    historyReply = () =>
      Response.json({
        history: [{ id: "13", messagesAdded: ["read", "archived", "gone"].map((id) => ({ message: { id } })) }],
      });
    expect((await pubSub(13)).status).toBe(204);
    expect(apnsPushes).toBe(0);
  });

  it("skips other categories when the app alerts for Primary only", async () => {
    await registerDevice();
    expect((await send("/v1/gmail/grants", "POST", { refreshToken: GRANT, primaryOnly: true })).status).toBe(204);
    messages.set("m1", gmailMessage(["INBOX", "UNREAD", "CATEGORY_PROMOTIONS"]));
    await pubSub(12);
    expect(apnsPushes).toBe(0);
  });

  it("asks Pub/Sub to deliver again when Gmail can't answer, and alerts then", async () => {
    await primed();
    historyReply = () => new Response(null, { status: 500 });
    expect((await pubSub(14)).status).toBe(503);
    expect(apnsPushes).toBe(0);
    historyReply = () => Response.json({ history: [{ id: "14", messagesAdded: [{ message: { id: "m1" } }] }] });
    expect((await pubSub(14)).status).toBe(204);
    expect(apnsPushes).toBe(1);
  });

  it("asks Pub/Sub to deliver again when Gmail can't hand over a new email yet, and alerts then", async () => {
    await primed();
    failing.add("m1");
    expect((await pubSub(12)).status).toBe(503);
    expect(apnsPushes).toBe(0);
    failing.clear();
    expect((await pubSub(12)).status).toBe(204);
    expect(apnsPushes).toBe(1);
  });

  it("stays quiet for mail it can read but has no sender for, without asking for it again", async () => {
    await primed();
    messages.set("m1", gmailMessage(["INBOX", "UNREAD"], ""));
    expect((await pubSub(12)).status).toBe(204);
    expect(apnsPushes).toBe(0);
  });

  it("stays quiet for mail left without any label, which Gmail hands over without the list", async () => {
    await primed();
    messages.set("m1", { internalDate: "1800000000000", payload: { headers: [{ name: "From", value: "Dana <dana@example.com>" }] } });
    expect((await pubSub(12)).status).toBe(204);
    expect(apnsPushes).toBe(0);
  });

  it("alerts for nothing when the history is too old to list, as nothing can say what arrived, and moves on", async () => {
    await primed();
    historyReply = () => new Response(null, { status: 404 });
    expect((await pubSub(14)).status).toBe(204);
    expect(apnsPushes).toBe(0);
    expect(quietPushes).toEqual([{ aps: { "content-available": 1 }, account: EMAIL, historyId: "14", handled: 1 }]);
    expect(await checked()).toBe(historyPosition("14"));
  });

  it("reads a long history on through its pages, and alerts for the email the last page added", async () => {
    await primed();
    messages.set("m2", gmailMessage(["INBOX", "UNREAD"], "Noa <noa@example.com>", "Later"));
    historyReply = (page) =>
      page === null
        ? Response.json({ history: added("12:m1"), nextPageToken: "page-2" })
        : Response.json({ history: added("13:m2") });
    expect((await pubSub(12)).status).toBe(204);
    expect(historyPages).toEqual([null, "page-2"]);
    expect(lastAlert).toMatchObject({ aps: { alert: { title: "Noa", body: "Later" } } });
    // The account is checked through the email, which is newer than the notification.
    expect(await checked()).toBe(historyPosition("13"));
  });

  it("reads only the newest 20 emails of a history that added more, across its pages", async () => {
    await primed();
    const ids = Array.from({ length: 25 }, (_, index) => `n${index + 1}`);
    for (const id of ids) messages.set(id, gmailMessage(["INBOX", "UNREAD"], "Noa <noa@example.com>", id));
    const record = (id: string) => `${100 + ids.indexOf(id)}:${id}`;
    historyReply = (page) =>
      page === null
        ? Response.json({ history: added(...ids.slice(0, 15).map(record)), nextPageToken: "page-2" })
        : Response.json({ history: added(...ids.slice(15).map(record)) });
    expect((await pubSub(124)).status).toBe(204);
    expect(messagesRead.sort()).toEqual(ids.slice(5).sort());
    expect(lastAlert).toMatchObject({ aps: { alert: { body: "n25" } } });
  });

  it("alerts for nothing when the history goes on for more pages than it reads, and moves on to the notification", async () => {
    await primed();
    historyReply = (page) => Response.json({ history: added("12:m1"), nextPageToken: `after-${page}` });
    expect((await pubSub(40)).status).toBe(204);
    expect(historyPages).toHaveLength(MOST_PAGES);
    // What the pages read so far added is long past: an alert for it now would be for old mail.
    expect(messagesRead).toEqual([]);
    expect(apnsPushes).toBe(0);
    expect(quietPushes).toEqual([{ aps: { "content-available": 1 }, account: EMAIL, historyId: "40", handled: 1 }]);
    expect(await checked()).toBe(historyPosition("40"));
  });

  it("alerts for the email added last when an older one was added again after it", async () => {
    await primed();
    messages.set("m2", gmailMessage(["INBOX", "UNREAD"], "Noa <noa@example.com>", "Later"));
    // The first email left the Inbox and came back, as one moved out and in again does.
    historyReply = () => Response.json({ history: added("12:m1", "13:m2", "14:m1") });
    expect((await pubSub(13)).status).toBe(204);
    expect(lastAlert).toMatchObject({ aps: { alert: { title: "Dana Levi", body: "Lunch?" } } });
    expect(await checked()).toBe(historyPosition("14"));
  });

  it("sends nothing and forgets the token once Google stops honoring it", async () => {
    await registerDevice();
    expect((await send("/v1/gmail/grants", "POST", { refreshToken: GRANT })).status).toBe(204);
    tokenReply = () => Response.json({ error: "invalid_grant" }, { status: 400 });
    await pubSub(15);
    expect(apnsPushes).toBe(0);
    expect(await storedGrant()).toBeNull();
  });

  it("checks the first notification from the history ID the token was stored at", async () => {
    await registerDevice();
    expect((await send("/v1/gmail/grants", "POST", { refreshToken: GRANT })).status).toBe(204);
    await pubSub(11);
    expect(apnsPushes).toBe(1);
    expect(historyStarts).toEqual(["10"]);
  });

  it("alerts for nothing without the account's token, since it can't read the mail, and tells the device something changed", async () => {
    await registerDevice();
    expect((await pubSub(11)).status).toBe(204);
    expect(apnsPushes).toBe(0);
    expect(quietPushes).toEqual([{ aps: { "content-available": 1 }, account: EMAIL, historyId: "11", handled: 1 }]);
    // The account is checked through the notification, so a token stored later isn't asked about what came before.
    expect(await checked()).toBe(historyPosition("11"));
  });

  it("starts an account whose token replaces none at the mailbox as it is then, not where it was last checked", async () => {
    await registerDevice();
    // Checked long ago, before the account's last device left and took the token with it.
    await env.DB.prepare("INSERT INTO deliveries (account, history_id) VALUES (?1, ?2)")
      .bind(await accountId(EMAIL, testEnv.EMAIL_HMAC_SECRET), historyPosition("3"))
      .run();
    expect((await send("/v1/gmail/grants", "POST", { refreshToken: GRANT })).status).toBe(204);
    expect(await checked()).toBe(historyPosition("10"));
    await pubSub(12);
    expect(historyStarts).toEqual(["10"]);
    expect(apnsPushes).toBe(1);
  });

  it("leaves an account where it is checked through when a new token replaces another, so mail on its way still alerts", async () => {
    await primed();
    // Another device shares its own sign-in after an email arrived whose notification hasn't been handled yet.
    profileHistoryId = "50";
    expect((await send("/v1/gmail/grants", "POST", { refreshToken: OTHER_GRANT })).status).toBe(204);
    expect((await pubSub(12)).status).toBe(204);
    expect(historyStarts).toEqual(["11"]);
    expect(apnsPushes).toBe(1);
  });
});

describe("a revoked Gmail grant", () => {
  it("is forgotten only while it is still the account's sign-in", async () => {
    const { GmailGrants } = await import("../src/grants");
    const grants = new GmailGrants(env.DB, testEnv.EMAIL_HMAC_SECRET);
    await grants.store("account-1", "1//old", false, "10", 0);
    const old = await grants.grant("account-1");
    await grants.store("account-1", "1//new", false, "11", 1);
    await grants.revoke("account-1", old!.signIn);
    expect((await grants.grant("account-1"))?.refreshToken).toBe("1//new");
    await grants.revoke("account-1", (await grants.grant("account-1"))!.signIn);
    expect(await grants.grant("account-1")).toBeUndefined();
  });
});
