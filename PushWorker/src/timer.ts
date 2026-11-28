/**
 * The relay's timer. Everything that waits does so through it unless it is handed a wait of its own: a watch's wait
 * for its iPhone (`fallback.ts`), the gap between quiet pushes (`handled.ts`), Outlook's waits between tries
 * (`outlook-alerts.ts`) and a Gmail notification's wait for the request that holds its email's lease
 * (`gmail-notification.ts`). A test that goes through the Worker's routes, where nothing can be handed a clock, puts
 * its own wait here, so it takes no real time.
 */
export const timer = {
  wait(ms: number): Promise<void> {
    return new Promise((resolve) => setTimeout(resolve, ms));
  },
};
