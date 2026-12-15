// Injected by wifi-portal-engine into every frame of a Wi-Fi sign-in page.
// Every 2.5 s it takes one step: tick the "I agree to the terms" checkboxes,
// or, once they're ticked, press the button that accepts and connects. Each
// step is reported to the engine. It never types into fields and never presses
// decline, pay or social-login buttons; a page that can't go further without
// typing is reported as "needs-input" so you get a notification instead.
//
// Rules run in order: your recipes (~/.config/wifi-portal/recipes.json), the
// vendor rules below, then generic text matching.
(() => {
  if (window.__wifiPortal) return;
  window.__wifiPortal = true;

  // Known portal software. Selectors are best-effort; when none match, the
  // generic rules still run.
  const VENDORS = [
    // Cisco Meraki click-through splash: "Continue to the Internet" links to /splash/grant.
    { name: 'Meraki', match: 'network-auth\\.com', click: ['a[href*="/splash/grant"]'] },
    // Cisco ISE hotspot portal (acceptable use policy page).
    { name: 'Cisco ISE', match: '/portal/', tick: ['#ui_aup_agreement_checkbox'], click: ['#ui_aup_accept_button'] },
    // Aruba ClearPass guest pages.
    { name: 'ClearPass', match: '/guest/', tick: ['input[name="visitor_accept_terms"]'] },
  ];

  // Text is normalised first ("accept_terms" -> "accept terms", "Wi-Fi" -> "Wi Fi").
  const AGREE = /\b(agree|accept|consent|acknowledge|terms|conditions|policy|aup|tos|eula|i have read|acceptable use)\b/i;
  const OPTIONAL = /\b(newsletter|marketing|offers?|promo\w*|subscribe|email me|text me|sms|updates|news|remember|keep me|partners?|third part\w*|advert\w*)\b/i;
  const ACCEPT = /\b(i )?(agree|accept)\b/i;
  const CONNECT = /\b(connect|continue|get online|go online|get connected|join|start (browsing|surfing)|access (the )?(internet|wi ?fi|web)|free (wi ?fi|internet|access)|proceed|let'?s go)\b/i;
  const WEAK = /\b(next|go|ok|okay|submit|enter|start|log ?in|login|sign ?in|register|browse|surf|done)\b/i;
  const NEVER = /\b(decline|disagree|do not|don'?t|cancel|reject|no|pay|payment|purchase|buy|premium|upgrade|price|subscribe|facebook|google|apple|twitter|instagram|linkedin|microsoft|social|learn more|read more|details|help|faq|support|language|logout|log out|sign out|disconnect|back)\b|[$€£¥]/i;
  const CLICKABLE = 'button, input[type=submit], input[type=button], input[type=image], a[href], [role=button], [onclick]';
  const SKIP_TYPES = /^(hidden|checkbox|radio|submit|button|image|reset|file|range|color)$/;

  const norm = (s) => (s || '').replace(/[_\-.]+/g, ' ').replace(/\s+/g, ' ').trim();
  const short = (s) => { s = norm(s); return s.length > 60 ? s.slice(0, 57) + '…' : s; };
  const report = (msg) => {
    try { window.webkit.messageHandlers.wifiPortal.postMessage({ host: location.host, ...msg }); } catch (e) {}
  };
  const qsa = (sels) => {
    const out = [];
    for (const sel of sels || []) { try { out.push(...document.querySelectorAll(sel)); } catch (e) {} }
    return out;
  };
  const shown = (el) => {
    if (!el || !el.isConnected || !(el instanceof Element)) return false;
    const s = getComputedStyle(el);
    if (s.display === 'none' || s.visibility === 'hidden' || s.opacity === '0') return false;
    const r = el.getBoundingClientRect();
    return r.width > 1 && r.height > 1;
  };

  // --- checkboxes ---------------------------------------------------------
  const stuck = new WeakSet();   // boxes that wouldn't tick; don't retry them
  const isChecked = (cb) => (cb.type === 'checkbox' ? cb.checked : cb.getAttribute('aria-checked') === 'true');
  const labelOf = (cb) => {
    const parts = [...(cb.labels || [])].map((l) => l.innerText);
    for (const id of (cb.getAttribute('aria-labelledby') || '').split(/\s+/)) {
      const e = id && document.getElementById(id);
      if (e) parts.push(e.innerText);
    }
    parts.push(cb.getAttribute('aria-label'), cb.title, cb.type === 'checkbox' ? '' : cb.innerText);
    let text = norm(parts.join(' '));
    // Unlabelled box: use the text around it ("<input type=checkbox> I accept the <a>terms</a>").
    for (let p = cb.parentElement, i = 0; text.length < 3 && p && i < 3; p = p.parentElement, i++) {
      text = norm(p.innerText).slice(0, 300);
    }
    return { text, match: `${text} ${norm(cb.name)} ${norm(cb.id)}` };
  };
  const wantTick = (cb) => {
    if (stuck.has(cb) || isChecked(cb) || cb.disabled) return false;
    if (!(shown(cb) || [...(cb.labels || [])].some(shown) || shown(cb.parentElement))) return false;
    const { match } = labelOf(cb);
    if (OPTIONAL.test(match)) return false;
    return AGREE.test(match) || cb.required;
  };
  const tick = (cb) => {
    cb.click();
    if (!isChecked(cb) && cb.labels && cb.labels[0]) cb.labels[0].click();
    if (!isChecked(cb) && cb.type === 'checkbox') {
      cb.checked = true;
      cb.dispatchEvent(new Event('input', { bubbles: true }));
      cb.dispatchEvent(new Event('change', { bubbles: true }));
    }
    if (!isChecked(cb)) { stuck.add(cb); return false; }
    return true;
  };
  const tickAll = (boxes) => boxes.filter((cb) => !isChecked(cb) && !stuck.has(cb) && tick(cb)).map((cb) => labelOf(cb).text || cb.name);

  // --- fields that need typing ----------------------------------------------
  const blanks = (root) => [...root.querySelectorAll('input, select, textarea')].filter((el) =>
    !SKIP_TYPES.test(el.type) && shown(el) && !el.disabled && !el.readOnly && !el.value &&
    (el.required || el.getAttribute('aria-required') === 'true' || el.type === 'password'));
  const fieldName = (el) =>
    short((el.labels && el.labels[0] && el.labels[0].innerText) || el.placeholder || el.getAttribute('aria-label') || el.name || el.type);

  // --- buttons ---------------------------------------------------------------
  const pressed = new WeakMap();   // element -> times pressed; at most twice each
  const fresh = (el) => (pressed.get(el) || 0) < 2;
  const textOf = (el) => norm(el.innerText || el.value || el.getAttribute('aria-label') || el.title || el.alt ||
    (el.querySelector && el.querySelector('img[alt]') || {}).alt || '');
  const score = (el) => {
    if (!shown(el) || el.disabled || el.getAttribute('aria-disabled') === 'true') return 0;
    const t = textOf(el);
    if (!t || t.length > 60 || NEVER.test(t)) return 0;
    let s = ACCEPT.test(t) ? (CONNECT.test(t) ? 100 : 90) : CONNECT.test(t) ? 75 : WEAK.test(t) ? 50 : 0;
    if (!s) return 0;
    if (el.tagName === 'A') {
      if (/^(mailto|tel|sms):/i.test(el.getAttribute('href') || '')) return 0;
      if (!el.hasAttribute('onclick') && el.getAttribute('role') !== 'button') s -= 10;   // prefer real buttons
    }
    const form = el.form || el.closest('form');
    if (form && blanks(form).length) return 0;   // its form wants typing
    return s;
  };
  const press = (el, source) => {
    pressed.set(el, (pressed.get(el) || 0) + 1);
    el.scrollIntoView({ block: 'center' });
    el.click();
    return { kind: 'clicked', detail: short(textOf(el) || el.id || el.tagName), source };
  };

  const step = () => {
    const recipes = (window.__wifiPortalRecipes || []).map((r) => ({ name: 'recipe', ...r }));
    for (const r of [...recipes, ...VENDORS]) {
      let re;
      try { re = new RegExp(r.match, 'i'); } catch (e) { continue; }
      if (!re.test(location.href)) continue;
      const ticked = tickAll(qsa(r.tick));
      if (ticked.length) return { kind: 'ticked', detail: short(ticked.join('; ')), source: r.name };
      const el = qsa(r.click).find((e) => shown(e) && fresh(e));
      if (el) return press(el, r.name);
    }
    const ticked = tickAll([...document.querySelectorAll('input[type=checkbox], [role=checkbox]')].filter(wantTick));
    if (ticked.length) return { kind: 'ticked', detail: short(ticked.join('; ')), source: 'generic' };
    const best = [...document.querySelectorAll(CLICKABLE)]
      .filter(fresh).map((el) => [score(el), el]).filter(([s]) => s > 0)
      .sort((a, b) => b[0] - a[0])[0];
    if (best) return press(best[1], 'generic');
    const missing = blanks(document);
    if (missing.length) return { kind: 'needs-input', detail: [...new Set(missing.map(fieldName))].join(', ') };
    return { kind: 'idle' };
  };

  let quietUntil = 0;   // after a press, give the page 5 s to react
  const loop = () => {
    if (Date.now() < quietUntil) return;
    let r;
    try { r = step(); } catch (e) { r = { kind: 'error', detail: short(String(e)) }; }
    if (r.kind === 'clicked') quietUntil = Date.now() + 5000;
    if (r.kind !== 'idle') report(r);
  };
  setTimeout(loop, 800);
  setInterval(loop, 2500);
})();
