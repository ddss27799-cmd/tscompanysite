// Общие функции для всех страниц. Подключается через <script src="common.js">.
const APP_VERSION = '1.0.0';   // поднимайте при релизе вместе с version.json
// Supabase: вход идёт через SQL-функции. Публичный ключ безопасно хранить в коде.
const SUPA_URL = 'https://tknqsggjidearkzjgiuo.supabase.co';
const SUPA_KEY = 'sb_publishable_3TfTh6bvDeSxTRjrTymmeQ_1UR9-rdb';
const NET_TIMEOUT = 8000;      // мс: сервер не отвечает — страница не зависает

const $ = s => document.querySelector(s);
const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
const fmtDate = s => new Date(s).toLocaleString('ru-RU', { day:'2-digit', month:'long', year:'numeric', hour:'2-digit', minute:'2-digit' });

function toast(msg) {
  const t = $('#toast'); if (!t) return;
  t.textContent = msg; t.classList.add('show');
  clearTimeout(toast.timer); toast.timer = setTimeout(() => t.classList.remove('show'), 3000);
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

// fetch с таймаутом и понятной ошибкой сети
function net(url, opts = {}) {
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), NET_TIMEOUT);
  return fetch(url, { ...opts, signal: ctl.signal })
    .catch(() => { throw new Error('Нет связи с Supabase. Проверьте интернет и адрес SUPA_URL в common.js'); })
    .finally(() => clearTimeout(timer));
}

// Вызов SQL-функции Supabase через RPC
async function rpc(name, body) {
  const r = await net(SUPA_URL + '/rest/v1/rpc/' + name, {
    method: 'POST',
    headers: { apikey: SUPA_KEY, 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
  const text = await r.text();
  const data = text ? JSON.parse(text) : null;
  if (!r.ok) throw new Error((data && data.message) || 'Ошибка ' + r.status);
  return data;
}

// Регистрация и вход (логин и пароль, без почты)
async function login(username, password) {
  const d = await rpc('ts_login', { p_username: username, p_password: password });
  localStorage.setItem('ts_token', d.token);
  return d.user;
}
async function register(username, password, display_name) {
  const d = await rpc('ts_register', { p_username: username, p_password: password, p_display: display_name || null });
  localStorage.setItem('ts_token', d.token);
  return d.user;
}

async function logout() {
  const tok = localStorage.getItem('ts_token');
  if (tok) await rpc('ts_logout', { p_token: tok }).catch(() => {});
  localStorage.removeItem('ts_token');
}

// Текущий пользователь по сохранённому токену. Возвращает user или null.
async function fetchMe(token) {
  const d = await rpc('ts_me', { p_token: token });
  if (!d) { localStorage.removeItem('ts_token'); return null; }
  return d.user;
}

// Новости, публикации и бесплатные ходы пока работают только через server.js.
// Без отдельного сервера они показывают понятную ошибку.
async function api() {
  throw new Error('Новости и публикации пока не подключены: нужен отдельный сервер (server.js)');
}

// Проверка обновлений через version.json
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
