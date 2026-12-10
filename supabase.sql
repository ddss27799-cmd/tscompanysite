-- Выполните целиком в Supabase → SQL Editor.
-- Вход работает через SQL-функции (RPC), Edge Functions и отдельный сервер для входа не нужны.

create extension if not exists pgcrypto with schema extensions;

-- Таблица из прошлой версии (удалится, только если она пустая)
drop table if exists ts_users;

-- Аккаунты: логин и bcrypt-хеш пароля, без почты
create table if not exists ts_accounts (
  id            uuid primary key default gen_random_uuid(),
  username      text not null,
  username_key  text not null unique,      -- логин в нижнем регистре
  display_name  text,
  avatar        text,
  password_hash text not null,
  created_at    timestamptz default now()
);

-- Сессии: хранится хеш токена, сам токен только у браузера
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

-- RLS включён без политик: таблицы напрямую недоступны, только через функции ниже
alter table ts_accounts     enable row level security;
alter table ts_sessions     enable row level security;
alter table ts_news         enable row level security;
alter table ts_posts        enable row level security;
alter table ts_moves_claims enable row level security;

-- Регистрация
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

-- Вход по логину и паролю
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
    perform crypt(coalesce(p_password, ''), gen_salt('bf'));   -- время ответа не выдаёт, есть ли логин
    raise exception 'Неверный логин или пароль';
  end if;
  if acc.password_hash is distinct from crypt(coalesce(p_password, ''), acc.password_hash) then
    raise exception 'Неверный логин или пароль';
  end if;

  tok := encode(gen_random_bytes(32), 'hex');
  insert into ts_sessions (token_hash, user_id, username, display_name, avatar, expires_at)
  values (encode(digest(tok, 'sha256'), 'hex'), acc.id::text, acc.username, acc.display_name, acc.avatar,
          now() + interval '30 days');

  return json_build_object('token', tok, 'user', json_build_object(
    'user_id', acc.id, 'username', acc.username, 'display_name', acc.display_name, 'avatar', acc.avatar));
end $$;

-- Проверка сессии: вернёт пользователя или null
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

-- Выход: удалить сессию
create or replace function public.ts_logout(p_token text)
returns void
language sql security definer set search_path = public, extensions
as $$
  delete from ts_sessions where token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex');
$$;

-- Разрешаем сайту вызывать функции (с публичным ключом)
grant execute on function public.ts_register(text, text, text) to anon, authenticated;
grant execute on function public.ts_login(text, text)          to anon, authenticated;
grant execute on function public.ts_me(text)                   to anon, authenticated;
grant execute on function public.ts_logout(text)               to anon, authenticated;

-- Пример новости
insert into ts_news (title, body) values
  ('Добро пожаловать', 'Мы запустили TScompany. Следите за новостями здесь.');

-- Обновить кэш схемы API (иначе Supabase не видит новые функции: "Could not find the function ... in the schema cache")
notify pgrst, 'reload schema';
