import { createExecutionContext, env, waitOnExecutionContext } from "cloudflare:test";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { ApnsSigner, type Device } from "../src/apns";
import { ALERT_ID, Alerts, FALLBACK_MS, pruneAlerts } from "../src/fallback";
import worker, { type Env } from "../src/index";
import { generateApnsKey } from "./keys";
import { noteTimeLimit, requestsWithoutTimeLimit } from "./time-limits";

const PHONE = "a".repeat(64);
const WATCH = "b".repeat(64);
const TOPICS = { app: "com.idanbirman.goodmail", watch: "com.idanbirman.goodmail.watchkitapp" };
const MAIL = { sender: "Dana Levi", subject: "Lunch?", threadID: "t1" };
/** The mail service's ID of the email. */
const EMAIL = "m1";

let testEnv: Env;
let signer: ApnsSigner;
let pushes: { token: string; topic: string | null; collapse: string | null; body: { alert?: string } }[];
/** APNs' status for each token; 200 when not set. */
let statuses: Map<string, number>;
/** The tokens APNs can't be reached for: the connection breaks before any answer. */
let unreachable: Set<string>;
/** Tokens whose sends APNs answers only once the promise settles. */
let held: Map<string, Promise<void>>;

beforeAll(async () => {
  const key = await generateApnsKey();
  testEnv = { ...env, APNS_PRIVATE_KEY: key.pem };
  signer = new ApnsSigner({ keyId: "KEY1234567", teamId: "TEAM123456", privateKey: key.pem });
});

beforeEach(async () => {
  await env.DB.prepare("DELETE FROM acks").run();
  await env.DB.prepare("DELETE FROM devices").run();
  pushes = [];
  statuses = new Map();
  unreachable = new Set();
  held = new Map();
  vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
    noteTimeLimit(input, init);
    const request = new Request(input, init);
    const token = new URL(request.url).pathname.split("/").pop() ?? "";
    if (unreachable.has(token)) throw new TypeError("Network connection lost");
    pushes.push({
      token,
      topic: request.headers.get("apns-topic"),
      collapse: request.headers.get("apns-collapse-id"),
      body: await request.json(),
    });
    await held.get(token);
    const status = statuses.get(token) ?? 200;
    return new Response(status === 410 ? JSON.stringify({ reason: "Unregistered" }) : null, { status });
  });
});

afterEach(() => {
  expect(requestsWithoutTimeLimit()).toEqual([]);
  vi.restoreAllMocks();
});

/**
 * Alerts on a clock the test moves. `pass` lets time go by: each wait that is over by then ends, and the kept-alive
 * work behind it is waited for. `waits` are the waits asked for, in turn.
 */
function clocked(secret = "test-hmac-secret") {
  let clock = 1_800_000_000_000;
  const work: Promise<unknown>[] = [];
  const waits: number[] = [];
  /** Each wait with when it is over; the wait a fallback makes and the work it runs in share an index. */
  const pending: { due: number; over: () => void; ended: boolean }[] = [];
  const alerts = new Alerts(
    env.DB,
    signer,
    TOPICS,
    secret,
    (promise) => work.push(promise),
    (ms) => {
      waits.push(ms);
      const { promise, resolve } = Promise.withResolvers<void>();
      pending.push({ due: clock + ms, over: resolve, ended: false });
      return promise;
    },
    () => clock,
  );
  const pass = async (ms: number) => {
    clock += ms;
    const over = pending.flatMap((wait, index) => (wait.ended || wait.due > clock ? [] : [index]));
    for (const index of over) {
      pending[index]!.ended = true;
      pending[index]!.over();
    }
    await Promise.all(over.map((index) => work[index]));
  };
  return { alerts, pass, waits, elapse: () => pass(FALLBACK_MS) };
}

const withWatch: Device = { token: PHONE, environment: "sandbox", watchToken: WATCH };

async function acknowledge(alert: unknown): Promise<Response> {
  const context = createExecutionContext();
  const request = new Request("https://push.example.test/v1/acks", { method: "POST", body: JSON.stringify({ alert }) });
  const response = await worker.fetch(request, testEnv, context);
  await waitOnExecutionContext(context);
  return response;
}

async function delivery(alert: string) {
  return (await env.DB.prepare("SELECT delivery FROM acks WHERE alert_id = ?1").bind(alert).first<{ delivery: string }>())
    ?.delivery;
}

describe("falling back to the watch", () => {
  it("sends nothing to the watch when the iPhone confirms in time", async () => {
    const { alerts, elapse, waits } = clocked();
    expect(await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL)).toBe("delivered");
    const alert = pushes[0]!.body.alert!;

    expect((await acknowledge(alert)).status).toBe(204);
    await elapse();

    expect(waits).toEqual([FALLBACK_MS]);
    expect(pushes.map((push) => push.token)).toEqual([PHONE]);
    expect(await delivery(alert)).toBe("confirmed");
  });

  it("sends the same alert once to the watch, with the watch's topic, when the iPhone stays silent", async () => {
    const { alerts, elapse } = clocked();
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    await elapse();

    expect(pushes).toHaveLength(2);
    const [phone, watch] = pushes;
    expect(phone).toMatchObject({ token: PHONE, topic: TOPICS.app });
    expect(watch).toMatchObject({ token: WATCH, topic: TOPICS.watch });
    expect(watch!.body).toEqual({ ...phone!.body, aps: { ...(phone!.body as { aps: object }).aps, category: "newMail" } });
    expect(watch!.body).toMatchObject({ alert: phone!.body.alert, threadID: "t1" });
    expect(await delivery(phone!.body.alert!)).toBe("fellBack");
  });

  it("sends nothing more, and keeps nothing, for a device without a watch", async () => {
    const { alerts, elapse, waits } = clocked();
    await alerts.send({ token: PHONE, environment: "sandbox" }, MAIL, { accountID: "a1" }, EMAIL);
    await elapse();

    expect(pushes.map((push) => push.token)).toEqual([PHONE]);
    expect(waits).toEqual([]);
    expect((await env.DB.prepare("SELECT COUNT(*) AS count FROM acks").first<{ count: number }>())?.count).toBe(0);
  });

  it("takes a confirmation that comes after the fallback, and sends nothing more", async () => {
    const { alerts, elapse } = clocked();
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    await elapse();
    const alert = pushes[0]!.body.alert!;

    expect((await acknowledge(alert)).status).toBe(204);
    expect(await delivery(alert)).toBe("confirmed");
    expect(pushes).toHaveLength(2);
  });

  it("forgets a watch token APNs calls gone, keeping the iPhone's registration", async () => {
    await env.DB.prepare(
      "INSERT INTO devices (account, device_token, environment, updated_at, watch_token) VALUES ('acc', ?1, 'sandbox', 0, ?2)",
    )
      .bind(PHONE, WATCH)
      .run();
    statuses.set(WATCH, 410);
    const { alerts, elapse } = clocked();
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    await elapse();

    expect(await env.DB.prepare("SELECT device_token, watch_token FROM devices").all()).toMatchObject({
      results: [{ device_token: PHONE, watch_token: null }],
    });
  });

  it("sends nothing to the watch, and keeps nothing, when the iPhone's app is gone", async () => {
    statuses.set(PHONE, 410);
    const { alerts, elapse, waits } = clocked();
    expect(await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL)).toBe("gone");
    await elapse();

    expect(pushes.map((push) => push.token)).toEqual([PHONE]);
    expect(waits).toEqual([]);
    expect((await env.DB.prepare("SELECT COUNT(*) AS count FROM acks").first<{ count: number }>())?.count).toBe(0);
  });
});

describe("an alert's ID", () => {
  /** The ID of the alert sent to `device` for the email `email` of `account`. */
  async function idOf(email: string, device: Device = withWatch, account = "a1") {
    pushes = [];
    await clocked().alerts.send(device, MAIL, { accountID: account }, email);
    return pushes[0]!.body.alert!;
  }

  it("is a UUID, as the iPhone expects", async () => {
    const id = await idOf("m1");
    expect(id).toMatch(ALERT_ID);
    expect(id).toBe(id.toLowerCase());
  });

  it("isn't what iOS collapses an iPhone's alerts under: each send has its own, so one sent twice can't replace itself", async () => {
    const { alerts } = clocked();
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    const [first, second] = pushes;
    expect(second!.body.alert).toBe(first!.body.alert);
    expect(second!.collapse).not.toBe(first!.collapse);
    for (const push of pushes) {
      expect(push.collapse).toMatch(ALERT_ID);
      expect(push.collapse).not.toBe(push.body.alert);
    }
  });

  it("is what watchOS collapses the watch's copy under", async () => {
    const { alerts, elapse } = clocked();
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    await elapse();
    const watch = pushes.find((push) => push.token === WATCH);
    expect(watch!.collapse).toBe(watch!.body.alert);
  });

  it("is the email's on that device: the same on every try, another for another email, device or account", async () => {
    const id = await idOf("m1");
    expect(await idOf("m1")).toBe(id);
    expect(await idOf("m2")).not.toBe(id);
    expect(await idOf("m1", { ...withWatch, token: "c".repeat(64) })).not.toBe(id);
    expect(await idOf("m1", withWatch, "a2")).not.toBe(id);
  });

  it("can't be told from what a device knows about the email, without the relay's secret", async () => {
    const id = await idOf("m1");
    pushes = [];
    await clocked("another-secret").alerts.send(withWatch, MAIL, { accountID: "a1" }, "m1");
    expect(pushes[0]!.body.alert).not.toBe(id);
  });
});

describe("an alert that didn't go out", () => {
  /** What reached APNs, and what `send` reported, for an alert to an iPhone with a watch, once the wait is over. */
  async function sent() {
    const { alerts, elapse } = clocked();
    const outcome = await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    await elapse();
    return { outcome, reached: pushes.map((push) => push.token) };
  }

  it("is failed when APNs refused it, and goes to the watch, since nobody may send it again", async () => {
    statuses.set(PHONE, 500);
    expect(await sent()).toEqual({ outcome: "failed", reached: [PHONE, WATCH] });
  });

  it("is failed, not an exception, when the send broke off before APNs answered, and goes to the watch", async () => {
    unreachable.add(PHONE);
    expect(await sent()).toEqual({ outcome: "failed", reached: [WATCH] });
  });

  it("reaches the watch once however many tries it took, each waiting for the iPhone", async () => {
    const { alerts, elapse, waits } = clocked();
    statuses.set(PHONE, 500);
    expect(await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL)).toBe("failed");
    expect(await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL)).toBe("failed");
    statuses.clear();
    expect(await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL)).toBe("delivered");
    await elapse();

    expect(waits).toEqual([FALLBACK_MS, FALLBACK_MS, FALLBACK_MS]);
    expect(pushes.map((push) => push.token)).toEqual([PHONE, PHONE, PHONE, WATCH]);
    expect(new Set(pushes.map((push) => push.body.alert)).size).toBe(1);
  });

  it("stays off the watch when a later try reached the iPhone, which confirmed it", async () => {
    const { alerts, elapse } = clocked();
    statuses.set(PHONE, 500);
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    statuses.clear();
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    expect((await acknowledge(pushes[1]!.body.alert)).status).toBe(204);
    await elapse();

    expect(pushes.map((push) => push.token)).toEqual([PHONE, PHONE]);
  });

  it("waits for the iPhone from the try that reached it, not from the first one that failed", async () => {
    const { alerts, pass } = clocked();
    statuses.set(PHONE, 500);
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    await pass(6_000);
    statuses.clear();
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    // The first try's wait is over, 2 seconds after the alert reached the iPhone, which hasn't confirmed it yet.
    await pass(2_000);
    expect(pushes.map((push) => push.token)).toEqual([PHONE, PHONE]);
    expect((await acknowledge(pushes[1]!.body.alert)).status).toBe(204);
    await pass(6_000);
    expect(pushes.map((push) => push.token)).toEqual([PHONE, PHONE]);
  });

  it("goes to the watch once the last try's wait is over, when the iPhone stays silent", async () => {
    const { alerts, pass } = clocked();
    statuses.set(PHONE, 500);
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    await pass(6_000);
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    await pass(2_000);
    expect(pushes.map((push) => push.token)).toEqual([PHONE, PHONE]);
    await pass(6_000);
    expect(pushes.map((push) => push.token)).toEqual([PHONE, PHONE, WATCH]);
  });

  it("stays off the watch when a later try found the iPhone's app gone", async () => {
    const { alerts, elapse } = clocked();
    statuses.set(PHONE, 500);
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    statuses.set(PHONE, 410);
    expect(await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL)).toBe("gone");
    await elapse();

    expect(pushes.map((push) => push.token)).toEqual([PHONE, PHONE]);
  });

  it("is failed, not an exception, when it couldn't be recorded, and nothing is sent", async () => {
    await env.DB.exec("CREATE TRIGGER acks_fail BEFORE INSERT ON acks BEGIN SELECT RAISE(ABORT, 'acks unavailable'); END");
    try {
      expect(await sent()).toEqual({ outcome: "failed", reached: [] });
    } finally {
      await env.DB.exec("DROP TRIGGER acks_fail");
    }
  });
});

describe("a watch's copy that didn't go out", () => {
  it("is still owed to the watch, which gets it when the alert is sent again, as one alert", async () => {
    const { alerts, elapse } = clocked();
    statuses.set(WATCH, 500);
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    await elapse();
    const alert = pushes[0]!.body.alert!;
    expect(pushes.map((push) => push.token)).toEqual([PHONE, WATCH]);
    expect(await delivery(alert)).toBe("sent");

    statuses.clear();
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    await elapse();
    expect(pushes.map((push) => push.token)).toEqual([PHONE, WATCH, PHONE, WATCH]);
    expect(await delivery(alert)).toBe("fellBack");
    // Were the first copy to have reached the watch after all, the second takes its place.
    const copies = pushes.filter((push) => push.token === WATCH);
    expect(copies.map((push) => push.collapse)).toEqual([alert, alert]);
  });

  it("ends the wait quietly when the watch couldn't be reached, and can still be confirmed by the iPhone", async () => {
    const { alerts, elapse } = clocked();
    unreachable.add(WATCH);
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    await elapse();
    const alert = pushes[0]!.body.alert!;
    expect(await delivery(alert)).toBe("sent");
    expect((await acknowledge(alert)).status).toBe(204);
    expect(await delivery(alert)).toBe("confirmed");
  });

  it("isn't owed to the watch any more once the iPhone confirmed the alert while the copy was on its way", async () => {
    const { alerts, elapse } = clocked();
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    const alert = pushes[0]!.body.alert!;
    const apns = Promise.withResolvers<void>();
    held.set(WATCH, apns.promise);
    statuses.set(WATCH, 500);
    const waited = elapse();
    await vi.waitUntil(() => pushes.length === 2);
    // The iPhone confirms before APNs refuses the watch's copy.
    expect((await acknowledge(alert)).status).toBe(204);
    apns.resolve();
    await waited;
    expect(await delivery(alert)).toBe("confirmed");

    held.clear();
    statuses.clear();
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    await elapse();
    expect(pushes.map((push) => push.token)).toEqual([PHONE, WATCH, PHONE]);
  });

  it("ends the wait quietly when the alert's row can't be written", async () => {
    const { alerts, elapse } = clocked();
    await alerts.send(withWatch, MAIL, { accountID: "a1" }, EMAIL);
    await env.DB.exec("CREATE TRIGGER acks_stuck BEFORE UPDATE ON acks BEGIN SELECT RAISE(ABORT, 'acks unavailable'); END");
    try {
      await elapse();
    } finally {
      await env.DB.exec("DROP TRIGGER acks_stuck");
    }
    expect(pushes.map((push) => push.token)).toEqual([PHONE]);
  });
});

describe("confirmations", () => {
  it("answers an unknown alert the same as a known one", async () => {
    expect((await acknowledge(crypto.randomUUID())).status).toBe(204);
  });

  it("refuses what isn't an alert ID", async () => {
    expect((await acknowledge("not-an-id")).status).toBe(400);
    expect((await acknowledge(42)).status).toBe(400);
  });

  it("are pruned after a day", async () => {
    const now = Date.now();
    await env.DB.batch([
      env.DB.prepare("INSERT INTO acks (alert_id, sent_at, delivery) VALUES ('old', ?1, 'sent')").bind(now - 86_400_001),
      env.DB.prepare("INSERT INTO acks (alert_id, sent_at, delivery) VALUES ('new', ?1, 'sent')").bind(now - 60_000),
    ]);

    await pruneAlerts(env.DB, now);

    const { results } = await env.DB.prepare("SELECT alert_id FROM acks").all<{ alert_id: string }>();
    expect(results.map((row) => row.alert_id)).toEqual(["new"]);
  });
});
