import { alertId } from "./alert-id";
import { type ApnsSigner, type Device, type PushOutcome, sendAlert, signerFor } from "./apns";
import type { Env } from "./env";
import type { NewMail, Target } from "./new-mail";
import { timer } from "./timer";
import { forgetDeviceToken, forgetWatchToken } from "./tokens";

/** How long the iPhone has to confirm an alert before its watch gets it (ADR-023). */
export const FALLBACK_MS = 8_000;

/** Confirmations are kept this long; an alert is long settled by then. */
const ACK_LIFETIME_MS = 86_400_000;

/** An alert ID as the relay makes them, and as the iPhone sends one back. */
export const ALERT_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * How one alert to an iPhone with a watch stands, in the `acks` table:
 * - `sent`: it was sent to the iPhone, last at `sent_at`, and the iPhone hasn't confirmed it. The watch is owed it.
 * - `confirmed`: the iPhone said it arrived. The watch gets nothing more.
 * - `fellBack`: the iPhone didn't confirm it in time, and the copy for the watch is on its way or went out.
 *
 * Each move is one conditional write (`move`, `confirm`), so of the fallbacks of an alert sent more than once only one
 * sends, and a confirmation that got there first stops them all. A confirmation counts whenever it comes, from
 * `fellBack` as well as from `sent`: the copy on its way to the watch can't be called back, but the alert is done
 * with. A copy the watch didn't take puts an alert that is still `fellBack` back to `sent`: the iPhone may yet
 * confirm it, and if the alert is sent again, that send's wait tries the watch again. Nothing sends the watch's copy
 * again by itself.
 */
export type Delivery = "sent" | "confirmed" | "fellBack";

/** The apps alerts go to: the iPhone app's bundle ID, and the watch app's. */
export interface Topics {
  app: string;
  watch: string;
}

/**
 * Sends alerts, the iPhone first and its watch if the iPhone is silent. The wait runs in `later`, which keeps the
 * Worker alive for it (`ExecutionContext.waitUntil`). `secret` is the relay's, which alert IDs are made with
 * (`alert-id.ts`).
 */
export class Alerts {
  constructor(
    private readonly db: D1Database,
    private readonly signer: ApnsSigner,
    private readonly topics: Topics,
    private readonly secret: string,
    private readonly later: (work: Promise<unknown>) => void,
    private readonly wait: (ms: number) => Promise<void> = (ms) => timer.wait(ms),
    private readonly now: () => number = () => Date.now(),
  ) {}

  /**
   * Sends `device` the alert for `mail`, the email its service knows as `email`. Returns how the iPhone's send went;
   * a token APNs calls gone is forgotten. It never throws: a send that broke off, recording the alert, signing or
   * reaching APNs, is `failed` like one APNs refused, so no caller can lose an alert to an exception.
   *
   * When the device has a watch, the watch gets the alert too unless the iPhone confirms it within `FALLBACK_MS` of
   * the alert's last send, whether that was delivered or failed: some callers send a failed alert again and some
   * can't (an alert that reached another of the account's devices is done with, and Outlook stops after its last
   * try), and the watch must not depend on which. Every send of an alert has the same ID (`alert-id.ts`) and so the
   * same row in `acks`. Each send writes when it went (`sent_at`) and starts a wait of its own, and a wait that
   * finds a later send's time leaves the watch to that send's wait, so the iPhone always has the full `FALLBACK_MS`
   * from the send that reached it. The row leaves `sent` once, so the watch gets one copy however many times the
   * alert was sent, and none once the iPhone confirmed any of them.
   */
  async send(device: Device, mail: NewMail, target: Target, email: string): Promise<PushOutcome> {
    try {
      const alert = await alertId(this.secret, device.token, target, email);
      const { watchToken } = device;
      if (watchToken === undefined) return await this.toPhone(device, mail, target, alert);
      await this.db
        .prepare(
          `INSERT INTO acks (alert_id, sent_at, delivery) VALUES (?1, ?2, 'sent')
           ON CONFLICT (alert_id) DO UPDATE SET sent_at = excluded.sent_at`,
        )
        .bind(alert, this.now())
        .run();
      const outcome = await this.toPhone(device, mail, target, alert);
      if (outcome === "gone") {
        // The app is gone from the iPhone, so the watch, which needs it, gets nothing either: not now, and not from
        // an earlier send of this alert that is still waiting for the iPhone.
        await this.db.prepare("DELETE FROM acks WHERE alert_id = ?1 AND delivery = 'sent'").bind(alert).run();
      } else {
        this.later(this.fallBack({ ...device, watchToken }, mail, target, alert));
      }
      return outcome;
    } catch (error) {
      console.warn(`Alert send broke off: ${error instanceof Error ? error.message : String(error)}`);
      return "failed";
    }
  }

  /** Sends the alert to the iPhone. A send that broke off before APNs answered is `failed`. */
  private async toPhone(device: Device, mail: NewMail, target: Target, alert: string): Promise<PushOutcome> {
    const recipient = { token: device.token, environment: device.environment, topic: this.topics.app, device: "phone" as const };
    let outcome: PushOutcome;
    try {
      outcome = await sendAlert(this.signer, recipient, mail, target, alert);
    } catch (error) {
      console.warn(`Alert send broke off: ${error instanceof Error ? error.message : String(error)}`);
      return "failed";
    }
    if (outcome === "gone") await forgetDeviceToken(this.db, device.token);
    return outcome;
  }

  /**
   * Waits for the iPhone, then sends the alert to the watch, unless the iPhone confirmed it, the watch has it, or the
   * alert was sent again meanwhile, in which case that send's wait decides. It never rejects, since nothing waits for
   * it but the Worker's own lifetime (`later`): a copy that couldn't be sent, or a row that couldn't be written, is
   * logged, and the alert is owed to the watch as before (`Delivery`).
   */
  private async fallBack(device: Device & { watchToken: string }, mail: NewMail, target: Target, alert: string): Promise<void> {
    await this.wait(FALLBACK_MS);
    try {
      if (!(await move(this.db, alert, "sent", "fellBack", this.now() - FALLBACK_MS))) return;
      const outcome = await this.toWatch(device, mail, target, alert);
      if (outcome === "gone") await forgetWatchToken(this.db, device.watchToken);
      if (outcome === "failed") await move(this.db, alert, "fellBack", "sent");
    } catch (error) {
      console.warn(`Watch fallback broke off: ${error instanceof Error ? error.message : String(error)}`);
    }
  }

  /** Sends the alert to the watch. A send that broke off before APNs answered is `failed`. */
  private async toWatch(device: Device & { watchToken: string }, mail: NewMail, target: Target, alert: string): Promise<PushOutcome> {
    const recipient = { token: device.watchToken, environment: device.environment, topic: this.topics.watch, device: "watch" as const };
    try {
      return await sendAlert(this.signer, recipient, mail, target, alert);
    } catch (error) {
      console.warn(`Watch alert send broke off: ${error instanceof Error ? error.message : String(error)}`);
      return "failed";
    }
  }
}

/** Forgets alerts older than a day, in the cron run. */
export async function pruneAlerts(db: D1Database, now: number): Promise<void> {
  await db.prepare("DELETE FROM acks WHERE sent_at < ?1").bind(now - ACK_LIFETIME_MS).run();
}

/**
 * Moves an alert that stands at `from` to `to`, in one conditional write. Returns whether this call moved it. With
 * `sentBy`, only an alert last sent at or before that time (ms since 1970) moves.
 */
async function move(
  db: D1Database,
  alert: string,
  from: Delivery,
  to: Delivery,
  sentBy = Number.MAX_SAFE_INTEGER,
): Promise<boolean> {
  const result = await db
    .prepare("UPDATE acks SET delivery = ?3 WHERE alert_id = ?1 AND delivery = ?2 AND sent_at <= ?4")
    .bind(alert, from, to, sentBy)
    .run();
  return result.meta.changes === 1;
}

/**
 * Records that the iPhone has the alert, whether it was still waited for or its copy already went to the watch.
 * Returns whether this call recorded it.
 */
export async function confirm(db: D1Database, alert: string): Promise<boolean> {
  const result = await db
    .prepare("UPDATE acks SET delivery = 'confirmed' WHERE alert_id = ?1 AND delivery IN ('sent', 'fellBack')")
    .bind(alert)
    .run();
  return result.meta.changes === 1;
}

/** Alerts sent with the Worker's own signer and topics. `later` keeps the request, run or object alive for a fallback. */
export function alertsFor(env: Env, later: (work: Promise<unknown>) => void): Alerts {
  return new Alerts(env.DB, signerFor(env), { app: env.APNS_TOPIC, watch: env.APNS_WATCH_TOPIC }, env.EMAIL_HMAC_SECRET, later);
}
