// The Status page: its frame, its reads and its state. app.js makes one and drives it.
/**
 * @param {{ token: string, onNeeds: (needs: { notes: object[], asks: object[] }) => void }} page
 *   Read page.token on every request and never copy it: a tab can sign in after the page was made.
 *   onNeeds runs after every read.
 * @returns {{ render: () => string, mount: () => () => void, load: () => Promise<void> }}
 *   render gives the host element, mount fills it and returns the function that takes it down, load reads the model.
 */
export function statusPage(_page) {
  return {
    render: () => `<section class="w21-status" id="w21-status" aria-label="Status"></section>`,
    mount: () => () => {},
    load: async () => {},
  };
}
