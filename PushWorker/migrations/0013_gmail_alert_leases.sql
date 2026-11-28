-- Gmail: the alerts being sent right now, so an email alerts once however many notifications find it, and a second
-- email alerts however soon after the first (src/gmail-progress.ts). One row per email whose alert a request is
-- sending: `added_at` is the history ID at which the email was added to the Inbox, as 20-digit zero-padded text like
-- `deliveries.history_id`, and `at` is when the request took the lease, in milliseconds since 1970. The request
-- deletes its row when the alert is delivered or failed; a row left behind by a request that died stops counting
-- 15 seconds after `at`, and is deleted once the account is checked past it. Nothing about the mail itself.
--
-- `deliveries.history_id` keeps its name and now holds the history ID the account is checked through: it moves only
-- when a check found nothing to alert for or its alert reached a device, where it used to move as each notification
-- arrived.
--
-- This replaces `push_times`, which dropped any push within 15 seconds of the last one. That table is left in place,
-- unread and unwritten, so the build before this one keeps working until it is replaced; a later migration drops it.
-- The build before this one never touches the new table.
CREATE TABLE gmail_alert_leases (
    account  TEXT    NOT NULL,
    added_at TEXT    NOT NULL,
    at       INTEGER NOT NULL,
    PRIMARY KEY (account, added_at)
);
