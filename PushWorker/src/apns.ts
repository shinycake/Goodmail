import { base64Decode, base64UrlEncode, encodeUtf8 } from "./encoding";
import type { Env } from "./env";
import { type AlertDevice, alertPayload, type NewMail, type Target } from "./new-mail";
import { APNS_TIMEOUT_MS, timeLimit } from "./time-limits";

export type ApnsEnvironment = "sandbox" | "production";

export const APNS_ORIGINS: Record<ApnsEnvironment, string> = {
  sandbox: "https://api.sandbox.push.apple.com",
  production: "https://api.push.apple.com",
};

/** Apple rejects tokens older than an hour and throttles ones refreshed more often than every 20 minutes. */
const TOKEN_LIFETIME_MS = 50 * 60 * 1000;

export interface ApnsConfig {
  keyId: string;
  teamId: string;
  /** The .p8 auth key, a PKCS #8 PEM. It signs for every app of the team, so the topic is each send's own. */
  privateKey: string;
}

/** Signs and caches the ES256 provider token APNs expects in `authorization: bearer`. */
export class ApnsSigner {
  private key: Promise<CryptoKey> | undefined;
  private cached: { token: string; issuedAt: number } | undefined;

  constructor(
    readonly config: ApnsConfig,
    private readonly now: () => number = () => Date.now(),
  ) {}

  async token(): Promise<string> {
    const now = this.now();
    if (this.cached && now - this.cached.issuedAt < TOKEN_LIFETIME_MS) return this.cached.token;
    this.key ??= importPrivateKey(this.config.privateKey);
    const header = base64UrlEncode(JSON.stringify({ alg: "ES256", kid: this.config.keyId }));
    const claims = base64UrlEncode(JSON.stringify({ iss: this.config.teamId, iat: Math.floor(now / 1000) }));
    const signature = await crypto.subtle.sign(
      { name: "ECDSA", hash: "SHA-256" },
      await this.key,
      encodeUtf8(`${header}.${claims}`),
    );
    // WebCrypto already returns the raw r‖s form that JWS uses for ES256.
    const token = `${header}.${claims}.${base64UrlEncode(signature)}`;
    this.cached = { token, issuedAt: now };
    return token;
  }
}

function importPrivateKey(pem: string): Promise<CryptoKey> {
  const body = pem.replace(/-----(BEGIN|END) PRIVATE KEY-----/g, "").replace(/\s+/g, "");
  return crypto.subtle.importKey("pkcs8", base64Decode(body), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
}

export interface Device {
  token: string;
  environment: ApnsEnvironment;
  /** The paired Apple Watch's own token, for an alert the iPhone doesn't confirm (ADR-023). Same environment. */
  watchToken?: string;
}

/** `delivered`, `gone` (the token should be removed) or `failed` (anything else; keep the token). */
export type PushOutcome = "delivered" | "gone" | "failed";

/** Where an alert goes: the device's app, or its paired watch's app (ADR-023). */
export interface Recipient {
  token: string;
  environment: ApnsEnvironment;
  topic: string;
  device: AlertDevice;
}

/**
 * Sends the alert for `mail` (`alertPayload`), named `alert` in its payload: the only way the relay reaches a device,
 * so every alert carries a real email's sender and subject.
 *
 * iOS replaces a delivered notification with a later one sent under the same `apns-collapse-id`, and the two devices
 * need opposite things of that:
 * - The iPhone's sends each go under an ID of their own. An alert can reach an iPhone twice, as when the first send
 *   arrived after the relay had given up on it. The app's extension shows mail it already alerted for as a quiet
 *   placeholder, so under one ID the second send would put that placeholder in the place of the alert the reader is
 *   looking at. Apart, the alert stays and the second shows quietly beside it.
 * - The watch's copies go under `alert`, so one that reaches the watch twice shows once. The watch app has no
 *   extension that could turn a copy into a placeholder.
 */
export async function sendAlert(
  signer: ApnsSigner,
  recipient: Recipient,
  mail: NewMail,
  target: Target,
  alert: string,
): Promise<PushOutcome> {
  const response = await fetch(`${APNS_ORIGINS[recipient.environment]}/3/device/${recipient.token}`, {
    method: "POST",
    headers: {
      authorization: `bearer ${await signer.token()}`,
      "apns-push-type": "alert",
      "apns-topic": recipient.topic,
      "apns-priority": "10",
      "apns-collapse-id": recipient.device === "watch" ? alert : crypto.randomUUID(),
      "content-type": "application/json",
    },
    body: JSON.stringify(alertPayload(mail, target, alert, recipient.device)),
    signal: timeLimit(APNS_TIMEOUT_MS),
  });
  if (response.ok) return "delivered";
  const reason = await response
    .json<{ reason?: string }>()
    .then((body) => body.reason)
    .catch(() => undefined);
  if (response.status === 410 || reason === "BadDeviceToken") return "gone";
  console.warn(`APNs ${response.status} ${reason ?? ""}`.trim());
  return "failed";
}

/** Shared by everything this isolate does, so the APNs token is signed rarely. */
let apnsSigner: ApnsSigner | undefined;

/** The isolate's signer, rebuilt only when the APNs secrets change. */
export function signerFor(env: Env): ApnsSigner {
  const config: ApnsConfig = {
    keyId: env.APNS_KEY_ID,
    teamId: env.APNS_TEAM_ID,
    privateKey: env.APNS_PRIVATE_KEY,
  };
  if (!apnsSigner || JSON.stringify(apnsSigner.config) !== JSON.stringify(config)) apnsSigner = new ApnsSigner(config);
  return apnsSigner;
}
