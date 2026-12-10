// server.js — Node.js 18+ (fetch встроен), без внешних пакетов.
// Запуск:
//   QUIK_CLIENT_SECRET=... SUPA_ANON_KEY=... SUPABASE_SERVICE_KEY=... node server.js
// Все секреты только в переменных окружения, не в коде.

const http = require('http');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const PORT = process.env.PORT || 3000;
const SUPA_URL = process.env.SUPA_URL || 'https://tdzumkljkyihugzidiui.supabase.co';
const SUPA_ANON = process.env.SUPA_ANON_KEY;            // publishable-ключ (для RPC Quik)
const SUPA_SERVICE = process.env.SUPABASE_SERVICE_KEY;  // secret/service-ключ (только сервер)
const CLIENT_ID = '28e427b8-f409-448e-b3b9-5f1a8059133c';
const CLIENT_SECRET = process.env.QUIK_CLIENT_SECRET;
const ADMIN_USERNAME = process.env.ADMIN_USERNAME || 'Timatik';
const MOVES_PER_DAY = 5;
const SESSION_DAYS = 30;
const ROOT = __dirname;
const ALLOWED_ORIGIN = process.env.ALLOWED_ORIGIN || 'https://ddss27799-cmd.github.io';

const MIME = {
  '.html': 'text/html; charset=utf-8', '.json': 'application/json; charset=utf-8',
  '.png': 'image/png', '.jpg': 'image/jpeg', '.css': 'text/css', '.js': 'text/javascript',
};
// Какие файлы отдаём наружу. Только явный список, чтобы server.js и остальное не были доступны.
function staticPath(p) {
  const allowed = {
    '/': 'index.html', '/index.html': 'index.html', '/welcome.html': 'welcome.html',
    '/home.html': 'home.html', '/version.json': 'version.json', '/style.css': 'style.css',
    '/common.js': 'common.js', '/loading.jpg': 'loading.jpg', '/bg.jpg': 'bg.jpg', '/home.jpg': 'home.jpg',
  };
  return allowed[p] || null;   // server.js и supabase.sql наружу не отдаём
}

/* ---------- утилиты ---------- */
function httpError(status, message) { const e = new Error(message); e.status = status; return e; }
function send(res, status, obj) {
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify(obj));
}
function sha256(s) { return crypto.createHash('sha256').update(s).digest('hex'); }
function pubUser(u) { return { user_id: u.user_id, username: u.username, display_name: u.display_name, avatar: u.avatar }; }

function readJson(req) {
  return new Promise((resolve, reject) => {
    let data = '';
    req.on('data', chunk => {
      data += chunk;
      if (data.length > 100_000) { req.destroy(); reject(httpError(413, 'Слишком большой запрос')); }
    });
    req.on('end', () => {
      try { resolve(data ? JSON.parse(data) : {}); }
      catch { reject(httpError(400, 'Некорректный JSON')); }
    });
  });
}

function sendFile(res, rel) {
  const file = path.normalize(path.join(ROOT, rel));
  if (!file.startsWith(ROOT + path.sep)) return send(res, 403, { error: 'forbidden' });
  fs.readFile(file, (err, data) => {
    if (err) return send(res, 404, { error: 'not found' });
    res.writeHead(200, {
      'Content-Type': MIME[path.extname(file)] || 'application/octet-stream',
      'Cache-Control': rel === 'version.json' ? 'no-store' : 'public, max-age=3600',
    });
    res.end(data);
  });
}

/* ---------- Supabase ---------- */
async function sb(method, table, { query = '', body, prefer } = {}) {
  const headers = { apikey: SUPA_SERVICE, 'Content-Type': 'application/json' };
  if (prefer) headers.Prefer = prefer;
  const r = await fetch(`${SUPA_URL}/rest/v1/${table}${query}`, {
    method, headers, body: body ? JSON.stringify(body) : undefined,
  });
  const text = await r.text();
  const data = text ? JSON.parse(text) : null;
  if (!r.ok) {
    const e = new Error(data?.message || 'Ошибка базы данных');
    e.code = data?.code; e.status = 500;
    throw e;
  }
  return data;
}

/* ---------- Quik ---------- */
async function quikUser(code) {
  const r = await fetch(SUPA_URL + '/rest/v1/rpc/quik_verify_code', {
    method: 'POST',
    headers: { apikey: SUPA_ANON, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_client: CLIENT_ID, p_secret: CLIENT_SECRET, p_code: code }),
  });
  if (!r.ok) {
    console.error('Quik verify failed:', r.status, await r.text());
    throw httpError(401, 'Вход не подтверждён: проверьте QUIK_CLIENT_SECRET и SUPA_ANON_KEY на сервере');
  }
  const rows = await r.json();
  return rows[0] || null; // user_id, username, display_name, avatar
}

/* ---------- сессии ---------- */
async function currentSession(req) {
  const h = req.headers.authorization || '';
  const token = h.startsWith('Bearer ') ? h.slice(7) : '';
  if (!/^[0-9a-f]{64}$/.test(token)) throw httpError(401, 'Нужен вход');
  const rows = await sb('GET', 'ts_sessions', {
    query: `?token_hash=eq.${sha256(token)}&expires_at=gt.${new Date().toISOString()}&select=*`,
  });
  if (!rows[0]) throw httpError(401, 'Сессия истекла, войдите снова');
  return rows[0];
}

/* ---------- маршруты API ---------- */
async function api(req, res, url) {
  const p = url.pathname, m = req.method;

  if (m === 'GET' && p === '/api/news') {
    return send(res, 200, await sb('GET', 'ts_news', {
      query: '?select=id,title,body,created_at&order=created_at.desc&limit=20',
    }));
  }

  if (m === 'GET' && p === '/api/posts') {
    return send(res, 200, await sb('GET', 'ts_posts', {
      query: '?select=id,username,display_name,text,created_at&order=created_at.desc&limit=50',
    }));
  }

  // Вход: фронт передаёт code после проверки state (state сравнивается в браузере с sessionStorage)
  if (m === 'POST' && p === '/api/quik-callback') {
    const { code } = await readJson(req);
    if (!code) throw httpError(400, 'Нет code');
    const u = await quikUser(code);
    if (!u) throw httpError(401, 'Вход не удался');

    const token = crypto.randomBytes(32).toString('hex');   // отдаём клиенту
    await sb('POST', 'ts_sessions', {
      prefer: 'return=minimal',
      body: {
        token_hash: sha256(token), user_id: u.user_id, username: u.username,
        display_name: u.display_name, avatar: u.avatar,
        expires_at: new Date(Date.now() + SESSION_DAYS * 864e5).toISOString(),
      },
    });
    return send(res, 200, { token, user: pubUser(u) });
  }

  if (m === 'GET' && p === '/api/me') {
    const s = await currentSession(req);
    return send(res, 200, { user: pubUser(s) });
  }

  // Публикации: право проверяется на сервере, а не в браузере
  if (m === 'POST' && p === '/api/posts') {
    const s = await currentSession(req);
    if (s.username !== ADMIN_USERNAME) throw httpError(403, `Публиковать может только ${ADMIN_USERNAME}`);
    const { text } = await readJson(req);
    const clean = String(text || '').trim();
    if (!clean || clean.length > 2000) throw httpError(400, 'Текст от 1 до 2000 символов');
    await sb('POST', 'ts_posts', {
      prefer: 'return=minimal',
      body: { user_id: s.user_id, username: s.username, display_name: s.display_name, text: clean },
    });
    return send(res, 201, { ok: true });
  }

  // Бесплатные ходы: одна выдача в сутки на пользователя (unique (user_id, claim_date) в БД)
  if (m === 'POST' && p === '/api/claim-moves') {
    const s = await currentSession(req);
    const today = new Date().toISOString().slice(0, 10);
    try {
      await sb('POST', 'ts_moves_claims', {
        prefer: 'return=minimal',
        body: { user_id: s.user_id, claim_date: today, amount: MOVES_PER_DAY },
      });
    } catch (e) {
      if (e.code === '23505') throw httpError(409, 'Ходы уже получены сегодня');
      throw e;
    }
    return send(res, 200, { ok: true, amount: MOVES_PER_DAY });
  }

  send(res, 404, { error: 'not found' });
}

/* ---------- сервер ---------- */
const server = http.createServer(async (req, res) => {
  // CORS: сайт на GitHub Pages обращается к этому серверу с другого домена
  res.setHeader('Access-Control-Allow-Origin', ALLOWED_ORIGIN);
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type, Authorization');
  if (req.method === 'OPTIONS') { res.writeHead(204); return res.end(); }
  try {
    const url = new URL(req.url, 'http://localhost');
    if (req.method === 'GET') {
      const file = staticPath(url.pathname);
      if (file) return sendFile(res, file);
    }
    if (url.pathname.startsWith('/api/')) return await api(req, res, url);
    send(res, 404, { error: 'not found' });
  } catch (e) {
    if (!e.status) console.error(e);
    send(res, e.status || 500, { error: e.status ? e.message : 'Внутренняя ошибка сервера' });
  }
});

server.listen(PORT, () => console.log('TScompany server on port ' + PORT));
