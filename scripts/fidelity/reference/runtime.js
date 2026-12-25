/* Offline adapter for the exported x-dc template dialect. No design styles or
 * logic are reimplemented: props feed the original Component/renderVals(). */
(() => {
  'use strict';
  const raf = window.requestAnimationFrame.bind(window);
  const realTimeout = window.setTimeout.bind(window); // captured before the virtual clock replaces it
  const errors = [];
  window.addEventListener('error', e => errors.push(e.message));
  window.addEventListener('unhandledrejection', e => errors.push(String(e.reason)));
  const media = window.matchMedia.bind(window);
  window.matchMedia = query => query.includes('prefers-reduced-motion')
    ? {matches: query.includes('no-preference'), media: query} : media(query);
  let now = 0, serial = 0, timers = new Map(), instance, template, rendered = [];
  window.setTimeout = (fn, delay = 0) => { const id = ++serial; timers.set(id, {at: now + Number(delay), fn}); return id; };
  window.clearTimeout = id => timers.delete(id);
  const realDateNow = Date.now();
  Date.now = () => realDateNow + now;
  window.DCLogic = class {
    constructor(props) { this.props = props; this.state = {}; }
    setState(patch) { Object.assign(this.state, patch); render(); }
  };
  const expressions = new Map();
  function expr(source, scope) {
    if (!expressions.has(source)) expressions.set(source, new Function('s', `with(s){return (${source})}`));
    return expressions.get(source)(scope);
  }
  function binding(value, scope) {
    const whole = value.match(/^\s*{{((?:(?!{{|}})[\s\S])*?)}}\s*$/);
    if (whole) return expr(whole[1], scope);
    return value.replace(/{{([\s\S]*?)}}/g, (_, e) => String(expr(e, scope) ?? ''));
  }
  function nodes(parent, scope, prefix) {
    const result = [];
    [...parent.childNodes].forEach((n, i) => {
      const key = prefix + '/' + i;
      if (n.nodeType === 3) { result.push({key, text: String(binding(n.textContent, scope) ?? '')}); return; }
      if (n.nodeType !== 1) return;
      const tag = n.localName;
      if (tag === 'helmet') return;
      if (tag === 'sc-if') { if (binding(n.getAttribute('value'), scope)) result.push(...nodes(n, scope, key)); return; }
      if (tag === 'sc-for') {
        const list = binding(n.getAttribute('list'), scope) || [];
        list.forEach((v, j) => { const s = Object.assign({}, scope, {[n.getAttribute('as')]: v});
          result.push(...nodes(n, s, key + ':' + (v?.key ?? v?.id ?? j))); });
        return;
      }
      const attrs = {}, events = {};
      for (const a of n.attributes) {
        const v = binding(a.value, scope);
        if (a.name.startsWith('on')) events[a.name === 'ondoubleclick' ? 'dblclick' : a.name.slice(2)] = v;
        else if (['disabled', 'checked', 'selected'].includes(a.name)) { if (v) attrs[a.name] = ''; }
        else attrs[a.name] = String(v ?? '');
      }
      result.push({key, tag, ns: n.namespaceURI, attrs, events, children: nodes(n, scope, key)});
    });
    return result;
  }
  function patch(parent, old, next) {
    const previous = new Map(old.map(v => [v.key, v]));
    let cursor = parent.firstChild;
    for (const v of next) {
      const o = previous.get(v.key);
      if (o && o.tag === v.tag) { v.el = o.el; previous.delete(v.key); }
      else v.el = v.tag ? document.createElementNS(v.ns, v.tag) : document.createTextNode('');
      if (v.el !== cursor) parent.insertBefore(v.el, cursor);
      cursor = v.el.nextSibling;
      if (!v.tag) { if (v.el.textContent !== v.text) v.el.textContent = v.text; continue; }
      for (const a of [...v.el.attributes]) if (!(a.name in v.attrs)) v.el.removeAttribute(a.name);
      for (const [k, value] of Object.entries(v.attrs)) if (v.el.getAttribute(k) !== value) v.el.setAttribute(k, value);
      if ('value' in v.attrs && v.el.value !== v.attrs.value) v.el.value = v.attrs.value;
      for (const k of Object.keys(o?.events || {})) v.el['on' + k] = null;
      for (const [k, fn] of Object.entries(v.events)) v.el['on' + k] = typeof fn === 'function' ? fn : null;
      patch(v.el, o?.children || [], v.children);
    }
    for (const o of previous.values()) o.el.remove();
  }
  function render() {
    const next = nodes(template, instance.renderVals(), 'root');
    patch(document.querySelector('x-dc'), rendered, next); rendered = next;
    const root = document.querySelector('x-dc > div');
    root.style.width = window.fidelitySize.width + 'px'; root.style.height = window.fidelitySize.height + 'px';
  }
  function selector(el) {
    if (!el) return null;
    const parts = [];
    while (el && el.localName !== 'x-dc') {
      parts.unshift(el.localName + ':nth-child(' + ([...el.parentElement.children].indexOf(el) + 1) + ')'); el = el.parentElement;
    }
    return 'x-dc > ' + parts.join(' > ');
  }
  let tracks = [], known = new Set(), recording = false;
  function collect() {
    void document.body.offsetHeight;
    for (const a of document.getAnimations()) {
      if (known.has(a)) continue;
      known.add(a);
      // Scroll-driven animations (pscr) have no document-time clock: leave them alone.
      if (!a.effect || (a.timeline && a.timeline.constructor.name !== 'DocumentTimeline')) continue;
      a.pause(); a.currentTime = 0;
      if (recording) {
        const timing = a.effect.getTiming(), frames = a.effect.getKeyframes();
        tracks.push({a, start: now, target: selector(a.effect.target), pseudoElement: a.effect.pseudoElement || null,
          animation: a.animationName || a.transitionProperty || 'web-animation',
          kind: a.constructor.name, timing, keyframes: frames});
      }
    }
  }
  function seekAnimations() { for (const t of tracks) t.a.currentTime = Math.max(0, now - t.start); }
  function advance(to) {
    for (let count = 0; count < 10000; count++) {
      const pending = [...timers.entries()].filter(([, t]) => t.at <= to).sort((a,b) => a[1].at - b[1].at || a[0] - b[0]);
      if (!pending.length) { now = to; seekAnimations(); return; }
      const [id, t] = pending[0]; now = t.at; seekAnimations(); timers.delete(id); t.fn(); collect(); seekAnimations();
    }
    throw new Error('Virtual timer loop exceeded 10000 callbacks');
  }
  window.fidelity = {
    mount(props) {
      template = document.querySelector('x-dc').cloneNode(true);
      for (const h of template.querySelectorAll('helmet')) for (const child of h.children) document.head.append(child.cloneNode(true));
      document.querySelector('x-dc').replaceChildren();
      const source = document.querySelector('[data-dc-script]');
      const defaults = Object.fromEntries(Object.entries(JSON.parse(source.dataset.props || '{}')).filter(([k]) => k !== '$preview').map(([k,v]) => [k, v.default]));
      const Component = new Function(source.textContent + '\nreturn Component;')();
      instance = new Component(Object.assign(defaults, props)); this.component = instance;
      try { render(); } catch (e) { errors.push('render: ' + e.message + ' @ ' + String(e.stack).split('\n').slice(0, 4).join(' | ')); }
    },
    async settle() {
      try { await this.settleInner(); } catch (e) { throw new Error(String(e && e.stack || e)); }
    },
    async settleInner() {
      if (!instance || !rendered.length) throw new Error('Prototype failed to mount: ' + errors.join('; '));
      await document.fonts.ready;
      await Promise.all([...document.images].map(img => img.decode().catch(() => {})));
      // rAF stops firing when the display is asleep/locked or the window is occluded: never wait for it
      // without a real-time fallback (this stalled whole runs). Layout is flushed explicitly instead.
      await new Promise(resolve => { realTimeout(resolve, 400); raf(() => raf(resolve)); });
      void document.body.offsetHeight;
      if (errors.length) throw new Error(errors.join('; '));
      if (document.querySelector('x-dc').textContent.includes('{{')) throw new Error('Unresolved template bindings');
    },
    freeze() {
      // Infinite decorative animations have no end: capture the end of one cycle.
      for (const a of document.getAnimations()) { if (!a.effect || (window.ScrollTimeline && a.timeline instanceof ScrollTimeline) || (a.timeline && a.timeline.constructor.name !== 'DocumentTimeline')) continue; a.pause(); const t = a.effect.getComputedTiming();
        const end = Number.isFinite(t.endTime) ? t.endTime : Number(a.effect.getTiming().duration) || 0;
        try { a.currentTime = end; } catch (e) { throw new Error('freeze ' + (a.animationName || a.transitionProperty) + ' end=' + end + ' ' + e.message); } }
    },
    begin(js) {
      // Settle baseline callbacks before starting the interaction, then reset time.
      advance(10000); this.freeze(); now = 0; timers.clear(); tracks = []; known = new Set(document.getAnimations()); recording = true;
      void document.body.offsetHeight; new Function('f', js)(this); collect(); seekAnimations();
    },
    seek(ms) { advance(ms); collect(); seekAnimations(); },
    timing() { return JSON.parse(JSON.stringify(tracks.map(({a, ...t}) => t), (_, v) => typeof v === 'number' && !Number.isFinite(v) ? String(v) : v)); },
    action(name) { const fn = instance.renderVals()[name]; if (typeof fn !== 'function') throw new Error('Unknown action ' + name); fn(); },
    click(sel) { const el = document.querySelector(sel); if (!el) throw new Error('Missing click target ' + sel); el.click(); },
    class(sel, name) { const el = document.querySelector(sel); if (!el) throw new Error('Missing class target ' + sel); el.classList.add(name); },
    // Geometry for the Windows parity check (render-reference --boxes). specs = parity-elements.json entries
    // {name, selector, boards?, each?, modalHides?}. Returns the <Board>.boxes.json text. Coordinates are CSS pixels
    // in board space (the root sits at 0,0), rounded to 0.5.
    //  - A match is skipped when it has no size, or it or an ancestor is display:none, visibility:hidden or opacity 0.
    //  - The box is clipped to every ancestor with overflow other than visible (scroll panes); a fully clipped match is skipped.
    //  - `each: N` measures the first N remaining matches as name[0..N-1]; otherwise only the first is measured.
    //  - `boards`: globs, a leading "!" excludes. `modalHides`: skipped while a .scrim (modal dialog) is shown.
    boxes(specs, board) {
      const glob = g => new RegExp('^' + g.replace(/[.+^${}()|\\]/g, '\\$&').replace(/\*/g, '.*').replace(/\?/g, '.') + '$');
      const round = v => Math.round(v * 2) / 2, seen = new Set(), elements = [];
      const shown = el => { for (let n = el; n && n.nodeType === 1; n = n.parentElement) { const c = getComputedStyle(n); if (c.display === 'none' || c.visibility === 'hidden' || c.opacity === '0') return false; } return true; };
      const visible = el => { // box clipped by scrolling/overflow ancestors, or null
        const r = el.getBoundingClientRect();
        let x0 = r.left, y0 = r.top, x1 = r.right, y1 = r.bottom;
        for (let n = el.parentElement; n && n !== document.documentElement; n = n.parentElement) {
          const c = getComputedStyle(n);
          if (c.overflowX === 'visible' && c.overflowY === 'visible') continue;
          const a = n.getBoundingClientRect();
          x0 = Math.max(x0, a.left); y0 = Math.max(y0, a.top); x1 = Math.min(x1, a.right); y1 = Math.min(y1, a.bottom);
        }
        return x1 > x0 && y1 > y0 ? {x: x0, y: y0, w: x1 - x0, h: y1 - y0} : null;
      };
      const modal = [...document.querySelectorAll('.scrim')].some(shown);
      for (const spec of specs) {
        if (spec.boards) {
          const pos = spec.boards.filter(g => g[0] !== '!'), neg = spec.boards.filter(g => g[0] === '!');
          if ((pos.length && !pos.some(g => glob(g).test(board))) || neg.some(g => glob(g.slice(1)).test(board))) continue;
        }
        if (spec.modalHides && modal) continue;
        const hits = [...document.querySelectorAll(spec.selector)].filter(shown).map(visible).filter(Boolean);
        hits.slice(0, spec.each || 1).forEach((r, i) => {
          const name = spec.each ? spec.name + '[' + i + ']' : spec.name;
          if (seen.has(name)) return; // first definition wins
          seen.add(name);
          elements.push({name, selector: spec.selector, x: round(r.x), y: round(r.y), w: round(r.w), h: round(r.h)});
        });
      }
      const head = JSON.stringify({board, width: window.fidelitySize.width, height: window.fidelitySize.height});
      return head.slice(0, -1) + ',"elements":[\n' + elements.map(e => JSON.stringify(e)).join(',\n') + '\n]}\n';
    },
    rect(sel) {
      if (!sel) return null;
      const el = document.querySelector(sel); if (!el) throw new Error('Missing crop ' + sel);
      // Include both endpoints; a translated entry must not produce an offscreen crop.
      const from = el.getBoundingClientRect();
      const saved = document.getAnimations().map(a => [a, a.currentTime]);
      for (const [a] of saved) { const t = a.effect.getComputedTiming(); if (Number.isFinite(t.endTime)) a.currentTime = t.endTime; }
      const to = el.getBoundingClientRect();
      for (const [a, time] of saved) a.currentTime = time;
      const x = Math.min(from.x, to.x), y = Math.min(from.y, to.y);
      return {x, y, width: Math.max(from.right, to.right)-x, height: Math.max(from.bottom, to.bottom)-y};
    }
  };
})();
