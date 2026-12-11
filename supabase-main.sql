-- ============================================================================
-- ОСНОВНОЙ ПРОЕКТ  (tdzumkljkyihugzidiui)
-- Аккаунты Quik, новости, публикации, бесплатные ходы.
-- Выполните ЦЕЛИКОМ в Supabase → SQL Editor → Run. Файл можно запускать повторно.
-- Отдельный Node-сервер больше не нужен: вся логика в SQL-функциях (RPC).
-- ============================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------- Настройки ----------
create table if not exists ts_config (
  key   text primary key,
  value text not null
);
insert into ts_config (key, value) values ('admin_username', 'timatik')
on conflict (key) do nothing;
insert into ts_config (key, value) values ('moves_per_day', '5')
on conflict (key) do nothing;

-- ---------- Таблицы ----------
create table if not exists ts_accounts (
  id            uuid primary key default gen_random_uuid(),
  username      text not null,
  username_key  text not null unique,
  display_name  text,
  avatar        text,
  password_hash text not null,
  created_at    timestamptz default now()
);

create table if not exists ts_sessions (
  token_hash   text primary key,
  user_id      text not null,
  username     text not null,
  display_name text,
  avatar       text,
  expires_at   timestamptz not null,
  created_at   timestamptz default now()
);

create table if not exists ts_news (
  id         bigint generated always as identity primary key,
  title      text not null,
  body       text,
  created_at timestamptz default now()
);

create table if not exists ts_posts (
  id           bigint generated always as identity primary key,
  user_id      text not null,
  username     text not null,
  display_name text,
  text         text not null check (char_length(text) <= 2000),
  created_at   timestamptz default now()
);

create table if not exists ts_moves_claims (
  user_id    text not null,
  claim_date date not null,
  amount     int  not null,
  primary key (user_id, claim_date)
);

-- Если таблицы остались от старой версии, добираем недостающие колонки
alter table ts_accounts add column if not exists username_key  text;
alter table ts_accounts add column if not exists display_name  text;
alter table ts_accounts add column if not exists avatar        text;
alter table ts_accounts add column if not exists password_hash text;
alter table ts_sessions add column if not exists user_id       text;
alter table ts_sessions add column if not exists username      text;
alter table ts_sessions add column if not exists display_name  text;
alter table ts_sessions add column if not exists avatar        text;
alter table ts_sessions add column if not exists expires_at    timestamptz;
alter table ts_posts    add column if not exists display_name  text;

-- RLS включён без политик: напрямую таблицы недоступны, только через функции
alter table ts_config       enable row level security;
alter table ts_accounts     enable row level security;
alter table ts_sessions     enable row level security;
alter table ts_news         enable row level security;
alter table ts_posts        enable row level security;
alter table ts_moves_claims enable row level security;

-- ---------- Внутренняя проверка сессии (наружу не отдаётся) ----------
create or replace function public.ts_session_user(p_token text)
returns ts_sessions
language sql stable security definer set search_path = public, extensions
as $$
  select s.* from ts_sessions s
  where s.token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex')
    and s.expires_at > now()
  limit 1;
$$;
revoke all on function public.ts_session_user(text) from public, anon, authenticated;

-- ---------- Регистрация ----------
create or replace function public.ts_register(p_username text, p_password text, p_display text default null)
returns json
language plpgsql security definer set search_path = public, extensions
as $$
declare
  uname text := trim(coalesce(p_username, ''));
  acc ts_accounts;
  tok text;
begin
  if uname !~ '^[A-Za-z0-9_]{3,20}$' then
    raise exception 'Логин: от 3 до 20 символов, латиница, цифры и _';
  end if;
  if p_password is null or length(p_password) < 6 or length(p_password) > 100 then
    raise exception 'Пароль: от 6 до 100 символов';
  end if;
  if exists (select 1 from ts_accounts where username_key = lower(uname)) then
    raise exception 'Такой логин уже занят';
  end if;

  insert into ts_accounts (username, username_key, display_name, password_hash)
  values (uname, lower(uname), nullif(left(trim(coalesce(p_display, '')), 40), ''),
          crypt(p_password, gen_salt('bf')))
  returning * into acc;

  tok := encode(gen_random_bytes(32), 'hex');
  insert into ts_sessions (token_hash, user_id, username, display_name, avatar, expires_at)
  values (encode(digest(tok, 'sha256'), 'hex'), acc.id::text, acc.username, acc.display_name, acc.avatar,
          now() + interval '30 days');

  return json_build_object('token', tok, 'user', json_build_object(
    'user_id', acc.id, 'username', acc.username, 'display_name', acc.display_name, 'avatar', acc.avatar));
end $$;

-- ---------- Вход ----------
create or replace function public.ts_login(p_username text, p_password text)
returns json
language plpgsql security definer set search_path = public, extensions
as $$
declare
  acc ts_accounts;
  tok text;
begin
  select * into acc from ts_accounts
  where username_key = lower(trim(coalesce(p_username, '')));

  if acc.id is null then
    perform crypt(coalesce(p_password, ''), gen_salt('bf'));
    raise exception 'Неверный логин или пароль';
  end if;
  if acc.password_hash is distinct from crypt(coalesce(p_password, ''), acc.password_hash) then
    raise exception 'Неверный логин или пароль';
  end if;

  -- заодно чистим просроченные сессии
  delete from ts_sessions where expires_at < now();

  tok := encode(gen_random_bytes(32), 'hex');
  insert into ts_sessions (token_hash, user_id, username, display_name, avatar, expires_at)
  values (encode(digest(tok, 'sha256'), 'hex'), acc.id::text, acc.username, acc.display_name, acc.avatar,
          now() + interval '30 days');

  return json_build_object('token', tok, 'user', json_build_object(
    'user_id', acc.id, 'username', acc.username, 'display_name', acc.display_name, 'avatar', acc.avatar));
end $$;

-- ---------- Кто я (по токену). Эту функцию использует и проект подарков ----------
create or replace function public.ts_me(p_token text)
returns json
language sql stable security definer set search_path = public, extensions
as $$
  select json_build_object('user', json_build_object(
    'user_id', s.user_id, 'username', s.username, 'display_name', s.display_name, 'avatar', s.avatar))
  from ts_sessions s
  where s.token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex')
    and s.expires_at > now();
$$;

-- ---------- Выход ----------
create or replace function public.ts_logout(p_token text)
returns void
language sql security definer set search_path = public, extensions
as $$
  delete from ts_sessions where token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex');
$$;

-- ---------- Новости ----------
create or replace function public.ts_news_list()
returns json
language sql stable security definer set search_path = public, extensions
as $$
  select coalesce(json_agg(n order by n.created_at desc), '[]'::json)
  from (select id, title, body, created_at from ts_news order by created_at desc limit 20) n;
$$;

create or replace function public.ts_news_add(p_token text, p_title text, p_body text default null)
returns json
language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; adm text;
begin
  s := ts_session_user(p_token);
  if s.token_hash is null then raise exception 'Нужен вход'; end if;
  select value into adm from ts_config where key = 'admin_username';
  if lower(s.username) <> lower(adm) then raise exception 'Публиковать новости может только %', adm; end if;
  if length(trim(coalesce(p_title, ''))) not between 1 and 120 then raise exception 'Заголовок: от 1 до 120 символов'; end if;
  insert into ts_news (title, body) values (trim(p_title), nullif(left(trim(coalesce(p_body, '')), 2000), ''));
  return json_build_object('ok', true);
end $$;

-- ---------- Публикации ----------
create or replace function public.ts_posts_list()
returns json
language sql stable security definer set search_path = public, extensions
as $$
  select coalesce(json_agg(p order by p.created_at desc), '[]'::json)
  from (select id, username, display_name, text, created_at from ts_posts order by created_at desc limit 50) p;
$$;

create or replace function public.ts_post_add(p_token text, p_text text)
returns json
language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; adm text; clean text := trim(coalesce(p_text, ''));
begin
  s := ts_session_user(p_token);
  if s.token_hash is null then raise exception 'Нужен вход'; end if;
  select value into adm from ts_config where key = 'admin_username';
  if lower(s.username) <> lower(adm) then raise exception 'Публиковать может только %', adm; end if;
  if length(clean) not between 1 and 2000 then raise exception 'Текст от 1 до 2000 символов'; end if;
  insert into ts_posts (user_id, username, display_name, text)
  values (s.user_id, s.username, s.display_name, clean);
  return json_build_object('ok', true);
end $$;

-- ---------- Бесплатные ходы: раз в сутки ----------
create or replace function public.ts_claim_moves(p_token text)
returns json
language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; amt int;
begin
  s := ts_session_user(p_token);
  if s.token_hash is null then raise exception 'Нужен вход'; end if;
  select value::int into amt from ts_config where key = 'moves_per_day';
  begin
    insert into ts_moves_claims (user_id, claim_date, amount)
    values (s.user_id, (now() at time zone 'utc')::date, amt);
  exception when unique_violation then
    raise exception 'Ходы уже получены сегодня';
  end;
  return json_build_object('ok', true, 'amount', amt);
end $$;

create or replace function public.ts_moves_status(p_token text)
returns json
language plpgsql stable security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_session_user(p_token);
  if s.token_hash is null then return json_build_object('claimed_today', false, 'total', 0); end if;
  return json_build_object(
    'claimed_today', exists (select 1 from ts_moves_claims where user_id = s.user_id and claim_date = (now() at time zone 'utc')::date),
    'total', coalesce((select sum(amount) from ts_moves_claims where user_id = s.user_id), 0));
end $$;

-- ---------- Права: сайт вызывает функции с публичным ключом ----------
grant execute on function public.ts_register(text, text, text)   to anon, authenticated;
grant execute on function public.ts_login(text, text)            to anon, authenticated;
grant execute on function public.ts_me(text)                     to anon, authenticated;
grant execute on function public.ts_logout(text)                 to anon, authenticated;
grant execute on function public.ts_news_list()                  to anon, authenticated;
grant execute on function public.ts_news_add(text, text, text)   to anon, authenticated;
grant execute on function public.ts_posts_list()                 to anon, authenticated;
grant execute on function public.ts_post_add(text, text)         to anon, authenticated;
grant execute on function public.ts_claim_moves(text)            to anon, authenticated;
grant execute on function public.ts_moves_status(text)           to anon, authenticated;

-- ---------- Первая новость ----------
insert into ts_news (title, body)
select 'Добро пожаловать', 'Мы запустили TScompany. Здесь новости, подарки и лидерборд.'
where not exists (select 1 from ts_news);

-- Обновить кэш API (иначе: "Could not find the function ... in the schema cache")
notify pgrst, 'reload schema';
