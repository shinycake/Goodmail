/** The requests the code under test made without a time limit, by URL. */
const unlimited: string[] = [];

/**
 * Notes a request the code under test made, as each test file's fake `fetch` does first: one sent without an
 * `AbortSignal` has no time limit, so it can hang for as long as the other side likes.
 */
export function noteTimeLimit(input: RequestInfo | URL, init: RequestInit | undefined): void {
  if (!(init?.signal instanceof AbortSignal)) unlimited.push(input instanceof Request ? input.url : String(input));
}

/** The requests noted without a time limit since the last call. */
export function requestsWithoutTimeLimit(): string[] {
  return unlimited.splice(0);
}

/** What `fetch` rejects with when its time limit passes. */
export function timedOut(): DOMException {
  return new DOMException("The operation was aborted due to timeout", "TimeoutError");
}
