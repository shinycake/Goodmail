import type { Env } from "./env";
import { alertsFor } from "./fallback";
import { historyPosition } from "./gmail";
import { type AlertClaim, checkStart, claimAlert, releaseAlert, settle } from "./gmail-progress";
import { grantsFor } from "./grant-routes";
import { sendHandled } from "./handled";
import { label } from "./label";
import { mailboxCheck } from "./shared";
import { accountId, devicesFor } from "./store";
import { APNS_TIMEOUT_MS } from "./time-limits";
import { timer } from "./timer";

/** Gmail's notification: the account, and its mailbox's history ID when Gmail published it. */
export interface GmailNotification {
  emailAddress: string;
  historyId: string;
}

/**
 * What came of a Gmail notification:
 * - `unwatched`: no device is registered for the account.
 * - `alreadyChecked`: the account is checked through its history ID already (`gmail-progress.ts`): a duplicate
 *   delivery, or one a later notification's check covered.
 * - `nothingNew`: its check found no mail to alert for.
 * - `behind`: the account's history from where it was checked through is too long or too old to say what arrived.
 * - `unreadable`: the mailbox couldn't be read yet.
 * - `alreadyAlerted`: the account is checked through the newest email it found, by a check that finished meanwhile.
 * - `beingAlerted`: another request is sending the alert for the newest email it found, or for a newer one, and
 *   still hadn't said how it went after longer than a send can take (`HOLDER_WAIT_MS`).
 * - `alerted`: the alert reached a device.
 * - `devicesGone`: APNs called every device's token gone, so nobody is left to alert.
 * - `undelivered`: the alert reached no device, and at least one may take it on another try.
 * - `unsettled`: the alert went out, but the account couldn't be recorded as checked through its email. The lease
 *   stays until it runs out, and the redelivery after that sends the alert again. It is the same alert to the relay
 *   and a separate one to iOS (`sendAlert`), so the iPhone shows the second quietly beside the first.
 */
export type GmailOutcome =
  | "unwatched"
  | "alreadyChecked"
  | "nothingNew"
  | "behind"
  | "unreadable"
  | "alreadyAlerted"
  | "beingAlerted"
  | "alerted"
  | "devicesGone"
  | "undelivered"
  | "unsettled";

/**
 * The outcomes Pub/Sub is asked to deliver the notification again for (a 503): the account is checked no further
 * than before, so the redelivery checks the same stretch again. Every other outcome acknowledges it.
 */
export const DELIVERED_AGAIN: ReadonlySet<GmailOutcome> = new Set<GmailOutcome>([
  "unreadable",
  "beingAlerted",
  "undelivered",
  "unsettled",
]);

/**
 * How long a request keeps asking for an email's alert while another request holds its lease, and how often it asks.
 * One email reaches Pub/Sub as a burst of notifications, so the others usually arrive while the first one's alert is
 * on its way to APNs. Answering them 503 would be routine, and Pub/Sub slows a whole subscription that is often
 * asked to deliver again. So they wait for the holder for as long as it can legitimately take: the limit on its send
 * to APNs, and a second for its writes. A lease still held after that belongs to a request that is stuck or gone,
 * and only then is the notification asked for again. It asks once a second, 5 times at most, of two D1 statements
 * each: the free plan allows a request only so many.
 */
const HOLDER_WAIT_MS = APNS_TIMEOUT_MS + 1_000;
const HOLDER_POLL_MS = 1_000;

/**
 * Checks the account's mailbox for what `notification` announced, from the history ID it is checked through, and
 * alerts its devices for the newest email found, unless that email already has its alert. The log says what came of
 * it, naming the account by the start of its hash, never its address.
 */
export async function handleNotification(
  env: Env,
  context: ExecutionContext,
  notification: GmailNotification,
): Promise<GmailOutcome> {
  const account = await accountId(notification.emailAddress, env.EMAIL_HMAC_SECRET);
  const outcome = await check(env, context, account, notification);
  console.log(`Gmail notification for ${label(account)}: ${outcome}`);
  return outcome;
}

async function check(
  env: Env,
  context: ExecutionContext,
  account: string,
  { emailAddress, historyId }: GmailNotification,
): Promise<GmailOutcome> {
  const devices = await devicesFor(env.DB, account);
  const notified = historyPosition(historyId);
  if (devices.length === 0) {
    // Nobody is alerted for what arrives while no device watches: the first device to register starts after it.
    await settle(env.DB, account, notified);
    return "unwatched";
  }
  const grants = grantsFor(env);
  const target = { account: emailAddress, historyId };
  /**
   * The account is checked through the notification with nothing of its own to alert for. It may be about a read,
   * archive, move or delete, so the devices get the quiet push and take down alerts for what was dealt with
   * (handled.ts).
   */
  const settleQuietly = async () => {
    await settle(env.DB, account, notified);
    context.waitUntil(Promise.all(devices.map((device) => sendHandled(env, device, target))));
  };

  // Only mail the relay has read alerts (new-mail.ts), and without the app's token it can read none.
  const since = await checkStart(env.DB, grants, account);
  if (since === null) {
    await settleQuietly();
    return "nothingNew";
  }
  if (notified <= since) return "alreadyChecked";
  // A check that couldn't read yet records nothing, so the notification's redelivery is checked again.
  const arrival = await mailboxCheck.arrival(grants, env.GOOGLE_CLIENT_ID, account, since);
  if (arrival.kind === "retry") return "unreadable";
  if (arrival.kind === "none") {
    await settleQuietly();
    return "nothingNew";
  }
  if (arrival.kind === "behind") {
    await settleQuietly();
    return "behind";
  }

  const claim = await claimWaiting(env.DB, account, arrival.addedAt);
  // The mailbox was read after the notification was published, so everything up to the notification is at or before
  // the newest email found, which a check that finished meanwhile got the account through.
  if (claim.kind === "checked") {
    await settleQuietly();
    return "alreadyAlerted";
  }
  // Whether that request's alert arrives isn't known yet. If it doesn't, this notification's redelivery sends it.
  if (claim.kind === "leased") return "beingAlerted";

  const alerts = alertsFor(env, (work) => context.waitUntil(work));
  const outcomes = await Promise.all(devices.map((device) => alerts.send(device, arrival.newest, target, arrival.id)));
  if (!outcomes.includes("delivered") && outcomes.includes("failed")) {
    // Pub/Sub's redelivery is the only retry, so an alert that reached no device gives its lease back. A lease that
    // couldn't be given back runs out by itself (`LEASE_MS`); the redeliveries until then are asked for again.
    try {
      await releaseAlert(env.DB, claim.lease);
    } catch (error) {
      console.warn(`Gmail alert lease not given back: ${error instanceof Error ? error.message : String(error)}`);
    }
    return "undelivered";
  }
  // The check read on past the notification when the email is newer than it: its own notification finds it settled.
  try {
    await settle(env.DB, account, arrival.addedAt > notified ? arrival.addedAt : notified);
  } catch (error) {
    console.warn(`Gmail account not moved on: ${error instanceof Error ? error.message : String(error)}`);
    return "unsettled";
  }
  return outcomes.includes("delivered") ? "alerted" : "devicesGone";
}

/**
 * Asks for the alert of the email added at `addedAt` (`claimAlert`), and while another request holds it, again every
 * `HOLDER_POLL_MS` until `HOLDER_WAIT_MS` have passed. The answer is `leased` only when it still was at the end.
 */
async function claimWaiting(db: D1Database, account: string, addedAt: string): Promise<AlertClaim> {
  for (let waited = 0; ; waited += HOLDER_POLL_MS) {
    const claim = await claimAlert(db, account, addedAt, Date.now());
    if (claim.kind !== "leased" || waited >= HOLDER_WAIT_MS) return claim;
    await timer.wait(HOLDER_POLL_MS);
  }
}
