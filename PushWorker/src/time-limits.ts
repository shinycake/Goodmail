/**
 * How long the relay waits for the services it calls. `fetch` has no limit of its own, so without one a service that
 * stops answering holds the request for as long as it likes: past Pub/Sub's 30-second wait for an answer, past the
 * half minute a Worker may go on after it answered, and past the lease on an alert (`gmail-progress.ts`). Every
 * `fetch` the relay makes carries one of these, and a request that runs out of time fails as one the service refused
 * does: the mail is read again, or the alert sent again, by whoever tries next.
 *
 * A Gmail notification's worst case is 23 seconds of waiting on others, inside Pub/Sub's 30: 3 for Google's keys and
 * 3 for the account's token (`TOKEN_TIMEOUT_MS` each, both usually cached), 10 for the check, 4 waiting for another
 * request that holds the email's lease (`HOLDER_WAIT_MS` in `gmail-notification.ts`), and 3 for the alert. Its reads
 * and writes in D1 come on top. D1 has no time limit the relay can set; they take milliseconds each, and the 7
 * seconds left are for them.
 */

/** One request to APNs. It answers in well under a second when it answers. */
export const APNS_TIMEOUT_MS = 3_000;

/** One request for an access token, at Google or Microsoft, for Google's signing keys, or for a Gmail profile. */
export const TOKEN_TIMEOUT_MS = 3_000;

/** A whole check of a Gmail account: every page of its history and every message read, together. */
export const GMAIL_CHECK_MS = 10_000;

/** One try at an Outlook notification's mail: the Inbox's ID and every message read, together. */
export const GRAPH_CHECK_MS = 4_000;

/** A time limit for `fetch`: it rejects once `ms` have passed, wherever the request has got to. */
export function timeLimit(ms: number): AbortSignal {
  return AbortSignal.timeout(ms);
}
