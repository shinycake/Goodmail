// WebKit shows a page once a layout finds a couple of hundred characters of text or a decoded picture in it, or once
// the page has loaded. A newsletter is mostly pictures whose sizes it sets, so their loads lay nothing out again, and
// with little text of its own the card stayed blank until every picture had loaded, for seconds. One layout with a
// run of hidden characters lets the page show as soon as it is parsed; WebKit keeps that decision, so they go again.
if (READER) {
  const filler = document.createElement('div');
  filler.setAttribute('aria-hidden', 'true');
  filler.style.cssText = 'position: absolute; left: -10000px; top: 0; width: 1px; height: 1px; overflow: hidden; '
    + 'color: transparent; font: 1px/1px system-ui';
  filler.textContent = '.'.repeat(256);
  document.body.append(filler);
  filler.getBoundingClientRect();
  filler.remove();
}
