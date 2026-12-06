// A bar along the bottom of the page (where it covers the least) with the installer's current step (SW_STEPS, written by
// open-dashboard.sh). It sits in its own shadow root so the page's styles don't change it.
(() => {
  if (typeof SW_STEPS !== 'string' || !SW_STEPS || document.getElementById('sw-maker-installer-steps')) return;
  const host = document.createElement('div');
  host.id = 'sw-maker-installer-steps';
  host.style.cssText = 'position:fixed;bottom:0;left:0;right:0;z-index:2147483647;';
  const root = host.attachShadow({mode: 'closed'});
  const bar = document.createElement('div');
  bar.style.cssText = 'display:flex;gap:16px;align-items:flex-start;padding:10px 16px;background:#1f2937;color:#fff;' +
    'font:14px/1.45 -apple-system,BlinkMacSystemFont,sans-serif;box-shadow:0 -2px 8px rgba(0,0,0,.35);';
  const text = document.createElement('div');
  text.style.cssText = 'flex:1;white-space:pre-line;';
  const title = document.createElement('strong');
  title.textContent = 'SolidWorks Maker Installer\n';
  text.append(title, SW_STEPS);
  const close = document.createElement('button');
  close.textContent = 'Hide';
  close.style.cssText = 'background:transparent;color:#fff;border:1px solid #9ca3af;border-radius:4px;padding:2px 8px;cursor:pointer;font:inherit;';
  close.addEventListener('click', () => host.remove());
  bar.append(text, close);
  root.append(bar);
  document.documentElement.append(host);
})();
