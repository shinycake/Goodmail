/**
 * How a log line names a watch, a login or an account: the start of its ID or hash, enough to find its rows from the
 * line, and no secret, address or name.
 */
export function label(id: string): string {
  return id.slice(0, 8);
}
