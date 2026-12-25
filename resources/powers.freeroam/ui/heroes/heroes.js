// Heroes (powers.freeroam): who you are, your trail, powers off. The look and the keys of the Street page (menu.css): up / down
// choose, left / right the trail, Enter does it (on a pad: D-pad, A). The server decides; this page only asks.
(function () {
  'use strict';
  const app = document.getElementById('app');
  const CUTS = { men: "Men's", women: "Women's", own: 'Your own clothes' };
  const NAMES = { none: 'None', sky: 'Sky', ember: 'Ember', storm: 'Storm' };
  const st = { sel: 0, s: null, at: 0, look: null, cut: null, busy: false, msg: '', bad: false, shown: false };
  const esc = (s) => String(s == null ? '' : s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const list = (v) => (Array.isArray(v) ? v : []);  // an empty Lua table arrives as {}
  const left = () => Math.max(0, Math.ceil(((st.s && st.s.charge_s) || 0) - (Date.now() - st.at) / 1000));

  function call(method, params) {
    if (!window.msix || !msix.request) return Promise.reject({ message: 'Not connected' });
    return msix.request('powers.freeroam.' + method, params || {});
  }
  function say(text, bad) { st.msg = String(text || ''); st.bad = !!bad; }
  function take(s) { st.s = s; st.at = Date.now(); st.look = s.look; st.cut = s.cut; }
  const fail = (e) => say(String((e && e.message) || 'Something went wrong').replace(/^[a-z_]+: /, ''), true);
  function load() { return call('state').then(take).catch(fail).then(render); }
  function choose(what) {
    if (st.busy) return;
    st.busy = true;
    call('choose', { what }).then((s) => { take(s); say(s.text); }, fail).then(() => { st.busy = false; render(); });
  }
  function rows() {
    const s = st.s;
    if (!s) return [{ label: 'One moment', info: true }];
    if (s.unavailable) return [{ label: s.unavailable, info: true }];
    const all = list(s.heroes).map((h) => ({ label: h.name, note: h.note, right: h.on ? 'You' : '', hot: h.on, go: h.id }));
    all.push({ label: 'Trail', right: NAMES[st.look] || st.look, note: st.look !== s.look ? 'Enter to use it' : '', pick: 'look', go: st.look });
    if (s.cut) all.push({ label: 'Costume', right: CUTS[st.cut] || st.cut, note: st.cut !== s.cut ? 'Enter to wear it' : '', pick: 'cut', go: st.cut });
    all.push(s.on ? { label: 'Powers off', go: 'off' } : { label: 'Powers on', go: 'on' });
    return all;
  }
  const can = (r) => r && !r.info;

  function render() {
    const all = rows(), charge = left();
    if (!can(all[st.sel])) st.sel = Math.max(0, all.findIndex(can));
    app.innerHTML = `<div class="top"><b>Heroes</b><span class="cash">${charge ? 'Charged ' + charge + ' s' : ''}</span></div>
      <div class="rows">${all.map((r, i) => {
        const on = i === st.sel && can(r);
        return `<div class="row${on ? ' sel' : ''}${r.info ? ' info' : ''}${r.hot ? ' hot' : ''}" data-row="${i}"><div class="line"><span>${esc(r.label)}</span><em>${on && r.pick ? '&#9664; ' : ''}${esc(r.right)}${on && r.pick ? ' &#9654;' : ''}</em></div>${r.note ? `<small>${esc(r.note)}</small>` : ''}</div>`;
      }).join('')}</div>
      <div class="msg${st.bad ? ' bad' : ''}">${esc(st.msg)}</div>`;
  }
  function move(by) {
    const all = rows();
    for (let k = 1; k <= all.length; k++) {
      const i = (st.sel + by * k + all.length * k) % all.length;
      if (can(all[i])) { st.sel = i; break; }
    }
    render();
  }
  function change(by) {
    const r = rows()[st.sel];
    const all = !r || !r.pick ? [] : r.pick === 'cut' ? Object.keys(CUTS) : list(st.s && st.s.looks);
    if (!all.length) return;
    st[r.pick] = all[(all.indexOf(st[r.pick]) + by + all.length) % all.length];
    render();
  }
  function go() { const r = rows()[st.sel]; if (can(r)) choose(r.go); }

  document.addEventListener('keydown', (e) => {
    const k = e.key;
    if (k === 'ArrowDown') move(1);
    else if (k === 'ArrowUp') move(-1);
    else if (k === 'ArrowRight') change(1);
    else if (k === 'ArrowLeft') change(-1);
    else if (k === 'Enter' || k === ' ') go();
    else return;
    e.preventDefault();
  });
  app.addEventListener('click', (e) => {
    const t = e.target.closest('[data-row]');
    if (!t) return;
    const i = +t.dataset.row, r = rows()[i];
    if (!can(r)) return;
    st.sel = i;
    if (r.pick) change(1);  // a click uses the next one
    go();
  });
  window.addEventListener('focus', () => { st.shown = true; st.sel = 0; say(''); load(); });
  window.addEventListener('blur', () => { st.shown = false; });
  setInterval(() => { if (st.shown && left()) render(); }, 1000);
  render();
  load();
  app.focus();
})();
