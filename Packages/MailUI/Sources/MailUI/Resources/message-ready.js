// A PDF's page prints once its styles, its fonts and the images it shows have loaded or failed. The document's own
// load also waits on what shows nothing, such as a tracking pixel whose server takes seconds to answer, and the PDF
// doesn't wait for that. The reader shows its page as it comes, so only a PDF's page reports.
if (!READER) {
  const loadOf = (el) => new Promise((resolve) => {
    el.addEventListener('load', resolve, { once: true });
    el.addEventListener('error', resolve, { once: true });
  });
  const settled = (img) => img.complete ? Promise.resolve() : loadOf(img);
  const shows = (el) => el.getClientRects().length > 0;
  // A tracking pixel is 0 or 1 pixel wide or tall, by its attributes or its style.
  const pixel = /^\s*[01](\.0*)?(px)?\s*$/i;
  const tracks = (img) => ['width', 'height'].some((side) =>
    pixel.test(img.getAttribute(side) || '') || pixel.test(img.style.getPropertyValue(side)));
  // A linked stylesheet still loading has no sheet yet, nor has an `@import` in a style element. The page is parsed
  // without waiting for either, and they bring fonts, backgrounds and the layout. One that failed never gets its
  // sheet, which leaves the PDF to wait for the document's load, as it always did.
  const importing = (style) => [...(style.sheet?.cssRules ?? [])]
    .some((rule) => rule instanceof CSSImportRule && !rule.styleSheet);
  const styles = [...document.querySelectorAll('link[rel~="stylesheet" i]')].filter((link) => !link.sheet)
    .concat([...document.querySelectorAll('style')].filter(importing));
  Promise.all(styles.map(loadOf)).then(() => {
    const images = [...document.images].filter((img) => shows(img) && !tracks(img));
    // A background, from a style or a table's `background`, has no element to wait on, so a probe loads it too.
    const backgrounds = new Set([...document.querySelectorAll('*')].filter(shows).flatMap((el) =>
      [...getComputedStyle(el).backgroundImage.matchAll(/url\("([^"]+)"\)/g)].map((match) => match[1])));
    const probes = [...backgrounds].map((url) => {
      const probe = new Image();
      probe.src = url;
      return probe;
    });
    // The page is laid out with its styles, so the fonts it uses are loading by now. `document.fonts.ready` would
    // wait for the document's load.
    const fonts = [...document.fonts].filter((face) => face.status === 'loading')
      .map((face) => face.loaded.catch(() => {}));
    return Promise.all([...fonts, ...[...images, ...probes].map(settled)]);
  }).then(() => window.webkit.messageHandlers[HANDLER].postMessage({ ready: true }));
}
