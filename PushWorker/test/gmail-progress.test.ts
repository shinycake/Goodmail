import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { historyPosition } from "../src/gmail";
import { checkedThrough, claimAlert, LEASE_MS, releaseAlert, settle } from "../src/gmail-progress";

const ACCOUNT = "account-1";
const NOW = 1_800_000_000_000;
const at = (historyId: number) => historyPosition(String(historyId));
const claim = (addedAt: number, now = NOW) => claimAlert(env.DB, ACCOUNT, at(addedAt), now);
/** Claims the alert for the email added at `addedAt`, which the test expects to win. */
async function lease(addedAt: number, now = NOW) {
  const claimed = await claim(addedAt, now);
  if (claimed.kind !== "won") throw new Error(`the claim was ${claimed.kind}`);
  return claimed.lease;
}
async function leased(): Promise<string[]> {
  const { results } = await env.DB.prepare("SELECT added_at FROM gmail_alert_leases ORDER BY added_at").all<{ added_at: string }>();
  return results.map((row) => row.added_at);
}

beforeEach(async () => {
  await env.DB.batch([env.DB.prepare("DELETE FROM deliveries"), env.DB.prepare("DELETE FROM gmail_alert_leases")]);
});

describe("how far a Gmail account is checked", () => {
  it("only moves forward", async () => {
    expect(await checkedThrough(env.DB, ACCOUNT)).toBeNull();
    await settle(env.DB, ACCOUNT, at(12));
    await settle(env.DB, ACCOUNT, at(11));
    expect(await checkedThrough(env.DB, ACCOUNT)).toBe(at(12));
    await settle(env.DB, ACCOUNT, at(1000));
    expect(await checkedThrough(env.DB, ACCOUNT)).toBe(at(1000));
  });

  it("drops the leases it passes, whoever left them, and keeps the ones beyond", async () => {
    await lease(12);
    await lease(14);
    await settle(env.DB, ACCOUNT, at(13));
    expect(await leased()).toEqual([at(14)]);
    // A settle that moves nothing still clears what the account is already checked past.
    await settle(env.DB, ACCOUNT, at(13));
    await settle(env.DB, ACCOUNT, at(10));
    expect(await leased()).toEqual([at(14)]);
  });
});

describe("the lease on an email's alert", () => {
  it("is won once, however many requests found the email", async () => {
    const claims = await Promise.all([claim(12), claim(12), claim(12)]);
    expect(claims.map((claimed) => claimed.kind).sort()).toEqual(["leased", "leased", "won"]);
  });

  it("records nothing about how far the account is checked", async () => {
    await lease(12);
    expect(await checkedThrough(env.DB, ACCOUNT)).toBeNull();
  });

  it("goes to a newer email while an older one's alert is on its way, and not to an older one meanwhile", async () => {
    await lease(12);
    await lease(14);
    expect(await claim(13)).toEqual({ kind: "leased" });
    expect(await claim(12)).toEqual({ kind: "leased" });
  });

  it("isn't won for an email the account is already checked through", async () => {
    await settle(env.DB, ACCOUNT, at(20));
    expect(await claim(20)).toEqual({ kind: "checked" });
    expect(await claim(15)).toEqual({ kind: "checked" });
    expect((await claim(21)).kind).toBe("won");
  });

  it("can be won again once it is given back", async () => {
    await releaseAlert(env.DB, await lease(12));
    expect((await claim(12)).kind).toBe("won");
  });

  it("stays held when a newer email's lease is given back", async () => {
    await lease(60);
    await releaseAlert(env.DB, await lease(62));
    // The older email's alert is still on its way: no other request may send it too.
    expect(await claim(60)).toEqual({ kind: "leased" });
    expect(await leased()).toEqual([at(60)]);
  });

  it("stays with a newer email when an older one's is given back", async () => {
    const older = await lease(12);
    await lease(14);
    await releaseAlert(env.DB, older);
    expect(await claim(14)).toEqual({ kind: "leased" });
    expect(await claim(13)).toEqual({ kind: "leased" });
  });

  it("is taken over once it has been held for longer than any request lives", async () => {
    const abandoned = await lease(12);
    expect(await claim(12, NOW + LEASE_MS - 1)).toEqual({ kind: "leased" });
    await lease(12, NOW + LEASE_MS);
    // The request that held it first, were it still alive, can't give back the lease another request now holds.
    await releaseAlert(env.DB, abandoned);
    expect(await claim(12, NOW + LEASE_MS + 1)).toEqual({ kind: "leased" });
  });

  it("isn't blocked by a newer email's lease that nobody holds any more", async () => {
    await lease(14);
    expect((await claim(12, NOW + LEASE_MS)).kind).toBe("won");
  });
});
