import { encodeUtf8, toHex } from "./encoding";
import type { Target } from "./new-mail";

/**
 * The ID of the alert for one email on one device: the same every time the relay sends that device an alert for that
 * email, and another for any other email, device or account. An alert that didn't go out is sent again by whoever
 * sent it (Pub/Sub's redelivery, the next IMAP check, Outlook's next try), so belonging to the email is what makes
 * every try one alert: the tries share one row in `acks`, so the iPhone's confirmation of any of them counts for all
 * and the watch is handed the alert once however many there were (`fallback.ts`). The watch's copies also collapse
 * under it. The iPhone's sends don't: each has a collapse ID of its own (`sendAlert` says why).
 *
 * `email` is the mail service's own ID of the email (`Arrival`). The ID is an HMAC of all three under the relay's
 * secret, so nobody can work it out and confirm an alert in the iPhone's place (`acks.ts`), and it says nothing
 * about the email. It is laid out as a UUID, lowercase, which is what the iPhone's extension takes an alert's ID to
 * be (`AlertReceipt` in the app).
 */
export async function alertId(secret: string, deviceToken: string, target: Target, email: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", encodeUtf8(secret), { name: "HMAC", hash: "SHA-256" }, false, [
    "sign",
  ]);
  const account = "accountID" in target ? target.accountID : target.account;
  // JSON keeps the three apart whatever characters a service puts in an ID.
  const named = JSON.stringify(["goodmail alert v1", deviceToken, account, email]);
  const hex = toHex(await crypto.subtle.sign("HMAC", key, encodeUtf8(named)));
  return [hex.slice(0, 8), hex.slice(8, 12), hex.slice(12, 16), hex.slice(16, 20), hex.slice(20, 32)].join("-");
}
