// Общие функции для всех страниц. Подключается через <script src="common.js?v=3">.
const APP_VERSION = '2.0.0';   // поднимайте при релизе вместе с version.json

// Публичные ключи (publishable) безопасно хранить в коде сайта.
const PROJECTS = {
  // ОСНОВНОЙ проект: аккаунты Quik, новости, публикации, бесплатные ходы
  main:  { url: 'https://tdzumkljkyihugzidiui.supabase.co', key: 'sb_publishable_mRU8lKiQKtC_kGrSO-ILqw_u70pKHo4' },
  // Проект ПОДАРКОВ и ЛИДЕРБОРДА (вход тот же, Quik-аккаунт из основного проекта)
  gifts: { url: 'https://tknqsggjidearkzjgiuo.supabase.co', key: 'sb_publishable_3TfTh6bvDeSxTRjrTymmeQ_1UR9-rdb' },
};
const NET_TIMEOUT = 10000;   // мс: сервер не отвечает — страница не зависает
const APP_LINK = 'https://ddss27799-cmd.github.io/tscompany/';

/* ---------- мелкие помощники ---------- */
const $ = s => document.querySelector(s);
const $$ = s => [...document.querySelectorAll(s)];
const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
const fmtDate = s => new Date(s).toLocaleString('ru-RU', { day: '2-digit', month: 'long', year: 'numeric', hour: '2-digit', minute: '2-digit' });
const fmtShort = s => new Date(s).toLocaleDateString('ru-RU', { day: '2-digit', month: 'short' });
const nameOf = u => (u && (u.display_name || u.username)) || '';

function toast(msg, kind) {
  const t = $('#toast'); if (!t) return;
  t.textContent = msg; t.className = 'show' + (kind ? ' ' + kind : '');
  clearTimeout(toast.timer); toast.timer = setTimeout(() => t.classList.remove('show'), 3200);
}

// Аватар: картинка или цветной кружок с буквой (цвет зависит от логина)
function avatarEl(u, size = 36) {
  const wrap = el('span', 'avatar');
  wrap.style.width = wrap.style.height = size + 'px';
  wrap.style.fontSize = Math.round(size * 0.42) + 'px';
  const name = nameOf(u) || '?';
  if (u && u.avatar && /^https:\/\//i.test(u.avatar)) {
    const img = new Image(); img.src = u.avatar; img.alt = ''; wrap.append(img);
  } else {
    let h = 0; for (const c of (u && u.username) || name) h = (h * 31 + c.charCodeAt(0)) % 360;
    wrap.style.background = `linear-gradient(135deg, hsl(${h} 70% 55%), hsl(${(h + 50) % 360} 70% 40%))`;
    wrap.textContent = name.trim().charAt(0).toUpperCase();
  }
  return wrap;
}

// Полоса загрузки: заполняется за ms миллисекунд
function runLoader(ms = 2800) {
  return new Promise(resolve => {
    const fill = $('#bar-fill');
    const t0 = performance.now();
    (function tick(now) {
      const p = Math.min(1, (now - t0) / ms);
      fill.style.width = (p * 100).toFixed(1) + '%';
      if (p < 1) requestAnimationFrame(tick); else setTimeout(resolve, 250);
    })(t0);
  });
}

/* ---------- сеть ---------- */
function net(url, opts = {}) {
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), NET_TIMEOUT);
  return fetch(url, { ...opts, signal: ctl.signal })
    .catch(() => { throw new Error('Нет связи с сервером. Проверьте интернет и попробуйте ещё раз'); })
    .finally(() => clearTimeout(timer));
}

// Вызов SQL-функции (RPC) в нужном проекте: rpc('main', 'ts_login', {...})
async function rpc(project, name, body) {
  const p = PROJECTS[project];
  const r = await net(p.url + '/rest/v1/rpc/' + name, {
    method: 'POST',
    headers: { apikey: p.key, 'Content-Type': 'application/json' },
    body: JSON.stringify(body || {}),
  });
  const text = await r.text();
  let data = null;
  try { data = text ? JSON.parse(text) : null; } catch (e) { /* не JSON */ }
  if (!r.ok) throw new Error((data && data.message) || 'Ошибка ' + r.status);
  return data;
}
const token = () => localStorage.getItem('ts_token') || '';

/* ---------- аккаунт Quik (основной проект) ---------- */
async function login(username, password) {
  const d = await rpc('main', 'ts_login', { p_username: username, p_password: password });
  localStorage.setItem('ts_token', d.token);
  return d.user;
}
async function register(username, password, display_name) {
  const d = await rpc('main', 'ts_register', { p_username: username, p_password: password, p_display: display_name || null });
  localStorage.setItem('ts_token', d.token);
  return d.user;
}
async function logout() {
  const tok = token();
  if (tok) await rpc('main', 'ts_logout', { p_token: tok }).catch(() => {});
  localStorage.removeItem('ts_token');
}
// Текущий пользователь по сохранённому токену. Возвращает user или null.
async function fetchMe(tok) {
  tok = tok || token();
  if (!tok) return null;
  const d = await rpc('main', 'ts_me', { p_token: tok });
  if (!d) { localStorage.removeItem('ts_token'); return null; }
  return d.user;
}
const isAdmin = me => !!me && me.username.toLowerCase() === 'timatik';   // только для показа кнопок; право проверяет база

/* ---------- верхнее меню ---------- */
function renderTopbar(active, me) {
  const bar = $('#topbar'); if (!bar) return;
  bar.replaceChildren();
  const brand = el('a', 'brand'); brand.href = 'home.html';
  const logo = el('span', 'brand-logo', 'TS'); brand.append(logo, el('span', 'brand-name', 'TScompany'));
  const nav = el('nav', 'nav');
  [['home', 'Главная', 'home.html'], ['gifts', 'Подарки', 'gifts.html'], ['top', 'Лидерборд', 'gifts.html#top']].forEach(([id, label, href]) => {
    const a = el('a', 'nav-link' + (active === id ? ' active' : ''), label); a.href = href; nav.append(a);
  });
  const right = el('div', 'bar-right');
  if (me) {
    const chip = el('div', 'user-chip');
    chip.append(avatarEl(me, 34), el('span', 'user-name', nameOf(me)));
    const out = el('button', 'btn ghost small', 'Выйти');
    out.onclick = async () => { await logout(); location.replace('welcome.html'); };
    right.append(chip, out);
  } else {
    const b = el('button', 'qbtn');
    b.innerHTML = '<span class="qbtn-mark"><svg viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="2.4" stroke-linecap="round"><circle cx="11" cy="11" r="6"/><path d="M15.5 15.5 19 19"/></svg></span>Войти через Quik';
    b.onclick = () => openAuth();
    right.append(b);
  }
  bar.append(brand, nav, right);
}

/* ---------- окно входа / регистрации (Quik-аккаунт) ---------- */
function openAuth(onDone) {
  if ($('#auth-modal')) return;
  let mode = 'login';
  const back = el('div', 'modal-back'); back.id = 'auth-modal';
  const box = el('div', 'modal');
  box.innerHTML = `
    <button class="modal-x" type="button" aria-label="Закрыть">×</button>
    <div class="qmark big"><svg viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="2.2" stroke-linecap="round"><circle cx="11" cy="11" r="6"/><path d="M15.5 15.5 19 19"/></svg></div>
    <h2 id="m-title">Вход в Quik-аккаунт</h2>
    <p class="muted" id="m-sub">Один аккаунт для новостей, подарков и лидерборда.</p>
    <form class="auth-form" id="m-form">
      <input id="m-user" placeholder="Логин" autocomplete="username" required minlength="3" maxlength="20" pattern="[A-Za-z0-9_]+">
      <input id="m-display" placeholder="Имя (необязательно)" maxlength="40" hidden>
      <input id="m-pass" type="password" placeholder="Пароль" autocomplete="current-password" required minlength="6" maxlength="100">
      <button class="btn primary" id="m-submit" type="submit">Войти</button>
    </form>
    <button class="link-btn" id="m-switch" type="button">Нет аккаунта? Зарегистрироваться</button>`;
  back.append(box); document.body.append(back);
  const close = () => back.remove();
  box.querySelector('.modal-x').onclick = close;
  back.addEventListener('mousedown', e => { if (e.target === back) close(); });
  const q = s => box.querySelector(s);
  q('#m-switch').onclick = () => {
    mode = mode === 'login' ? 'register' : 'login';
    const reg = mode === 'register';
    q('#m-display').hidden = !reg;
    q('#m-title').textContent = reg ? 'Создать Quik-аккаунт' : 'Вход в Quik-аккаунт';
    q('#m-submit').textContent = reg ? 'Зарегистрироваться' : 'Войти';
    q('#m-switch').textContent = reg ? 'Уже есть аккаунт? Войти' : 'Нет аккаунта? Зарегистрироваться';
    q('#m-pass').setAttribute('autocomplete', reg ? 'new-password' : 'current-password');
  };
  q('#m-form').addEventListener('submit', async e => {
    e.preventDefault();
    const btn = q('#m-submit'); btn.disabled = true;
    try {
      const u = q('#m-user').value.trim(), p = q('#m-pass').value;
      const me = mode === 'register' ? await register(u, p, q('#m-display').value.trim()) : await login(u, p);
      close(); toast('Добро пожаловать, ' + nameOf(me) + '!', 'ok');
      if (onDone) onDone(me); else location.reload();
    } catch (err) { toast(err.message, 'err'); btn.disabled = false; }
  });
  setTimeout(() => q('#m-user').focus(), 50);
}

/* ---------- проверка обновлений через version.json ---------- */
function isNewer(a, b) {
  const pa = a.split('.').map(Number), pb = b.split('.').map(Number);
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const x = pa[i] || 0, y = pb[i] || 0;
    if (x !== y) return x > y;
  }
  return false;
}
async function checkUpdates() {
  try {
    const r = await net('version.json?t=' + Date.now(), { cache: 'no-store' });
    const info = await r.json();
    if (info.version && isNewer(info.version, APP_VERSION)) {
      $('#update-text').textContent = 'Доступна версия ' + info.version + (info.notes ? ': ' + info.notes : '');
      $('#update-bar').hidden = false;
    }
  } catch (e) { /* нет сети — пропускаем */ }
}
