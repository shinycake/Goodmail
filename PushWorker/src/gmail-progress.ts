import { historyPosition } from "./gmail";
import type { GmailGrants } from "./grants";
import { APNS_TIMEOUT_MS } from "./time-limits";

/**
 * How far the relay has got through each Gmail account's history, and which alerts are being sent right now.
 * Positions are `historyPosition`s.
 *
 * `deliveries.history_id` is the position the account is checked through: everything the history added to the Inbox
 * up to there is dealt with, alerted for or needing no alert when it was checked. Every check starts there and reads
 * on to the mailbox as it is now, and only a check that got through moves it: one that found nothing to alert for, or
 * whose alert reached a device. A check that couldn't read the mailbox, or whose alert reached no device, leaves it
 * where it is, so Pub/Sub's redelivery and every later notification check the same stretch again, and no mail between
 * two notifications is skipped.
 *
 * Checks overlap, because each reads to the end of the mailbox and several notifications are handled at once, so the
 * same email is found more than once. The request that sends an email's alert first takes a lease on it: a row in
 * `gmail_alert_leases` for the position the history added the email at. A lease ends in one of three ways:
 * - Its holder deletes it, having delivered the alert (the account is then checked through the email) or failed to.
 *   A request deletes its own lease and no other, so one email's failed alert never frees another email's.
 * - The account is checked past it, by a request that delivered the alert for a newer email. The device then catches
 *   up on the older email by itself, so nothing depends on that lease any more; its holder's alert, if it still
 *   arrives, is that email's first and only one from the relay.
 * - It runs out (`LEASE_MS`), and the next request that finds the email takes it over.
 *
 * An email alerts only when it lies beyond the position the account is checked through and no request holds a lease
 * on it or on a newer email, which is by the email's place in the history and never by time: a second email alerts
 * however soon after the first, and an older one than the one being alerted for is left to the device, which catches
 * up on everything before the email it is alerted for.
 *
 * Nothing records that an alert was sent except the position the account is checked through, so there is no state a
 * request can leave behind that silences an email for good: a request that died holding a lease holds it only until
 * the lease runs out (`LEASE_MS`).
 */

/**
 * How long a lease lasts when nobody gives it back. A lease must outlive the request that holds it, or another
 * request takes it over and the email alerts twice. Between taking the lease and giving it back a request waits on
 * one thing with a time limit, the sends to APNs, which go out together and each give up after `APNS_TIMEOUT_MS`; the
 * rest are a handful of D1 writes that take milliseconds each. Five times that limit leaves the writes four-fifths of
 * the lease. It must also be short: for this long after a request died holding a lease, its email's notifications
 * are only asked for again, and the email has no alert.
 */
export const LEASE_MS = 5 * APNS_TIMEOUT_MS;

/** The position `account` is checked through, or null before its first check. */
export async function checkedThrough(db: D1Database, account: string): Promise<string | null> {
  const row = await db
    .prepare("SELECT history_id FROM deliveries WHERE account = ?1")
    .bind(account)
    .first<{ history_id: string }>();
  return row?.history_id ?? null;
}

/**
 * Where `account`'s next check starts: the position it is checked through, or, for an account nothing was recorded
 * for yet, the history ID the app's token was stored at, since no notification says what came before it. Storing a
 * first token records that position itself (`grant-routes.ts`); a token stored by a build before that one has only
 * this. Null when there is neither, as for an account whose token the relay doesn't hold.
 */
export async function checkStart(db: D1Database, grants: GmailGrants, account: string): Promise<string | null> {
  const checked = await checkedThrough(db, account);
  if (checked !== null) return checked;
  const { historyId } = await grants.settings(account);
  return historyId === null ? null : historyPosition(historyId);
}

/**
 * Records that `account` is checked through `position`, in one conditional write that only ever moves forward, so
 * requests that finish out of turn can't take it back. The leases at or before where the account is then checked
 * through go with it, in the same transaction: the lease of the request whose alert was delivered, and any a request
 * that died left behind.
 */
export async function settle(db: D1Database, account: string, position: string): Promise<void> {
  await db.batch([
    db
      .prepare(
        `INSERT INTO deliveries (account, history_id) VALUES (?1, ?2)
         ON CONFLICT (account) DO UPDATE SET history_id = excluded.history_id
         WHERE excluded.history_id > deliveries.history_id`,
      )
      .bind(account, position),
    db
      .prepare(
        `DELETE FROM gmail_alert_leases
         WHERE account = ?1 AND added_at <= (SELECT history_id FROM deliveries WHERE account = ?1)`,
      )
      .bind(account),
  ]);
}

/** One request's lease on the alert for the email the history added at `addedAt`, taken at `at` (ms since 1970). */
export interface AlertLease {
  account: string;
  addedAt: string;
  at: number;
}

/**
 * What came of asking for the alert of an email:
 * - `won`: this request holds the lease, and sends the alert.
 * - `checked`: the account is already checked through the email, so it has its alert or needed none.
 * - `leased`: another request is sending the alert for it, or for a newer email, and hasn't said how it went.
 */
export type AlertClaim = { kind: "won"; lease: AlertLease } | { kind: "checked" } | { kind: "leased" };

/**
 * Asks for the alert of the email added at `addedAt`, at `now`, in one transaction, so of the requests that found the
 * email only one sends. The lease is won when the email lies beyond the position the account is checked through and
 * no lease younger than `LEASE_MS` is held on it or on a newer email. One older than that on the same email belonged
 * to a request that is gone, and is taken over.
 */
export async function claimAlert(db: D1Database, account: string, addedAt: string, now: number): Promise<AlertClaim> {
  const [claim, progress] = await db.batch<{ history_id: string }>([
    db
      .prepare(
        `INSERT INTO gmail_alert_leases (account, added_at, at)
         SELECT ?1, ?2, ?3
         WHERE ?2 > COALESCE((SELECT history_id FROM deliveries WHERE account = ?1), '')
           AND NOT EXISTS (
             SELECT 1 FROM gmail_alert_leases WHERE account = ?1 AND added_at >= ?2 AND at > ?3 - ?4
           )
         ON CONFLICT (account, added_at) DO UPDATE SET at = excluded.at`,
      )
      .bind(account, addedAt, now, LEASE_MS),
    db.prepare("SELECT history_id FROM deliveries WHERE account = ?1").bind(account),
  ]);
  if (claim?.meta.changes === 1) return { kind: "won", lease: { account, addedAt, at: now } };
  const checked = progress?.results[0]?.history_id;
  return checked !== undefined && addedAt <= checked ? { kind: "checked" } : { kind: "leased" };
}

/**
 * Gives back the lease of a request whose alert reached no device, so the notification's redelivery, or the next
 * one, alerts for the email. Only the request's own lease: one another request took over since is left alone.
 */
export async function releaseAlert(db: D1Database, lease: AlertLease): Promise<void> {
  await db
    .prepare("DELETE FROM gmail_alert_leases WHERE account = ?1 AND added_at = ?2 AND at = ?3")
    .bind(lease.account, lease.addedAt, lease.at)
    .run();
}
