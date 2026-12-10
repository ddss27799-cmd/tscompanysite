// Общие функции для всех страниц. Подключается через <script src="common.js">.
const APP_VERSION = '1.0.0';   // поднимайте при релизе вместе с version.json
const CLIENT_ID = '28e427b8-f409-448e-b3b9-5f1a8059133c';
const QUIK_CONNECT = 'https://ddss27799-cmd.github.io/tscompany/connect.html';
const APP_URL = 'https://ddss27799-cmd.github.io/tscompany/';
// Адрес, где запущен server.js (НЕ GitHub Pages: там Node.js не работает).
// Пример: 'https://tscompany-api.onrender.com'
const API_BASE = 'https://YOUR-SERVER-ADDRESS';
const NET_TIMEOUT = 8000;   // мс: если сервер не отвечает, страница не зависает

// fetch с таймаутом
function net(url, opts = {}) {
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), NET_TIMEOUT);
  return fetch(url, { ...opts, signal: ctl.signal })
    .catch(() => { throw new Error('Нет связи с сервером входа. Проверьте API_BASE в common.js'); })
    .finally(() => clearTimeout(timer));
}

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

// Вход через Quik. state сохраняем до перехода и проверяем при возврате.
function makeState() {
  return Array.from(crypto.getRandomValues(new Uint32Array(4))).map(n => n.toString(36)).join('');
}
function startQuik() {
  const state = makeState();
  sessionStorage.setItem('quik_state', state);
  const back = new URL('welcome.html', location.href).href;   // Quik вернёт сюда с ?code=...&state=...
  location.href = QUIK_CONNECT + '?c=' + CLIENT_ID +
    '&s=' + encodeURIComponent(state) + '&r=' + encodeURIComponent(back);
}

// Обработка возврата из Quik. Возвращает user или null.
async function handleCallback() {
  const q = new URLSearchParams(location.search);
  const code = q.get('code'), state = q.get('state');
  if (!code) return null;
  history.replaceState(null, '', location.pathname);
  const saved = sessionStorage.getItem('quik_state');
  sessionStorage.removeItem('quik_state');
  if (!saved || saved !== state) throw new Error('Вход отменён: проверка не пройдена');
  const r = await net(API_BASE + '/api/quik-callback', {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ code })
  });
  const data = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(data.error || ('Сервер входа ответил ошибкой ' + r.status));
  localStorage.setItem('ts_token', data.token);
  return data.user;
}

async function fetchMe(token) {
  const r = await net(API_BASE + '/api/me', { headers: { Authorization: 'Bearer ' + token } });
  if (r.status === 401) localStorage.removeItem('ts_token');
  if (!r.ok) return null;
  return (await r.json()).user;
}

async function api(path, opts = {}) {
  const tok = localStorage.getItem('ts_token');
  const headers = { 'Content-Type': 'application/json' };
  if (tok) headers.Authorization = 'Bearer ' + tok;
  const r = await net(API_BASE + path, { ...opts, headers });
  const data = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(data.error || 'Ошибка сервера');
  return data;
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
