import type { Env } from "./env";
import type { Alerts } from "./fallback";
import type { GraphSubscription } from "./graph";
import { sendHandled } from "./handled";
import type { OutlookGrants } from "./outlook";
import { outlookCheck } from "./shared";
import { APNS_TIMEOUT_MS, GRAPH_CHECK_MS, TOKEN_TIMEOUT_MS } from "./time-limits";
import { timer } from "./timer";

/**
 * The waits before the second and third try at a notification's mail. Graph is answered before the first try, as it
 * wants within seconds, and never sends a notification again, so these tries are all the mail gets. They run after the
 * response, where a Worker may go on for half a minute, so the waits are short and a try is only made when it is sure
 * to fit (`AFTER_RESPONSE_MS`).
 */
export const RETRY_DELAYS_MS: readonly number[] = [2_000, 4_000];

/**
 * How long the tries may take together. Cloudflare lets a Worker go on for 30 seconds after it answered; 2 are left
 * for what happens around the tries, the reads from D1 before the first and the writes after the last, which have
 * no time limit of their own.
 *
 * One try takes 10 s at its slowest, with every request running to its time limit (`time-limits.ts`): 3 s for the
 * token, 4 s to read the mail and 3 s for the alert (`TRY_MS`). The first try always fits. A later try is made only
 * if, started after its wait, it would still end inside the 28 s at its slowest: `elapsed + wait + TRY_MS`. So tries
 * of up to 6 seconds each are all made, at their slowest ending at 6, 14 and 24 s, and tries that fail fast, as
 * nearly all do, end within a few seconds. Two tries that ran to their limits, 22 s in, leave no room for a third,
 * which could end at 36 s.
 *
 * The watch's copy of the alert is not counted. It goes out 8 s after the last send (`fallback.ts`) and takes up to
 * 3 s, so after tries that fail fast it has all the time it needs, and after a last try that ended later than 17 s
 * in it may be cut off. That is deliberate: a try given up to keep time for the watch's copy loses the alert on the
 * iPhone and the watch for certain, to protect a copy the watch only needs when the iPhone stays silent.
 */
const AFTER_RESPONSE_MS = 28_000;
const TRY_MS = TOKEN_TIMEOUT_MS + GRAPH_CHECK_MS + APNS_TIMEOUT_MS;

/** What a notification batch named for one subscription: the messages it called created, and whether others changed. */
export interface Named {
  created: string[];
  changed: boolean;
}

/**
 * How one try ended: `done` when the alert reached APNs or the device is gone, `nothing` when no mail needs an alert,
 * `again` when the mail couldn't be read yet or its alert didn't go out.
 */
type Try = "done" | "nothing" | "again";

/**
 * Sends the alerts for Graph's notifications. `wait` is the pause between tries and `now` the clock the time left is
 * read from; tests pass their own.
 */
export class OutlookAlerts {
  constructor(
    private readonly wait: (ms: number) => Promise<void> = (ms) => timer.wait(ms),
    private readonly now: () => number = () => Date.now(),
  ) {}

  /**
   * Alerts `subscription`'s device for the newest message a batch named as created that the app alerts for
   * (`new-mail.ts`). A try that couldn't read the mail, or whose alert didn't go out, is made again after each of
   * `RETRY_DELAYS_MS` while there is time, reading the mail as it is by then, so mail read meanwhile no longer
   * alerts. After the last try the mail is given up, and the device learns of it when it next syncs.
   *
   * When the batch named mail that changed or left the Inbox and the first try sent no alert, the device gets the
   * quiet push at once, before any other try, so it takes down the alerts it no longer needs (`handled.ts`) however
   * the tries end. An alert that goes out later takes them down too, which costs nothing.
   */
  async alert(env: Env, alerts: Alerts, grants: OutlookGrants, subscription: GraphSubscription, named: Named): Promise<void> {
    const started = this.now();
    const target = { accountID: subscription.account };
    const attempt = async (): Promise<Try> => {
      if (named.created.length === 0) return "nothing";
      const arrival = await outlookCheck.arrival(grants, env.OUTLOOK_CLIENT_ID, subscription.account, named.created);
      if (arrival.kind === "retry") return "again";
      if (arrival.kind === "none") return "nothing";
      const outcome = await alerts.send(subscription.device, arrival.newest, target, arrival.id);
      return outcome === "failed" ? "again" : "done";
    };

    const tries: Try[] = [await attempt()];
    // The alert's own catch-up takes down what was dealt with too, once it reached the device.
    const quiet = tries[0] !== "done" && named.changed ? sendHandled(env, subscription.device, target) : Promise.resolve();
    for (const delay of RETRY_DELAYS_MS) {
      if (tries.at(-1) !== "again") break;
      if (this.now() - started + delay + TRY_MS > AFTER_RESPONSE_MS) break;
      await this.wait(delay);
      tries.push(await attempt());
    }
    if (tries.at(-1) === "again") console.warn(`Outlook alert given up after ${tries.length} tries`);
    await quiet;
  }
}
