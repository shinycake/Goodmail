import { type Arrival, decodeEncodedWords, type NewMail, NONE, RETRY, senderName } from "./new-mail";
import { TOKEN_TIMEOUT_MS, timeLimit } from "./time-limits";

/** The scopes that let a token list an account's history. */
const HISTORY_SCOPES = new Set([
  "https://mail.google.com/",
  "https://www.googleapis.com/auth/gmail.modify",
  "https://www.googleapis.com/auth/gmail.readonly",
  "https://www.googleapis.com/auth/gmail.metadata",
]);
export const GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token";
export const GMAIL_API = "https://gmail.googleapis.com/gmail/v1/users/me";

/** A history ID as Gmail writes one: an unsigned 64-bit number in decimal. */
export const HISTORY_ID = /^\d{1,20}$/;

/**
 * A history ID as the relay keeps and compares it: 20 digits, zero-padded. History IDs are unsigned 64-bit, more than a
 * JavaScript number holds, and padded text orders as the numbers do.
 */
export function historyPosition(historyId: string): string {
  return historyId.padStart(20, "0");
}

/** Whether a token with `scopes` can list history. */
export function readsHistory(scopes: string[]): boolean {
  return scopes.some((scope) => HISTORY_SCOPES.has(scope));
}

/** Google refused the token (revoked, or expired as Testing-mode grants do after 7 days): forget it. */
export class GrantRevoked extends Error {}

export interface AccessToken {
  value: string;
  /** Milliseconds since 1970. */
  expiresAt: number;
  scopes: string[];
}

/** Refreshes `refreshToken` with the iOS client, which has no secret. */
export async function refreshAccessToken(refreshToken: string, clientId: string, now: number): Promise<AccessToken> {
  const response = await fetch(GOOGLE_TOKEN_URL, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "refresh_token", refresh_token: refreshToken, client_id: clientId }),
    signal: timeLimit(TOKEN_TIMEOUT_MS),
  });
  const body = (await response.json().catch(() => ({}))) as {
    access_token?: unknown;
    expires_in?: unknown;
    scope?: unknown;
    error?: unknown;
  };
  if (response.status === 400 && body.error === "invalid_grant") throw new GrantRevoked();
  if (!response.ok || typeof body.access_token !== "string") {
    throw new Error(`token refresh failed with ${response.status}`);
  }
  const expiresIn = typeof body.expires_in === "number" ? body.expires_in : 3600;
  return {
    value: body.access_token,
    expiresAt: now + expiresIn * 1000,
    scopes: typeof body.scope === "string" ? body.scope.split(" ").filter(Boolean) : [],
  };
}

/** The address the token belongs to, and the mailbox's history ID now. */
export async function profile(token: AccessToken): Promise<{ address: string; historyId: string }> {
  const response = await fetch(`${GMAIL_API}/profile`, {
    headers: { authorization: `Bearer ${token.value}` },
    signal: timeLimit(TOKEN_TIMEOUT_MS),
  });
  if (!response.ok) throw new Error(`profile failed with ${response.status}`);
  const body = (await response.json()) as { emailAddress?: unknown; historyId?: unknown };
  if (typeof body.emailAddress !== "string") throw new Error("profile has no address");
  const historyId = typeof body.historyId === "number" ? String(body.historyId) : body.historyId;
  if (typeof historyId !== "string" || !HISTORY_ID.test(historyId)) throw new Error("profile has no history ID");
  return { address: body.emailAddress, historyId };
}

/** The most messages a check reads one by one: the newest the history added. Older ones are left to the device. */
const MOST_CHECKED = 20;

/**
 * The most pages of history a check lists, a hundred records each. An account this far behind hasn't been checked for
 * a long time, as after weeks without a device, and what its history added is old mail by now.
 */
export const MOST_PAGES = 5;

/**
 * What a check of Gmail's history found: an `Arrival` whose mail also says where the history added it (a
 * `historyPosition`), which is how the relay tells an email it already alerted for (`gmail-progress.ts`), or
 * `behind` when the relay is too far behind in the history to say what arrived: it goes on for more than `MOST_PAGES`,
 * or starts before what Gmail still keeps. Asking again changes neither, and an alert for mail that old would be
 * stale, so nothing alerts and the account moves on.
 */
export type InboxArrival =
  | Exclude<Arrival, { kind: "mail" }>
  | (Extract<Arrival, { kind: "mail" }> & { addedAt: string })
  | { kind: "behind" };

const BEHIND = { kind: "behind" } as const satisfies InboxArrival;

/**
 * The mail Gmail's history after `since` (a `historyPosition`) added to the Inbox that the app alerts for
 * (`alertsFor`), read as it is now, however much newer than the notification that asked: the newest is the one the
 * history added last. A read, archive, delete or label change, and mail read or deleted before the check are `none`.
 * `retry` when Gmail can't say yet. Every request carries `limit`, the time the whole check has (`time-limits.ts`),
 * and the check rejects when it runs out.
 */
export async function inboxArrival(
  token: AccessToken,
  since: string,
  primaryOnly: boolean,
  limit: AbortSignal,
): Promise<InboxArrival> {
  const listing = await addedSince(token, since, limit);
  if (listing.kind !== "listed") return listing;
  const newest = listing.added.slice(-MOST_CHECKED);
  const states = await Promise.all(
    newest.map(async ([id, addedAt]) => ({ id, addedAt, state: await messageState(token, id, primaryOnly, limit) })),
  );
  if (states.some(({ state }) => state === "retry")) return RETRY;
  for (const { id, addedAt, state } of states.reverse()) {
    if (typeof state === "object") return { kind: "mail", newest: state, id, addedAt };
  }
  return NONE;
}

/**
 * What listing the history came to: the messages it added to the Inbox, each with the position of the record that
 * added it last, oldest first; or why there is no such list.
 */
type Listing = { kind: "listed"; added: [id: string, addedAt: string][] } | { kind: "retry" } | { kind: "behind" };

/** Lists what the history after `since` added to the Inbox, page by page, to its end or `MOST_PAGES`. */
async function addedSince(token: AccessToken, since: string, limit: AbortSignal): Promise<Listing> {
  const startHistoryId = since.replace(/^0+(?=\d)/, "");
  // History lists oldest first, so a message added again moves to the end, where the newest are.
  const added = new Map<string, string>();
  let pageToken: string | undefined;
  for (let page = 0; page < MOST_PAGES; page++) {
    const query = new URLSearchParams({ startHistoryId, historyTypes: "messageAdded", labelId: "INBOX", maxResults: "100" });
    if (pageToken !== undefined) query.set("pageToken", pageToken);
    const response = await fetch(`${GMAIL_API}/history?${query}`, {
      headers: { authorization: `Bearer ${token.value}` },
      signal: limit,
    });
    if (response.status === 404) {
      console.warn("Gmail history too old to check");
      return BEHIND;
    }
    if (!response.ok) return RETRY;
    const body = (await response.json()) as {
      history?: { id?: unknown; messagesAdded?: { message?: { id?: unknown } }[] }[];
      nextPageToken?: unknown;
    };
    for (const record of body.history ?? []) {
      for (const { message } of record.messagesAdded ?? []) {
        if (typeof message?.id !== "string") continue;
        if (typeof record.id !== "string" || !HISTORY_ID.test(record.id)) {
          console.warn("Gmail history record without an ID");
          return RETRY;
        }
        added.delete(message.id);
        added.set(message.id, historyPosition(record.id));
      }
    }
    if (typeof body.nextPageToken !== "string") return { kind: "listed", added: [...added] };
    pageToken = body.nextPageToken;
  }
  console.warn(`Gmail history longer than ${MOST_PAGES} pages`);
  return BEHIND;
}

/**
 * The message as the app would alert for it now, `quiet` when it wouldn't (or it is gone), `retry` when Gmail didn't
 * hand it over. Only an answer that may be different next time is `retry`: the account's history is checked no
 * further until the check gets through (`gmail-progress.ts`), so a message that can be read but never alerted for must
 * not hold up the mail after it.
 */
async function messageState(
  token: AccessToken,
  id: string,
  primaryOnly: boolean,
  limit: AbortSignal,
): Promise<NewMail | "quiet" | "retry"> {
  const query = new URLSearchParams([["format", "metadata"], ["metadataHeaders", "From"], ["metadataHeaders", "Subject"]]);
  const response = await fetch(`${GMAIL_API}/messages/${encodeURIComponent(id)}?${query}`, {
    headers: { authorization: `Bearer ${token.value}` },
    signal: limit,
  });
  if (response.status === 404) return "quiet";
  if (!response.ok) return "retry";
  const message = (await response.json()) as {
    threadId?: unknown;
    labelIds?: unknown;
    payload?: { headers?: { name?: unknown; value?: unknown }[] };
  };
  // Gmail leaves the list out of a message that has no label, as one read and archived before the check may be.
  const { labelIds = [] } = message;
  if (!Array.isArray(labelIds)) return "retry";
  if (!alertsFor(labelIds, primaryOnly)) return "quiet";
  const header = (name: string) =>
    message.payload?.headers?.find((entry) => typeof entry.name === "string" && entry.name.toLowerCase() === name)
      ?.value;
  const from = header("from");
  // No alert can be made without a sender (new-mail.ts), as for Outlook and IMAP mail without one.
  if (typeof from !== "string" || from.trim() === "") return "quiet";
  const subject = header("subject");
  return {
    sender: senderName(from),
    subject: typeof subject === "string" ? decodeEncodedWords(subject) : "",
    ...(typeof message.threadId === "string" && { threadID: message.threadId }),
  };
}

/** Gmail's categories other than Primary, whose mail a Primary Only account doesn't alert for. */
const OTHER_CATEGORIES = ["CATEGORY_PROMOTIONS", "CATEGORY_SOCIAL", "CATEGORY_UPDATES", "CATEGORY_FORUMS"];

/**
 * The app alerts for unread Inbox mail, as Apple Mail does, from the Primary category alone when `primaryOnly`. Mail
 * the account sent itself alerts too when it lands unread in the Inbox.
 */
export function alertsFor(labelIds: unknown[], primaryOnly: boolean): boolean {
  const inPrimary = !OTHER_CATEGORIES.some((category) => labelIds.includes(category));
  return labelIds.includes("INBOX") && labelIds.includes("UNREAD") && (!primaryOnly || inPrimary);
}
