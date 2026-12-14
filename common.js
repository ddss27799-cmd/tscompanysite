// Общие функции для всех страниц. Подключается: <script src="common.js?v=4">
const APP_VERSION = '3.2.0';   // поднимайте вместе с version.json
// Публичный ключ (publishable) можно хранить в коде сайта. Один проект на всё.
const SB = { url: 'https://tknqsggjidearkzjgiuo.supabase.co', key: 'sb_publishable_3TfTh6bvDeSxTRjrTymmeQ_1UR9-rdb' };
const NET_TIMEOUT = 10000;
const APP_LINK = 'https://ddss27799-cmd.github.io/tscompany/';

const $ = s => document.querySelector(s);
const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
const fmtDate = s => new Date(s).toLocaleString('ru-RU', { day: '2-digit', month: 'long', hour: '2-digit', minute: '2-digit' });
const nameOf = u => (u && (u.display_name || u.username)) || '';
const plural = (n, a, b, c) => { const m = n % 100, d = n % 10; return (m > 10 && m < 15) ? c : d === 1 ? a : (d > 1 && d < 5) ? b : c; };

function toast(msg, kind) {
  const t = $('#toast'); if (!t) return;
  t.textContent = msg; t.className = 'show' + (kind ? ' ' + kind : '');
  clearTimeout(toast.timer); toast.timer = setTimeout(() => t.classList.remove('show'), 3200);
}

// Аватар: картинка или цветной кружок с буквой
function avatarEl(u, size = 36) {
  const wrap = el('span', 'avatar');
  wrap.style.width = wrap.style.height = size + 'px';
  wrap.style.fontSize = Math.round(size * 0.42) + 'px';
  const name = nameOf(u) || '?';
  if (u && u.avatar && /^https:\/\//i.test(u.avatar)) { const img = new Image(); img.src = u.avatar; img.alt = ''; wrap.append(img); }
  else {
    let h = 0; for (const c of (u && u.username) || name) h = (h * 31 + c.charCodeAt(0)) % 360;
    wrap.style.background = `linear-gradient(135deg, hsl(${h} 70% 55%), hsl(${(h + 50) % 360} 70% 40%))`;
    wrap.textContent = name.trim().charAt(0).toUpperCase();
  }
  return wrap;
}

// Полоса загрузки на загрузочной странице
function runLoader(ms = 2800) {
  return new Promise(resolve => {
    const fill = $('#bar-fill'); const t0 = performance.now();
    (function tick(now) {
      const p = Math.min(1, (now - t0) / ms);
      fill.style.width = (p * 100).toFixed(1) + '%';
      if (p < 1) requestAnimationFrame(tick); else setTimeout(resolve, 250);
    })(t0);
  });
}

/* ---------- сеть: вызов SQL-функции (RPC) ---------- */
async function rpc(name, body) {
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), NET_TIMEOUT);
  let r;
  try {
    r = await fetch(SB.url + '/rest/v1/rpc/' + name, {
      method: 'POST', signal: ctl.signal,
      headers: { apikey: SB.key, 'Content-Type': 'application/json' },
      body: JSON.stringify(body || {}),
    });
  } catch (e) { throw new Error('Нет связи с сервером. Проверьте интернет и попробуйте ещё раз'); }
  finally { clearTimeout(timer); }
  const text = await r.text();
  let data = null; try { data = text ? JSON.parse(text) : null; } catch (e) { /* не JSON */ }
  if (!r.ok) throw new Error((data && data.message) || 'Ошибка ' + r.status);
  return data;
}
const token = () => localStorage.getItem('ts_token') || '';
// Вызов с токеном: api('ts_group_create', {p_name: 'Друзья'})
const api = (name, body = {}) => rpc(name, { p_token: token(), ...body });

/* ---------- аккаунт ---------- */
async function login(username, password) {
  const d = await rpc('ts_login', { p_username: username, p_password: password });
  localStorage.setItem('ts_token', d.token);
}
async function register(username, password, display_name) {
  const d = await rpc('ts_register', { p_username: username, p_password: password, p_display: display_name || null });
  localStorage.setItem('ts_token', d.token);
}
async function logout() {
  if (token()) await rpc('ts_logout', { p_token: token() }).catch(() => {});
  localStorage.removeItem('ts_token');
}
// Текущий пользователь (с is_admin и balance) или null
async function fetchMe() {
  if (!token()) return null;
  const me = await rpc('ts_me', { p_token: token() });
  if (!me) localStorage.removeItem('ts_token');
  return me;
}
// Страница для входа: без пользователя отправляем на загрузочную (там вход)
async function boot(active) {
  const me = await fetchMe().catch(() => null);
  if (!me) { location.replace('index.html'); return new Promise(() => {}); }
  renderTopbar(active, me);
  return me;
}

/* ---------- верхнее меню ---------- */
const NAV = [
  ['home', 'Главная', 'home.html', '<img class="nav-icon" src="icon-home.png" alt="">'],
  ['games', 'Игры', 'games.html', '<img class="nav-icon" src="icon-games.png" alt="">'],
  ['groups', 'Группы', 'groups.html', '<img class="nav-icon" src="icon-groups.png" alt="">'],
  ['live', 'Эфир', 'live.html', '<svg class="nav-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><rect x="3" y="5" width="18" height="12" rx="2"/><path d="M9 21h6M12 17v4"/></svg>'],
  ['prizes', 'Призы', 'prizes.html', '<svg class="nav-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><rect x="3" y="8" width="18" height="4" rx="1"/><path d="M12 8v13M5 12v8a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1v-8"/></svg>'],
];
function renderTopbar(active, me) {
  const bar = $('#topbar'); if (!bar) return;
  bar.replaceChildren();
  const brand = el('a', 'brand'); brand.href = 'home.html';
  brand.append(el('span', 'brand-logo', 'TS'), el('span', 'brand-name', 'TScompany'));
  const nav = el('nav', 'nav');
  NAV.forEach(([id, label, href, icon]) => {
    const a = el('a', 'nav-link' + (active === id ? ' active' : ''));
    a.href = href; a.innerHTML = icon + label; nav.append(a);
  });
  const right = el('div', 'bar-right');
  const bal = el('span', 'bal-chip', (me.balance || 0) + ' plus');
  bal.title = 'Plus points';
  const chip = el('div', 'user-chip');
  chip.append(avatarEl(me, 34), el('span', 'user-name', nameOf(me)));
  const out = el('button', 'btn ghost small', 'Выйти');
  out.onclick = async () => { await logout(); location.replace('index.html'); };
  right.append(bal, chip, out);
  bar.append(brand, nav, right);
}

/* ---------- окно входа / регистрации ---------- */
function openAuth(onDone, opts = {}) {
  if ($('#auth-modal')) return;
  let mode = 'login';
  const back = el('div', 'modal-back'); back.id = 'auth-modal';
  const box = el('div', 'modal');
  box.innerHTML = `
    ${opts.closable === false ? '' : '<button class="modal-x" type="button" aria-label="Закрыть">×</button>'}
    <h2 id="m-title">Вход</h2>
    <p class="muted">Один аккаунт для групп, игр и призов.</p>
    <form class="auth-form" id="m-form">
      <input id="m-user" placeholder="Логин" autocomplete="username" required minlength="3" maxlength="20" pattern="[A-Za-z0-9_]+">
      <input id="m-display" placeholder="Имя (необязательно)" maxlength="40" hidden>
      <input id="m-pass" type="password" placeholder="Пароль" autocomplete="current-password" required minlength="6" maxlength="100">
      <button class="btn primary block" id="m-submit" type="submit">Войти</button>
    </form>
    <button class="link-btn" id="m-switch" type="button">Нет аккаунта? Зарегистрироваться</button>`;
  back.append(box); document.body.append(back);
  const close = () => back.remove();
  const x = box.querySelector('.modal-x'); if (x) x.onclick = close;
  const q = s => box.querySelector(s);
  q('#m-switch').onclick = () => {
    mode = mode === 'login' ? 'register' : 'login';
    const reg = mode === 'register';
    q('#m-display').hidden = !reg;
    q('#m-title').textContent = reg ? 'Регистрация' : 'Вход';
    q('#m-submit').textContent = reg ? 'Создать аккаунт' : 'Войти';
    q('#m-switch').textContent = reg ? 'Уже есть аккаунт? Войти' : 'Нет аккаунта? Зарегистрироваться';
  };
  q('#m-form').addEventListener('submit', async e => {
    e.preventDefault();
    const btn = q('#m-submit'); btn.disabled = true;
    try {
      const u = q('#m-user').value.trim(), p = q('#m-pass').value;
      if (mode === 'register') await register(u, p, q('#m-display').value.trim()); else await login(u, p);
      close(); toast('Готово', 'ok');
      if (onDone) onDone(); else location.replace('home.html');
    } catch (err) { toast(err.message, 'err'); btn.disabled = false; }
  });
  setTimeout(() => q('#m-user').focus(), 50);
}

/* ---------- проверка обновлений через version.json ---------- */
function isNewer(a, b) {
  const pa = a.split('.').map(Number), pb = b.split('.').map(Number);
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const x = pa[i] || 0, y = pb[i] || 0; if (x !== y) return x > y;
  }
  return false;
}
async function checkUpdates() {
  try {
    const r = await fetch('version.json?t=' + Date.now(), { cache: 'no-store' });
    const info = await r.json();
    if (info.version && isNewer(info.version, APP_VERSION) && $('#update-bar')) {
      $('#update-text').textContent = 'Доступна версия ' + info.version + (info.notes ? ': ' + info.notes : '');
      $('#update-bar').hidden = false;
    }
  } catch (e) { /* нет сети — пропускаем */ }
}
