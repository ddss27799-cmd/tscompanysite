-- ============================================================================
-- ПРОЕКТ ПОДАРКОВ И ЛИДЕРБОРДА  (tknqsggjidearkzjgiuo)
-- Вход идёт через Quik-аккаунт из ОСНОВНОГО проекта: этот проект сам проверяет
-- токен, спрашивая основной проект (функция ts_me). Отдельных паролей здесь нет.
-- Выполните ЦЕЛИКОМ в Supabase → SQL Editor → Run. Файл можно запускать повторно.
-- ============================================================================

create extension if not exists pgcrypto with schema extensions;
create extension if not exists http     with schema extensions;   -- нужно для проверки аккаунта в основном проекте

-- ---------- Настройки ----------
create table if not exists ts_config (
  key   text primary key,
  value text not null
);
insert into ts_config (key, value) values
  ('admin_username', 'timatik'),
  ('main_url', 'https://tdzumkljkyihugzidiui.supabase.co'),
  ('main_key', 'sb_publishable_mRU8lKiQKtC_kGrSO-ILqw_u70pKHo4')
on conflict (key) do update set value = excluded.value
  where ts_config.key in ('main_url', 'main_key');   -- админа не перезаписываем

-- ---------- Таблицы ----------
create table if not exists ts_auth_cache (
  token_hash   text primary key,
  user_id      text not null,
  username     text not null,
  display_name text,
  avatar       text,
  checked_at   timestamptz not null default now()
);

create table if not exists ts_gifts (
  id          bigint generated always as identity primary key,
  title       text not null check (char_length(title) between 1 and 80),
  description text check (char_length(description) <= 500),
  prize       text not null check (char_length(prize) between 1 and 80),
  image       text check (char_length(image) <= 500),
  rarity      text not null default 'common' check (rarity in ('common','rare','epic','legendary')),
  points      int  not null default 10 check (points between 0 and 100000),
  max_claims  int  check (max_claims is null or max_claims >= 1),
  expires_at  timestamptz,
  created_by  text,
  created_at  timestamptz not null default now()
);

create table if not exists ts_gift_claims (
  gift_id      bigint not null references ts_gifts(id) on delete cascade,
  user_id      text   not null,
  username     text   not null,
  display_name text,
  avatar       text,
  points       int    not null default 0,
  claimed_at   timestamptz not null default now(),
  primary key (gift_id, user_id)
);
create index if not exists ts_gift_claims_user_idx on ts_gift_claims (user_id);

alter table ts_config      enable row level security;
alter table ts_auth_cache  enable row level security;
alter table ts_gifts       enable row level security;
alter table ts_gift_claims enable row level security;

-- ---------- Проверка Quik-аккаунта (внутренняя, наружу не отдаётся) ----------
create or replace function public.ts_auth(p_token text)
returns jsonb
language plpgsql security definer set search_path = public, extensions
as $$
declare
  th text; c ts_auth_cache; r extensions.http_response; u jsonb; murl text; mkey text;
begin
  if p_token is null or p_token !~ '^[0-9a-f]{64}$' then
    raise exception 'Нужен вход';
  end if;
  th := encode(digest(p_token, 'sha256'), 'hex');

  -- свежая проверка (до 5 минут) берётся из кэша, чтобы не дёргать основной проект каждый раз
  select * into c from ts_auth_cache where token_hash = th and checked_at > now() - interval '5 minutes';
  if c.token_hash is not null then
    return jsonb_build_object('user_id', c.user_id, 'username', c.username,
                              'display_name', c.display_name, 'avatar', c.avatar);
  end if;

  select value into murl from ts_config where key = 'main_url';
  select value into mkey from ts_config where key = 'main_key';

  perform extensions.http_set_curlopt('CURLOPT_TIMEOUT', '8');
  r := extensions.http((
    'POST',
    murl || '/rest/v1/rpc/ts_me',
    array[extensions.http_header('apikey', mkey)],
    'application/json',
    jsonb_build_object('p_token', p_token)::text
  )::extensions.http_request);

  if r.status <> 200 then
    raise exception 'Сервер аккаунтов недоступен, попробуйте позже';
  end if;

  u := (r.content::jsonb) -> 'user';
  if u is null or jsonb_typeof(u) = 'null' then
    delete from ts_auth_cache where token_hash = th;
    raise exception 'Сессия истекла, войдите снова';
  end if;

  insert into ts_auth_cache (token_hash, user_id, username, display_name, avatar, checked_at)
  values (th, u->>'user_id', u->>'username', u->>'display_name', u->>'avatar', now())
  on conflict (token_hash) do update
    set user_id = excluded.user_id, username = excluded.username,
        display_name = excluded.display_name, avatar = excluded.avatar, checked_at = now();
  delete from ts_auth_cache where checked_at < now() - interval '2 days';

  return u;
end $$;
revoke all on function public.ts_auth(text) from public, anon, authenticated;

create or replace function public.ts_is_admin(u jsonb)
returns boolean
language sql stable security definer set search_path = public
as $$
  select lower(u->>'username') = lower((select value from ts_config where key = 'admin_username'));
$$;
revoke all on function public.ts_is_admin(jsonb) from public, anon, authenticated;

-- ---------- Список подарков ----------
create or replace function public.ts_gifts_list(p_token text default null)
returns jsonb
language plpgsql security definer set search_path = public, extensions
as $$
declare u jsonb; uid text;
begin
  if p_token is not null and p_token <> '' then
    begin u := ts_auth(p_token); uid := u->>'user_id';
    exception when others then uid := null; end;
  end if;

  return coalesce((
    select jsonb_agg(to_jsonb(x) order by x.created_at desc)
    from (
      select g.id, g.title, g.description, g.prize, g.image, g.rarity, g.points, g.max_claims,
             g.expires_at, g.created_at,
             (select count(*) from ts_gift_claims c where c.gift_id = g.id)::int as claimed_count,
             (uid is not null and exists (select 1 from ts_gift_claims c where c.gift_id = g.id and c.user_id = uid)) as claimed,
             (g.expires_at is not null and g.expires_at < now()) as expired
      from ts_gifts g
      order by g.created_at desc
      limit 100
    ) x
  ), '[]'::jsonb);
end $$;

-- ---------- Создатель выкладывает подарок ----------
create or replace function public.ts_gift_add(
  p_token text, p_title text, p_description text, p_prize text,
  p_image text default null, p_rarity text default 'common',
  p_points int default 10, p_max_claims int default null, p_expires_at timestamptz default null)
returns jsonb
language plpgsql security definer set search_path = public, extensions
as $$
declare u jsonb; new_id bigint; img text := nullif(trim(coalesce(p_image, '')), '');
begin
  u := ts_auth(p_token);
  if not ts_is_admin(u) then raise exception 'Выкладывать подарки может только создатель'; end if;
  if length(trim(coalesce(p_title, ''))) not between 1 and 80 then raise exception 'Название: от 1 до 80 символов'; end if;
  if length(trim(coalesce(p_prize, ''))) not between 1 and 80 then raise exception 'Приз: от 1 до 80 символов'; end if;
  if img is not null and img !~* '^https://' then raise exception 'Ссылка на картинку должна начинаться с https://'; end if;
  if coalesce(p_rarity, 'common') not in ('common','rare','epic','legendary') then raise exception 'Неверная редкость'; end if;
  if coalesce(p_points, 0) < 0 or coalesce(p_points, 0) > 100000 then raise exception 'Очки: от 0 до 100000'; end if;
  if p_max_claims is not null and p_max_claims < 1 then raise exception 'Лимит должен быть не меньше 1'; end if;

  insert into ts_gifts (title, description, prize, image, rarity, points, max_claims, expires_at, created_by)
  values (trim(p_title), nullif(left(trim(coalesce(p_description, '')), 500), ''), trim(p_prize), img,
          coalesce(p_rarity, 'common'), coalesce(p_points, 0), p_max_claims, p_expires_at, u->>'username')
  returning id into new_id;

  return jsonb_build_object('ok', true, 'id', new_id);
end $$;

create or replace function public.ts_gift_delete(p_token text, p_id bigint)
returns jsonb
language plpgsql security definer set search_path = public, extensions
as $$
declare u jsonb;
begin
  u := ts_auth(p_token);
  if not ts_is_admin(u) then raise exception 'Удалять подарки может только создатель'; end if;
  delete from ts_gifts where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Забрать подарок ----------
create or replace function public.ts_gift_claim(p_token text, p_gift_id bigint)
returns jsonb
language plpgsql security definer set search_path = public, extensions
as $$
declare u jsonb; g ts_gifts; cnt int;
begin
  u := ts_auth(p_token);
  select * into g from ts_gifts where id = p_gift_id for update;
  if g.id is null then raise exception 'Подарок не найден'; end if;
  if g.expires_at is not null and g.expires_at < now() then raise exception 'Время подарка истекло'; end if;
  select count(*) into cnt from ts_gift_claims where gift_id = g.id;
  if g.max_claims is not null and cnt >= g.max_claims then raise exception 'Все подарки уже разобрали'; end if;

  begin
    insert into ts_gift_claims (gift_id, user_id, username, display_name, avatar, points)
    values (g.id, u->>'user_id', u->>'username', u->>'display_name', u->>'avatar', g.points);
  exception when unique_violation then
    raise exception 'Вы уже забрали этот подарок';
  end;

  return jsonb_build_object('ok', true, 'prize', g.prize, 'points', g.points);
end $$;

-- ---------- Лидерборд ----------
create or replace function public.ts_leaderboard(p_token text default null, p_limit int default 50)
returns jsonb
language plpgsql security definer set search_path = public, extensions
as $$
declare u jsonb; uid text; top jsonb; me jsonb; lim int := least(greatest(coalesce(p_limit, 50), 1), 100);
begin
  if p_token is not null and p_token <> '' then
    begin u := ts_auth(p_token); uid := u->>'user_id';
    exception when others then uid := null; end;
  end if;

  with agg as (
    select user_id,
           (array_agg(username     order by claimed_at desc))[1] as username,
           (array_agg(display_name order by claimed_at desc))[1] as display_name,
           (array_agg(avatar       order by claimed_at desc))[1] as avatar,
           sum(points)::int as points, count(*)::int as gifts, max(claimed_at) as last_at
    from ts_gift_claims group by user_id
  ), ranked as (
    select *, row_number() over (order by points desc, last_at asc) as rank from agg
  )
  select
    coalesce((select jsonb_agg(jsonb_build_object('rank', r.rank, 'user_id', r.user_id, 'username', r.username,
              'display_name', r.display_name, 'avatar', r.avatar, 'points', r.points, 'gifts', r.gifts)
              order by r.rank) from ranked r where r.rank <= lim), '[]'::jsonb),
    (select jsonb_build_object('rank', r.rank, 'points', r.points, 'gifts', r.gifts) from ranked r where r.user_id = uid)
  into top, me;

  return jsonb_build_object('top', top, 'me', me,
    'players', (select count(distinct user_id) from ts_gift_claims));
end $$;

-- ---------- Права ----------
grant execute on function public.ts_gifts_list(text)                                                  to anon, authenticated;
grant execute on function public.ts_gift_add(text, text, text, text, text, text, int, int, timestamptz) to anon, authenticated;
grant execute on function public.ts_gift_delete(text, bigint)                                         to anon, authenticated;
grant execute on function public.ts_gift_claim(text, bigint)                                          to anon, authenticated;
grant execute on function public.ts_leaderboard(text, int)                                            to anon, authenticated;

-- ---------- Стартовый подарок, чтобы страница не была пустой ----------
insert into ts_gifts (title, description, prize, rarity, points, created_by)
select 'Стартовый подарок', 'Добро пожаловать в TScompany! Заберите первый приз и попадите в лидерборд.', '+5 ходов', 'common', 10, 'system'
where not exists (select 1 from ts_gifts);

-- Обновить кэш API
notify pgrst, 'reload schema';
