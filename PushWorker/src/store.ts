import type { ApnsEnvironment, Device } from "./apns";
import { encodeUtf8, toHex } from "./encoding";

/** The account ID stored in D1: HMAC-SHA256 of the lowercased address, so the database never holds emails. */
export async function accountId(email: string, secret: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", encodeUtf8(secret), { name: "HMAC", hash: "SHA-256" }, false, [
    "sign",
  ]);
  return toHex(await crypto.subtle.sign("HMAC", key, encodeUtf8(email.trim().toLowerCase())));
}

export async function registerDevice(db: D1Database, account: string, device: Device, now: number): Promise<void> {
  await db
    .prepare(
      `INSERT INTO devices (account, device_token, environment, updated_at, watch_token) VALUES (?1, ?2, ?3, ?4, ?5)
       ON CONFLICT (account, device_token) DO UPDATE SET environment = excluded.environment,
         updated_at = excluded.updated_at, watch_token = excluded.watch_token`,
    )
    .bind(account, device.token, device.environment, now, device.watchToken ?? null)
    .run();
}

export async function unregisterDevice(db: D1Database, account: string, token: string): Promise<void> {
  await db.prepare("DELETE FROM devices WHERE account = ?1 AND device_token = ?2").bind(account, token).run();
}

export async function devicesFor(db: D1Database, account: string): Promise<Device[]> {
  const { results } = await db
    .prepare("SELECT device_token, environment, watch_token FROM devices WHERE account = ?1")
    .bind(account)
    .all<{ device_token: string; environment: ApnsEnvironment; watch_token: string | null }>();
  return results.map((row) => device(row.device_token, row.environment, row.watch_token));
}

/** A stored device, with its watch's token when it registered one. */
export function device(token: string, environment: ApnsEnvironment, watchToken: string | null): Device {
  return watchToken === null ? { token, environment } : { token, environment, watchToken };
}
