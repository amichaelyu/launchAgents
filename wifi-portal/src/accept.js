// Injected by wifi-portal-engine into every frame of a Wi-Fi sign-in page.
// Every 1.2 s it takes one step: wait out an ad that's playing, tick the
// "I agree to the terms" checkboxes, or, once they're ticked, press the button
// that accepts and connects. Each step is reported to the engine. It never types into fields and never presses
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
  const CONNECT = /\b(connect|continue|get online|go online|get connected|join|start (browsing|surfing)|access (the )?(internet|wi ?fi|web)|free (wi ?fi|internet|access|trial)|complimentary|trial|try (it )?(for )?free|proceed|let'?s go)\b/i;
  // Links that only say "click here": judge them by the sentence around them.
  const VAGUE_LINK = /^((click|tap|press) )?here$|^(click|tap) this link$/i;
  // Radio choices: pick "I agree", never "I do not agree".
  const AGREE_CHOICE = /\b(i )?(agree|accept|consent|yes)\b/i;
  const REFUSE_CHOICE = /\b(disagree|do not|don'?t|not agree|decline|reject|refuse|no)\b/i;
  // Empty fields that need you even when the page doesn't mark them required.
  const NEEDS_TYPING = /\b(voucher|access code|code|room|surname|last name|user|user ?name|login|e ?mail|phone|mobile|pin|password|passcode)\b/i;
  const WEAK = /\b(next|go|ok|okay|submit|enter|start|log ?in|login|sign ?in|register|browse|surf|done)\b/i;
  const NEVER = /\b(decline|disagree|do not|don'?t|cancel|reject|no|pay|payment|purchase|buy|premium|upgrade|price|subscribe|facebook|google|apple|twitter|instagram|linkedin|microsoft|social|learn more|read more|details|help|faq|support|language|logout|log out|sign out|disconnect|back|sign up|existing account|your account|my account|members?)\b|[$€£¥]/i;
  const SKIP = /^(skip|skip (the )?(ad|advert\w*|video)|skip and continue|close ad)\b/i;
  // "Continue in 10 seconds", "You can connect in 0:15", "15 s remaining".
  const COUNTDOWN = /\b(continue|proceed|connect|skip|access|internet|wait|available)\w*\b[^.\n]{0,40}?\b(in|after)\s+(\d{1,3}\s*(s|sec|secs|seconds?)\b|0?\d:\d\d)|\b\d{1,3}\s*(s|sec|secs|seconds?)\s+(remaining|left)\b/i;
  const CLICKABLE = 'button, input[type=submit], input[type=button], input[type=image], a[href], [role=button], [onclick]';
  const SKIP_TYPES = /^(hidden|checkbox|radio|submit|button|image|reset|file|range|color)$/;

  const norm = (s) => (s || '').replace(/[_\-.]+/g, ' ').replace(/\s+/g, ' ').trim();
  const short = (s) => { s = norm(s); return s.length > 60 ? s.slice(0, 57) + '…' : s; };
  const report = (msg) => {
    try { window.webkit.messageHandlers.wifiPortal.postMessage({ host: location.host, ...msg }); } catch (e) {}
  };
  // querySelectorAll over the document and every open shadow root (web components).
  const roots = () => {
    const out = [document];
    for (let i = 0; i < out.length; i++) {
      for (const el of out[i].querySelectorAll('*')) if (el.shadowRoot) out.push(el.shadowRoot);
    }
    return out;
  };
  const $$ = (sel) => roots().flatMap((r) => { try { return [...r.querySelectorAll(sel)]; } catch (e) { return []; } });
  const qsa = (sels) => (sels || []).flatMap($$);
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
      const root = cb.getRootNode();
      const e = id && (root.getElementById ? root : document).getElementById(id);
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
  const fieldWords = (el) =>
    norm(`${el.name} ${el.id} ${el.placeholder || ''} ${[...(el.labels || [])].map((l) => l.innerText).join(' ')}`);
  const blanks = (root) => (root ? [...root.querySelectorAll('input, select, textarea')] : $$('input, select, textarea')).filter((el) =>
    !SKIP_TYPES.test(el.type) && shown(el) && !el.disabled && !el.readOnly && !el.value &&
    (el.required || el.getAttribute('aria-required') === 'true' || el.type === 'password' ||
     (NEEDS_TYPING.test(fieldWords(el)) && !/optional/i.test(fieldWords(el)))));
  const fieldName = (el) =>
    short((el.labels && el.labels[0] && el.labels[0].innerText) || el.placeholder || el.getAttribute('aria-label') || el.name || el.type);

  // --- buttons ---------------------------------------------------------------
  const pressed = new WeakMap();   // element -> times pressed; at most twice each
  // Labels the engine saw pressed 3 times across page loads without getting through.
  const blocked = new Set(window.__wifiPortalBlocked || []);
  const textOf = (el) => norm(el.innerText || el.value || el.getAttribute('aria-label') || el.title || el.alt ||
    (el.querySelector && el.querySelector('img[alt]') || {}).alt || '');
  // What logs and notifications call a button: its text, or a card's title line.
  const labelFor = (el) => {
    const t = textOf(el);
    const title = t.length > 60 ? norm(((el.innerText || '').split('\n').find((l) => l.trim()) || '')) : t;
    return short(title || t || el.id || el.tagName);
  };
  const fresh = (el) => (pressed.get(el) || 0) < 2 && !blocked.has(labelFor(el));
  const score = (el) => {
    if (!shown(el) || el.disabled || el.getAttribute('aria-disabled') === 'true') return 0;
    let t = textOf(el);
    if (VAGUE_LINK.test(t) && el.parentElement) t = norm(el.parentElement.innerText).slice(0, 100);
    // A card-style button (title, then a description): judge it by its title,
    // but never if it shows a price anywhere.
    if (t.length > 100) {
      if (/[$€£¥]\s?\d/.test(t)) return 0;
      t = norm(((el.innerText || '').split('\n').find((l) => l.trim()) || '')).slice(0, 101);
    }
    if (!t || t.length > 100 || NEVER.test(t)) return 0;
    let s = ACCEPT.test(t) ? (CONNECT.test(t) ? 100 : 90) : CONNECT.test(t) ? 75 : WEAK.test(t) ? 50 : 0;
    if (!s) return 0;
    if (el.tagName === 'A') {
      const href = el.getAttribute('href') || '';
      if (/^(mailto|tel|sms):/i.test(href)) return 0;
      // A link back to this same page (a nav bar's "Login") only reloads it.
      const u = new URL(href, location.href);
      if (!href.startsWith('#') && !/^javascript:/i.test(href) && u.origin === location.origin &&
          u.pathname === location.pathname && !u.search && !el.hasAttribute('onclick')) return 0;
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
    return { kind: 'clicked', detail: labelFor(el), source };
  };

  // --- radio choices ------------------------------------------------------------
  // "I agree / I do not agree, then Submit": choose agree in a group with nothing chosen.
  const chooseAgree = () => {
    const chosen = [];
    for (const r of $$('input[type=radio]')) {
      if (r.checked || r.disabled || !(shown(r) || [...(r.labels || [])].some(shown))) continue;
      const scope = r.form || r.getRootNode();
      const group = [...scope.querySelectorAll('input[type=radio]')].filter((x) => x.name === r.name);
      if (group.some((x) => x.checked)) continue;
      const { text, match } = labelOf(r);
      if (!AGREE_CHOICE.test(match) || REFUSE_CHOICE.test(text)) continue;
      r.click();
      if (r.checked) chosen.push(text || r.value);
    }
    return chosen;
  };

  // --- scrolling ------------------------------------------------------------------
  // Terms you must scroll to the end before "I agree" unlocks: scroll each box once.
  const scrolled = new WeakSet();
  const scrollToEnd = () => {
    const boxes = $$('div, section, article, textarea, ul, ol, p, main, form').filter((el) =>
      !scrolled.has(el) && el.scrollHeight > el.clientHeight + 4 && shown(el) &&
      /(auto|scroll)/.test(getComputedStyle(el).overflowY));
    for (const el of boxes) {
      scrolled.add(el);
      el.scrollTop = el.scrollHeight;
      el.dispatchEvent(new Event('scroll'));
    }
    if (!scrolled.has(document) && document.documentElement.scrollHeight > innerHeight + 4) {
      scrolled.add(document);
      window.scrollTo(0, document.documentElement.scrollHeight);
      boxes.push(document.documentElement);
    }
    return boxes.length;
  };

  // --- ads --------------------------------------------------------------------
  // A sign-in page that plays a video ad (or counts down) before it lets you
  // through: wait for it rather than pressing early. Looping videos are page
  // backgrounds, not ads.
  const adPlaying = () => {
    for (const v of $$('video')) {
      if (v.ended || v.loop || v.error || !shown(v)) continue;
      if (v.paused) {   // ads that wait for a click: start them, muted
        v.muted = true;
        const p = v.play();
        if (p) p.catch(() => {});
      }
      const sound = v.muted || v.volume === 0 ? 'muted' : 'SOUND ON';
      return v.duration > 0 ? `video ${Math.round(v.currentTime)}/${Math.round(v.duration)} s, ${sound}` : `video loading, ${sound}`;
    }
    const m = (document.body && document.body.innerText || '').match(COUNTDOWN);
    return m ? `countdown "${short(m[0])}"` : null;
  };

  const step = () => {
    const ad = adPlaying();
    if (ad) {
      const skip = $$(CLICKABLE).find((el) => shown(el) && fresh(el) && !el.disabled &&
        SKIP.test(textOf(el)) && !NEVER.test(textOf(el)));
      if (skip) return press(skip, 'ad');
      return { kind: 'ad', detail: ad };
    }
    // A big frame on the page may hold an ad that hasn't started yet; give it
    // 3 s to report one (the engine then holds this page) before pressing.
    const framesSettling = window === window.top && performance.now() < 3000 &&
      [...document.querySelectorAll('iframe')].some((f) => {
        const r = f.getBoundingClientRect();
        return r.width >= 200 && r.height >= 100 && shown(f);
      });
    if (framesSettling) return { kind: 'idle' };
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
    const ticked = [...tickAll($$('input[type=checkbox], [role=checkbox]').filter(wantTick)), ...chooseAgree()];
    if (ticked.length) return { kind: 'ticked', detail: short(ticked.join('; ')), source: 'generic' };
    const best = $$(CLICKABLE)
      .filter(fresh).map((el) => [score(el), el]).filter(([s]) => s > 0)
      .sort((a, b) => b[0] - a[0])[0];
    if (best) return press(best[1], 'generic');
    const boxes = scrollToEnd();
    if (boxes) return { kind: 'scrolled', detail: `${boxes} box${boxes > 1 ? 'es' : ''} to the end` };
    const missing = blanks();
    if (missing.length) return { kind: 'needs-input', detail: [...new Set(missing.map(fieldName))].join(', ') };
    return { kind: 'idle' };
  };

  let quietUntil = 0;   // after a press, give the page 3 s to react
  let lastAdReport = 0;
  const loop = () => {
    // The engine holds the main page while an ad plays in one of its frames.
    if (Date.now() < quietUntil || Date.now() < (window.__wifiPortalHoldUntil || 0)) return;
    let r;
    try { r = step(); } catch (e) { r = { kind: 'error', detail: short(String(e)) }; }
    if (r.kind === 'clicked') quietUntil = Date.now() + 3000;
    if (r.kind === 'ad') {   // the engine needs these to keep waiting; log one every 5 s
      r.log = Date.now() - lastAdReport > 5000;
      if (r.log) lastAdReport = Date.now();
    }
    if (r.kind !== 'idle') report(r);
  };
  setTimeout(loop, 500);
  setInterval(loop, 1200);
})();
