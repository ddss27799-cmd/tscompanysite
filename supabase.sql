-- ============================================================================
-- TScompany: ЕДИНАЯ миграция (один проект Supabase).
-- Заменяет supabase.sql, supabase-main.sql и supabase-gifts.sql.
-- Выполните ЦЕЛИКОМ: SQL Editor -> Run. Можно запускать повторно.
-- ============================================================================
create extension if not exists pgcrypto with schema extensions;

-- ---------- Настройки ----------
create table if not exists ts_config (key text primary key, value text not null);
insert into ts_config (key, value) values
  ('admin_username', 'timatik'),        -- создатель: новости, публикации, призы, plus points
  ('moves_per_day', '5'),
  ('play_minutes_per_point', '10'),     -- каждые 10 минут игры автор получает очки
  ('points_per_play', '1')
on conflict (key) do nothing;

-- ---------- Таблицы ----------
create table if not exists ts_accounts (
  id uuid primary key default gen_random_uuid(),
  username text not null, username_key text not null unique,
  display_name text, avatar text, password_hash text not null,
  created_at timestamptz default now()
);
create table if not exists ts_sessions (
  token_hash text primary key, user_id text not null, username text not null,
  display_name text, avatar text, expires_at timestamptz not null,
  created_at timestamptz default now()
);
create table if not exists ts_news (
  id bigint generated always as identity primary key,
  title text not null, body text, created_at timestamptz default now()
);
create table if not exists ts_posts (
  id bigint generated always as identity primary key,
  user_id text not null, username text not null, display_name text,
  text text not null check (char_length(text) <= 2000),
  created_at timestamptz default now()
);
create table if not exists ts_moves_claims (
  user_id text not null, claim_date date not null, amount int not null,
  primary key (user_id, claim_date)
);
create table if not exists ts_gifts (
  id bigint generated always as identity primary key,
  title text not null check (char_length(title) between 1 and 80),
  description text check (char_length(description) <= 500),
  prize text not null check (char_length(prize) between 1 and 80),
  image text check (char_length(image) <= 500),
  rarity text not null default 'common' check (rarity in ('common','rare','epic','legendary')),
  points int not null default 10 check (points between 0 and 100000),
  max_claims int check (max_claims is null or max_claims >= 1),
  expires_at timestamptz, created_by text, created_at timestamptz not null default now()
);
create table if not exists ts_gift_claims (
  gift_id bigint not null references ts_gifts(id) on delete cascade,
  user_id text not null, username text not null, display_name text, avatar text,
  points int not null default 0, claimed_at timestamptz not null default now(),
  primary key (gift_id, user_id)
);
-- Plus points: баланс каждого пользователя
create table if not exists ts_wallets (
  user_id text primary key,
  balance int not null default 0 check (balance >= 0)
);
-- Группы: создатель приглашает, принявшие становятся участниками (и контактами)
create table if not exists ts_groups (
  id bigint generated always as identity primary key,
  name text not null check (char_length(name) between 1 and 60),
  owner_id text not null, created_at timestamptz default now()
);
create table if not exists ts_group_members (
  group_id bigint not null references ts_groups(id) on delete cascade,
  user_id text not null, username text not null, display_name text,
  primary key (group_id, user_id)
);
create table if not exists ts_invites (
  id bigint generated always as identity primary key,
  group_id bigint not null references ts_groups(id) on delete cascade,
  from_id text not null, to_id text not null, to_username text not null,
  status text not null default 'pending' check (status in ('pending','accepted','declined')),
  created_at timestamptz default now(),
  unique (group_id, to_id)
);
-- Личные сообщения: только между людьми из одной группы
create table if not exists ts_dm (
  id bigint generated always as identity primary key,
  from_id text not null, to_id text not null,
  text text not null check (char_length(text) between 1 and 2000),
  created_at timestamptz default now()
);
create index if not exists ts_dm_pair_idx on ts_dm (from_id, to_id, created_at);
-- Игры пользователей
create table if not exists ts_games (
  id bigint generated always as identity primary key,
  owner_id text not null, owner_name text not null,
  title text not null check (char_length(title) between 1 and 80),
  description text check (char_length(description) <= 500),
  cover text check (char_length(cover) <= 500),
  url text check (char_length(url) <= 500),          -- игра по ссылке https://
  html text check (char_length(html) <= 500000),     -- или HTML-файл прямо в базе
  price int not null default 0 check (price between 0 and 100000),  -- цена в plus points
  ad_title text check (char_length(ad_title) <= 80),
  ad_text text check (char_length(ad_text) <= 200),
  ad_url text check (char_length(ad_url) <= 500),
  created_at timestamptz default now(),
  check (url is not null or html is not null)
);
create table if not exists ts_game_access (
  game_id bigint references ts_games(id) on delete cascade,
  user_id text, primary key (game_id, user_id)
);
-- Время в игре: раз в минуту присылает клиент, сервер считает сам
create table if not exists ts_play (
  game_id bigint references ts_games(id) on delete cascade,
  user_id text, seconds int not null default 0, credited int not null default 0,
  last_at timestamptz, primary key (game_id, user_id)
);

-- Колонки для старых баз
alter table ts_accounts add column if not exists display_name text;
alter table ts_accounts add column if not exists avatar text;
alter table ts_sessions add column if not exists display_name text;
alter table ts_sessions add column if not exists avatar text;
alter table ts_posts    add column if not exists display_name text;

-- RLS включён без политик: таблицы доступны только через функции
do $$ declare t text; begin
  foreach t in array array['ts_config','ts_accounts','ts_sessions','ts_news','ts_posts','ts_moves_claims',
    'ts_gifts','ts_gift_claims','ts_wallets','ts_groups','ts_group_members','ts_invites','ts_dm',
    'ts_games','ts_game_access','ts_play'] loop
    execute format('alter table %I enable row level security', t);
  end loop;
end $$;

-- ---------- Внутренние помощники (наружу не отдаются) ----------
create or replace function public.ts_session_user(p_token text)
returns ts_sessions language sql stable security definer set search_path = public, extensions
as $$
  select s.* from ts_sessions s
  where s.token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex') and s.expires_at > now()
  limit 1;
$$;

create or replace function public.ts_need(p_token text)
returns ts_sessions language plpgsql stable security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_session_user(p_token);
  if s.token_hash is null then raise exception 'Нужен вход'; end if;
  return s;
end $$;

create or replace function public.ts_is_admin(p_username text)
returns boolean language sql stable security definer set search_path = public
as $$
  select lower(coalesce(p_username, '')) = lower((select value from ts_config where key = 'admin_username'));
$$;

-- ---------- Аккаунт ----------
create or replace function public.ts_register(p_username text, p_password text, p_display text default null)
returns json language plpgsql security definer set search_path = public, extensions
as $$
declare uname text := trim(coalesce(p_username, '')); acc ts_accounts; tok text;
begin
  if uname !~ '^[A-Za-z0-9_]{3,20}$' then raise exception 'Логин: от 3 до 20 символов, латиница, цифры и _'; end if;
  if p_password is null or length(p_password) < 6 or length(p_password) > 100 then raise exception 'Пароль: от 6 до 100 символов'; end if;
  if exists (select 1 from ts_accounts where username_key = lower(uname)) then raise exception 'Такой логин уже занят'; end if;
  insert into ts_accounts (username, username_key, display_name, password_hash)
  values (uname, lower(uname), nullif(left(trim(coalesce(p_display, '')), 40), ''), crypt(p_password, gen_salt('bf')))
  returning * into acc;
  tok := encode(gen_random_bytes(32), 'hex');
  insert into ts_sessions (token_hash, user_id, username, display_name, avatar, expires_at)
  values (encode(digest(tok, 'sha256'), 'hex'), acc.id::text, acc.username, acc.display_name, acc.avatar, now() + interval '30 days');
  return json_build_object('token', tok);
end $$;

create or replace function public.ts_login(p_username text, p_password text)
returns json language plpgsql security definer set search_path = public, extensions
as $$
declare acc ts_accounts; tok text;
begin
  select * into acc from ts_accounts where username_key = lower(trim(coalesce(p_username, '')));
  if acc.id is null then perform crypt(coalesce(p_password, ''), gen_salt('bf')); raise exception 'Неверный логин или пароль'; end if;
  if acc.password_hash is distinct from crypt(coalesce(p_password, ''), acc.password_hash) then raise exception 'Неверный логин или пароль'; end if;
  delete from ts_sessions where expires_at < now();
  tok := encode(gen_random_bytes(32), 'hex');
  insert into ts_sessions (token_hash, user_id, username, display_name, avatar, expires_at)
  values (encode(digest(tok, 'sha256'), 'hex'), acc.id::text, acc.username, acc.display_name, acc.avatar, now() + interval '30 days');
  return json_build_object('token', tok);
end $$;

-- Кто я: null, если сессии нет. is_admin и balance нужны интерфейсу
create or replace function public.ts_me(p_token text)
returns json language plpgsql stable security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_session_user(p_token);
  if s.token_hash is null then return null; end if;
  return json_build_object('user_id', s.user_id, 'username', s.username, 'display_name', s.display_name,
    'avatar', s.avatar, 'is_admin', ts_is_admin(s.username),
    'balance', coalesce((select balance from ts_wallets where user_id = s.user_id), 0));
end $$;

create or replace function public.ts_logout(p_token text)
returns void language sql security definer set search_path = public, extensions
as $$ delete from ts_sessions where token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex'); $$;

-- ---------- Главная: новости, публикации, ходы ----------
create or replace function public.ts_news_list()
returns json language sql stable security definer set search_path = public
as $$
  select coalesce(json_agg(n order by n.created_at desc), '[]'::json)
  from (select id, title, body, created_at from ts_news order by created_at desc limit 20) n;
$$;

create or replace function public.ts_news_add(p_token text, p_title text, p_body text default null)
returns json language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_need(p_token);
  if not ts_is_admin(s.username) then raise exception 'Публиковать новости может только создатель'; end if;
  if length(trim(coalesce(p_title, ''))) not between 1 and 120 then raise exception 'Заголовок: от 1 до 120 символов'; end if;
  insert into ts_news (title, body) values (trim(p_title), nullif(left(trim(coalesce(p_body, '')), 2000), ''));
  return json_build_object('ok', true);
end $$;

create or replace function public.ts_posts_list()
returns json language sql stable security definer set search_path = public
as $$
  select coalesce(json_agg(p order by p.created_at desc), '[]'::json)
  from (select id, username, display_name, text, created_at from ts_posts order by created_at desc limit 50) p;
$$;

create or replace function public.ts_post_add(p_token text, p_text text)
returns json language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; clean text := trim(coalesce(p_text, ''));
begin
  s := ts_need(p_token);
  if not ts_is_admin(s.username) then raise exception 'Публиковать может только создатель'; end if;
  if length(clean) not between 1 and 2000 then raise exception 'Текст от 1 до 2000 символов'; end if;
  insert into ts_posts (user_id, username, display_name, text) values (s.user_id, s.username, s.display_name, clean);
  return json_build_object('ok', true);
end $$;

create or replace function public.ts_claim_moves(p_token text)
returns json language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; amt int;
begin
  s := ts_need(p_token);
  select value::int into amt from ts_config where key = 'moves_per_day';
  begin
    insert into ts_moves_claims (user_id, claim_date, amount) values (s.user_id, (now() at time zone 'utc')::date, amt);
  exception when unique_violation then raise exception 'Ходы уже получены сегодня'; end;
  return json_build_object('ok', true, 'amount', amt);
end $$;

create or replace function public.ts_moves_status(p_token text)
returns json language plpgsql stable security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_session_user(p_token);
  if s.token_hash is null then return json_build_object('claimed_today', false, 'total', 0); end if;
  return json_build_object(
    'claimed_today', exists (select 1 from ts_moves_claims where user_id = s.user_id and claim_date = (now() at time zone 'utc')::date),
    'total', coalesce((select sum(amount) from ts_moves_claims where user_id = s.user_id), 0));
end $$;

-- ---------- Призы ----------
create or replace function public.ts_gifts_list(p_token text default null)
returns jsonb language plpgsql stable security definer set search_path = public
as $$
declare s ts_sessions; uid text;
begin
  s := ts_session_user(coalesce(p_token, ''));
  uid := s.user_id;
  return coalesce((
    select jsonb_agg(to_jsonb(x) order by x.created_at desc) from (
      select g.id, g.title, g.description, g.prize, g.image, g.rarity, g.points, g.max_claims, g.expires_at, g.created_at,
             (select count(*) from ts_gift_claims c where c.gift_id = g.id)::int as claimed_count,
             (uid is not null and exists (select 1 from ts_gift_claims c where c.gift_id = g.id and c.user_id = uid)) as claimed,
             (g.expires_at is not null and g.expires_at < now()) as expired
      from ts_gifts g order by g.created_at desc limit 100) x), '[]'::jsonb);
end $$;

create or replace function public.ts_gift_add(p_token text, p_title text, p_description text, p_prize text,
  p_image text default null, p_rarity text default 'common', p_points int default 10,
  p_max_claims int default null, p_expires_at timestamptz default null)
returns jsonb language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; img text := nullif(trim(coalesce(p_image, '')), '');
begin
  s := ts_need(p_token);
  if not ts_is_admin(s.username) then raise exception 'Выкладывать призы может только создатель'; end if;
  if length(trim(coalesce(p_title, ''))) not between 1 and 80 then raise exception 'Название: от 1 до 80 символов'; end if;
  if length(trim(coalesce(p_prize, ''))) not between 1 and 80 then raise exception 'Приз: от 1 до 80 символов'; end if;
  if img is not null and img !~* '^https://' then raise exception 'Картинка: ссылка должна начинаться с https://'; end if;
  if coalesce(p_points, 0) not between 0 and 100000 then raise exception 'Очки: от 0 до 100000'; end if;
  insert into ts_gifts (title, description, prize, image, rarity, points, max_claims, expires_at, created_by)
  values (trim(p_title), nullif(left(trim(coalesce(p_description, '')), 500), ''), trim(p_prize), img,
          coalesce(p_rarity, 'common'), coalesce(p_points, 0), p_max_claims, p_expires_at, s.username);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.ts_gift_delete(p_token text, p_id bigint)
returns jsonb language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_need(p_token);
  if not ts_is_admin(s.username) then raise exception 'Удалять призы может только создатель'; end if;
  delete from ts_gifts where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.ts_gift_claim(p_token text, p_gift_id bigint)
returns jsonb language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; g ts_gifts; cnt int;
begin
  s := ts_need(p_token);
  select * into g from ts_gifts where id = p_gift_id for update;
  if g.id is null then raise exception 'Приз не найден'; end if;
  if g.expires_at is not null and g.expires_at < now() then raise exception 'Время приза истекло'; end if;
  select count(*) into cnt from ts_gift_claims where gift_id = g.id;
  if g.max_claims is not null and cnt >= g.max_claims then raise exception 'Все призы уже разобрали'; end if;
  begin
    insert into ts_gift_claims (gift_id, user_id, username, display_name, avatar, points)
    values (g.id, s.user_id, s.username, s.display_name, s.avatar, g.points);
  exception when unique_violation then raise exception 'Вы уже забрали этот приз'; end;
  return jsonb_build_object('ok', true, 'prize', g.prize, 'points', g.points);
end $$;

create or replace function public.ts_leaderboard(p_token text default null, p_limit int default 20)
returns jsonb language plpgsql stable security definer set search_path = public, extensions
as $$
declare s ts_sessions; top jsonb;
begin
  s := ts_session_user(coalesce(p_token, ''));
  select coalesce(jsonb_agg(to_jsonb(r) order by r.rank), '[]'::jsonb) into top from (
    select row_number() over (order by sum(points) desc, max(claimed_at) asc) as rank,
           (array_agg(username order by claimed_at desc))[1] as username,
           (array_agg(display_name order by claimed_at desc))[1] as display_name,
           sum(points)::int as points, count(*)::int as gifts
    from ts_gift_claims group by user_id
    order by sum(points) desc, max(claimed_at) asc limit least(greatest(coalesce(p_limit, 20), 1), 100)) r;
  return top;
end $$;

-- ---------- Plus points ----------
-- Создатель выдаёт plus points пользователю
create or replace function public.ts_admin_grant(p_token text, p_username text, p_amount int)
returns jsonb language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; target ts_accounts;
begin
  s := ts_need(p_token);
  if not ts_is_admin(s.username) then raise exception 'Выдавать plus points может только создатель'; end if;
  if coalesce(p_amount, 0) not between 1 and 100000 then raise exception 'Количество: от 1 до 100000'; end if;
  select * into target from ts_accounts where username_key = lower(trim(coalesce(p_username, '')));
  if target.id is null then raise exception 'Пользователь не найден'; end if;
  insert into ts_wallets (user_id, balance) values (target.id::text, p_amount)
  on conflict (user_id) do update set balance = ts_wallets.balance + excluded.balance;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Группы, приглашения, сообщения ----------
create or replace function public.ts_group_create(p_token text, p_name text)
returns bigint language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; gid bigint;
begin
  s := ts_need(p_token);
  if length(trim(coalesce(p_name, ''))) not between 1 and 60 then raise exception 'Название группы: от 1 до 60 символов'; end if;
  insert into ts_groups (name, owner_id) values (trim(p_name), s.user_id) returning id into gid;
  insert into ts_group_members (group_id, user_id, username, display_name) values (gid, s.user_id, s.username, s.display_name);
  return gid;
end $$;

create or replace function public.ts_groups_list(p_token text)
returns jsonb language plpgsql stable security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_need(p_token);
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'owner', g.owner_id = s.user_id,
      'members', (select coalesce(jsonb_agg(jsonb_build_object('user_id', m.user_id, 'username', m.username,
                   'display_name', m.display_name) order by m.username), '[]'::jsonb)
                  from ts_group_members m where m.group_id = g.id))
      order by g.created_at desc)
    from ts_groups g
    where exists (select 1 from ts_group_members mm where mm.group_id = g.id and mm.user_id = s.user_id)), '[]'::jsonb);
end $$;

create or replace function public.ts_group_invite(p_token text, p_group_id bigint, p_username text)
returns jsonb language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; target ts_accounts;
begin
  s := ts_need(p_token);
  if not exists (select 1 from ts_groups where id = p_group_id and owner_id = s.user_id) then
    raise exception 'Приглашать может только создатель группы';
  end if;
  select * into target from ts_accounts where username_key = lower(trim(coalesce(p_username, '')));
  if target.id is null then raise exception 'Пользователь не найден'; end if;
  if target.id::text = s.user_id then raise exception 'Нельзя пригласить себя'; end if;
  if exists (select 1 from ts_group_members where group_id = p_group_id and user_id = target.id::text) then
    raise exception 'Уже в группе';
  end if;
  if exists (select 1 from ts_invites where group_id = p_group_id and to_id = target.id::text and status = 'pending') then
    raise exception 'Приглашение уже отправлено';
  end if;
  insert into ts_invites (group_id, from_id, to_id, to_username) values (p_group_id, s.user_id, target.id::text, target.username)
  on conflict (group_id, to_id) do update set status = 'pending', from_id = excluded.from_id, created_at = now();
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.ts_invites_list(p_token text)
returns jsonb language plpgsql stable security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_need(p_token);
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', i.id, 'group_name', g.name,
             'from', coalesce(fm.display_name, fm.username)) order by i.created_at desc)
    from ts_invites i
    join ts_groups g on g.id = i.group_id
    join ts_group_members fm on fm.group_id = g.id and fm.user_id = i.from_id
    where i.to_id = s.user_id and i.status = 'pending'), '[]'::jsonb);
end $$;

create or replace function public.ts_invite_respond(p_token text, p_invite_id bigint, p_accept boolean)
returns jsonb language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; inv ts_invites;
begin
  s := ts_need(p_token);
  select * into inv from ts_invites where id = p_invite_id and to_id = s.user_id and status = 'pending' for update;
  if inv.id is null then raise exception 'Приглашение не найдено'; end if;
  if p_accept then
    insert into ts_group_members (group_id, user_id, username, display_name)
    values (inv.group_id, s.user_id, s.username, s.display_name) on conflict do nothing;
    update ts_invites set status = 'accepted' where id = inv.id;
  else
    update ts_invites set status = 'declined' where id = inv.id;
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- Контакты: все, кто вместе со мной состоит хотя бы в одной группе
create or replace function public.ts_contacts(p_token text)
returns jsonb language plpgsql stable security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_need(p_token);
  return coalesce((
    select jsonb_agg(to_jsonb(c) order by c.username) from (
      select distinct on (m.user_id) m.user_id, m.username, m.display_name
      from ts_group_members m
      where m.user_id <> s.user_id
        and m.group_id in (select group_id from ts_group_members where user_id = s.user_id)
      order by m.user_id, m.username) c), '[]'::jsonb);
end $$;

create or replace function public.ts_dm_list(p_token text, p_peer text)
returns jsonb language plpgsql stable security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_need(p_token);
  if not exists (select 1 from ts_group_members x join ts_group_members y on y.group_id = x.group_id
                 where x.user_id = s.user_id and y.user_id = p_peer) then
    raise exception 'Писать можно только тем, с кем вы в одной группе';
  end if;
  return coalesce((select jsonb_agg(to_jsonb(d) order by d.created_at) from (
    select id, from_id, text, created_at from ts_dm
    where (from_id = s.user_id and to_id = p_peer) or (from_id = p_peer and to_id = s.user_id)
    order by created_at desc limit 100) d), '[]'::jsonb);
end $$;

create or replace function public.ts_dm_send(p_token text, p_peer text, p_text text)
returns jsonb language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; clean text := trim(coalesce(p_text, ''));
begin
  s := ts_need(p_token);
  if length(clean) not between 1 and 2000 then raise exception 'Сообщение: от 1 до 2000 символов'; end if;
  if not exists (select 1 from ts_group_members x join ts_group_members y on y.group_id = x.group_id
                 where x.user_id = s.user_id and y.user_id = p_peer) then
    raise exception 'Писать можно только тем, с кем вы в одной группе';
  end if;
  insert into ts_dm (from_id, to_id, text) values (s.user_id, p_peer, clean);
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Игры ----------
create or replace function public.ts_game_add(p_token text, p_title text, p_description text, p_cover text,
  p_url text, p_html text, p_price int, p_ad_title text, p_ad_text text, p_ad_url text)
returns bigint language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; gid bigint; u text := nullif(trim(coalesce(p_url, '')), ''); h text := nullif(p_html, '');
        cov text := nullif(trim(coalesce(p_cover, '')), ''); au text := nullif(trim(coalesce(p_ad_url, '')), '');
begin
  s := ts_need(p_token);
  if length(trim(coalesce(p_title, ''))) not between 1 and 80 then raise exception 'Название: от 1 до 80 символов'; end if;
  if u is null and h is null then raise exception 'Укажите ссылку на игру или загрузите HTML-файл'; end if;
  if u is not null and u !~* '^https://' then raise exception 'Ссылка на игру должна начинаться с https://'; end if;
  if cov is not null and cov !~* '^https://' then raise exception 'Обложка: ссылка должна начинаться с https://'; end if;
  if au is not null and au !~* '^https://' then raise exception 'Ссылка рекламы должна начинаться с https://'; end if;
  if coalesce(p_price, 0) not between 0 and 100000 then raise exception 'Цена: от 0 до 100000 plus points'; end if;
  insert into ts_games (owner_id, owner_name, title, description, cover, url, html, price,
                        ad_title, ad_text, ad_url)
  values (s.user_id, coalesce(s.display_name, s.username), trim(p_title),
          nullif(left(trim(coalesce(p_description, '')), 500), ''), cov, u, h, coalesce(p_price, 0),
          nullif(left(trim(coalesce(p_ad_title, '')), 80), ''), nullif(left(trim(coalesce(p_ad_text, '')), 200), ''), au)
  returning id into gid;
  return gid;
end $$;

-- Список игр. Ссылки и HTML не отдаются: только метаданные и право доступа
create or replace function public.ts_games_list(p_token text default null)
returns jsonb language plpgsql stable security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_session_user(coalesce(p_token, ''));
  return coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at desc) from (
    select g.id, g.title, g.description, g.cover, g.price, g.owner_name, g.ad_title, g.ad_text, g.ad_url, g.created_at,
           (s.user_id is not null and g.owner_id = s.user_id) as mine,
           (s.user_id is not null and (g.owner_id = s.user_id or g.price = 0
              or exists (select 1 from ts_game_access a where a.game_id = g.id and a.user_id = s.user_id))) as access
    from ts_games g order by g.created_at desc limit 200) x), '[]'::jsonb);
end $$;

-- Открыть игру: ссылка или HTML отдаётся только тем, у кого есть доступ
create or replace function public.ts_game_get(p_token text, p_id bigint)
returns jsonb language plpgsql stable security definer set search_path = public, extensions
as $$
declare s ts_sessions; gm ts_games;
begin
  s := ts_need(p_token);
  select * into gm from ts_games where id = p_id;
  if gm.id is null then raise exception 'Игра не найдена'; end if;
  if not (gm.owner_id = s.user_id or gm.price = 0
          or exists (select 1 from ts_game_access where game_id = gm.id and user_id = s.user_id)) then
    raise exception 'Игра платная: сначала оплатите доступ';
  end if;
  return jsonb_build_object('id', gm.id, 'title', gm.title, 'url', gm.url, 'html', gm.html,
    'ad_title', gm.ad_title, 'ad_text', gm.ad_text, 'ad_url', gm.ad_url);
end $$;

-- Покупка доступа за plus points: деньги уходят автору
create or replace function public.ts_game_buy(p_token text, p_id bigint)
returns jsonb language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; gm ts_games; bal int;
begin
  s := ts_need(p_token);
  select * into gm from ts_games where id = p_id;
  if gm.id is null then raise exception 'Игра не найдена'; end if;
  if gm.owner_id = s.user_id or gm.price = 0 then return jsonb_build_object('ok', true); end if;
  if exists (select 1 from ts_game_access where game_id = gm.id and user_id = s.user_id) then
    return jsonb_build_object('ok', true);
  end if;
  select balance into bal from ts_wallets where user_id = s.user_id for update;
  if coalesce(bal, 0) < gm.price then
    raise exception 'Не хватает plus points: нужно %, у вас %', gm.price, coalesce(bal, 0);
  end if;
  update ts_wallets set balance = balance - gm.price where user_id = s.user_id;
  insert into ts_wallets (user_id, balance) values (gm.owner_id, gm.price)
  on conflict (user_id) do update set balance = ts_wallets.balance + excluded.balance;
  insert into ts_game_access (game_id, user_id) values (gm.id, s.user_id) on conflict do nothing;
  return jsonb_build_object('ok', true);
end $$;

-- Клиент присылает сигнал раз в минуту. Сервер засчитывает не больше 70 секунд за сигнал,
-- поэтому подделать время, запуская сигналы чаще, нельзя. Каждые N минут автор получает очки.
create or replace function public.ts_game_heartbeat(p_token text, p_id bigint)
returns jsonb language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; gm ts_games; pl ts_play; add int; secs int; units int; earn int;
        per_min int; per_point int;
begin
  s := ts_need(p_token);
  select * into gm from ts_games where id = p_id;
  if gm.id is null then raise exception 'Игра не найдена'; end if;
  if not (gm.owner_id = s.user_id or gm.price = 0
          or exists (select 1 from ts_game_access where game_id = gm.id and user_id = s.user_id)) then
    raise exception 'Нет доступа к игре';
  end if;
  if gm.owner_id = s.user_id then return jsonb_build_object('ok', true, 'earned', 0); end if;

  insert into ts_play (game_id, user_id, last_at) values (gm.id, s.user_id, now()) on conflict do nothing;
  select * into pl from ts_play where game_id = gm.id and user_id = s.user_id for update;
  add := case when pl.last_at is null then 0
              else least(greatest(floor(extract(epoch from (now() - pl.last_at)))::int, 0), 70) end;
  secs := pl.seconds + add;
  select value::int into per_min from ts_config where key = 'play_minutes_per_point';
  select value::int into per_point from ts_config where key = 'points_per_play';
  units := floor(secs / (per_min * 60.0));
  earn := greatest(units - pl.credited, 0) * per_point;
  update ts_play set seconds = secs, credited = greatest(units, credited), last_at = now()
  where game_id = gm.id and user_id = s.user_id;
  if earn > 0 then
    insert into ts_wallets (user_id, balance) values (gm.owner_id, earn)
    on conflict (user_id) do update set balance = ts_wallets.balance + excluded.balance;
  end if;
  return jsonb_build_object('ok', true, 'earned', earn);
end $$;

create or replace function public.ts_game_delete(p_token text, p_id bigint)
returns jsonb language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; owner text;
begin
  s := ts_need(p_token);
  select owner_id into owner from ts_games where id = p_id;
  if owner is null then raise exception 'Игра не найдена'; end if;
  if owner <> s.user_id and not ts_is_admin(s.username) then raise exception 'Удалить может только автор или создатель'; end if;
  delete from ts_games where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Права: сайт вызывает функции с публичным ключом ----------
revoke all on function public.ts_session_user(text), public.ts_need(text), public.ts_is_admin(text)
  from public, anon, authenticated;

do $$ declare f text; begin
  foreach f in array array[
    'ts_register(text,text,text)','ts_login(text,text)','ts_me(text)','ts_logout(text)',
    'ts_news_list()','ts_news_add(text,text,text)','ts_posts_list()','ts_post_add(text,text)',
    'ts_claim_moves(text)','ts_moves_status(text)',
    'ts_gifts_list(text)','ts_gift_add(text,text,text,text,text,text,int,int,timestamptz)',
    'ts_gift_delete(text,bigint)','ts_gift_claim(text,bigint)','ts_leaderboard(text,int)',
    'ts_admin_grant(text,text,int)',
    'ts_group_create(text,text)','ts_groups_list(text)','ts_group_invite(text,bigint,text)',
    'ts_invites_list(text)','ts_invite_respond(text,bigint,boolean)','ts_contacts(text)',
    'ts_dm_list(text,text)','ts_dm_send(text,text,text)',
    'ts_game_add(text,text,text,text,text,text,int,text,text,text)','ts_games_list(text)',
    'ts_game_get(text,bigint)','ts_game_buy(text,bigint)','ts_game_heartbeat(text,bigint)',
    'ts_game_delete(text,bigint)'] loop
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;

-- ---------- Стартовые данные ----------
insert into ts_news (title, body)
select 'Добро пожаловать', 'Мы запустили TScompany: группы, игры, призы и plus points.'
where not exists (select 1 from ts_news);

insert into ts_gifts (title, description, prize, rarity, points, created_by)
select 'Стартовый приз', 'Добро пожаловать в TScompany! Заберите первый приз.', '+5 ходов', 'common', 10, 'system'
where not exists (select 1 from ts_gifts);

notify pgrst, 'reload schema';
