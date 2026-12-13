-- ============================================================================
-- TScompany: роли создателя, роллы и выдача (plus points, роллы, призы).
-- Запускать ПОСЛЕ supabase.sql (базовые таблицы ts_accounts, ts_sessions,
-- ts_config, ts_wallets, ts_gifts, ts_gift_claims уже есть). Повторный запуск безопасен.
-- Затем создайте аккаунт создателя командой из конца файла.
-- ============================================================================

-- ---------- Таблицы ----------
create table if not exists ts_roles (
  user_id    text not null,                       -- = ts_accounts.id::text
  role       text not null check (role in ('creator')),
  granted_at timestamptz not null default now(),
  primary key (user_id, role)
);
create table if not exists ts_rolls (
  user_id text primary key,
  rolls   int not null default 0 check (rolls >= 0)
);
create table if not exists ts_issues (            -- журнал всех выдач
  id        bigint generated always as identity primary key,
  actor_id  text not null,                         -- кто выдал (создатель)
  target_id text not null,                         -- кому
  kind      text not null check (kind in ('plus','rolls','prize')),
  amount    int not null default 1,
  gift_id   bigint,
  note      text check (char_length(note) <= 200),
  created_at timestamptz not null default now()
);
alter table ts_roles  enable row level security;
alter table ts_rolls  enable row level security;
alter table ts_issues enable row level security;

-- ---------- Создатель: админ из настроек ИЛИ аккаунт с ролью creator ----------
create or replace function public.ts_is_admin(p_username text)
returns boolean language sql stable security definer set search_path = public
as $$
  select lower(coalesce(p_username, '')) = lower((select value from ts_config where key = 'admin_username'))
      or exists (select 1 from ts_roles r join ts_accounts a on a.id::text = r.user_id
                 where r.role = 'creator' and a.username_key = lower(coalesce(p_username, '')));
$$;

-- Создание или обновление аккаунта создателя. Вызывается только из SQL Editor (не из сайта).
create or replace function public.ts_bootstrap_creator(p_username text, p_password text)
returns text language plpgsql security definer set search_path = public, extensions
as $$
declare acc ts_accounts; uname text := trim(coalesce(p_username, ''));
begin
  if uname !~ '^[A-Za-z0-9_]{3,20}$' then raise exception 'Логин: от 3 до 20 символов, латиница, цифры и _'; end if;
  if length(coalesce(p_password, '')) < 6 then raise exception 'Пароль: минимум 6 символов'; end if;
  select * into acc from ts_accounts where username_key = lower(uname);
  if acc.id is null then
    insert into ts_accounts (username, username_key, password_hash)
    values (uname, lower(uname), crypt(p_password, gen_salt('bf'))) returning * into acc;
  else
    update ts_accounts set password_hash = crypt(p_password, gen_salt('bf')) where id = acc.id;
  end if;
  insert into ts_roles (user_id, role) values (acc.id::text, 'creator') on conflict do nothing;
  return acc.username;
end $$;

-- ---------- Выдача: создатель выдаёт plus points, роллы или приз ----------
create or replace function public.ts_creator_issue(p_token text, p_username text, p_kind text,
  p_amount int default 1, p_gift_id bigint default null, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; tgt ts_accounts; g ts_gifts; amt int := coalesce(p_amount, 1);
begin
  s := ts_need(p_token);
  if not ts_is_admin(s.username) then raise exception 'Выдавать может только создатель'; end if;
  select * into tgt from ts_accounts where username_key = lower(trim(coalesce(p_username, '')));
  if tgt.id is null then raise exception 'Пользователь не найден'; end if;

  if p_kind = 'plus' then
    if amt not between 1 and 100000 then raise exception 'Plus points: от 1 до 100000'; end if;
    insert into ts_wallets (user_id, balance) values (tgt.id::text, amt)
    on conflict (user_id) do update set balance = ts_wallets.balance + excluded.balance;

  elsif p_kind = 'rolls' then
    if amt not between 1 and 500 then raise exception 'Роллы: от 1 до 500'; end if;
    insert into ts_rolls (user_id, rolls) values (tgt.id::text, amt)
    on conflict (user_id) do update set rolls = ts_rolls.rolls + excluded.rolls;

  elsif p_kind = 'prize' then
    select * into g from ts_gifts where id = p_gift_id;
    if g.id is null then raise exception 'Карточка приза не найдена'; end if;
    if exists (select 1 from ts_gift_claims where gift_id = g.id and user_id = tgt.id::text) then
      raise exception 'У пользователя уже есть этот приз';
    end if;
    insert into ts_gift_claims (gift_id, user_id, username, display_name, avatar, points)
    values (g.id, tgt.id::text, tgt.username, tgt.display_name, tgt.avatar, g.points);
    amt := 1;

  else
    raise exception 'Неизвестный тип выдачи: %', p_kind;
  end if;

  insert into ts_issues (actor_id, target_id, kind, amount, gift_id, note)
  values (s.user_id, tgt.id::text, p_kind, amt, case when p_kind = 'prize' then p_gift_id end,
          nullif(left(trim(coalesce(p_note, '')), 200), ''));
  return jsonb_build_object('ok', true, 'to', tgt.username, 'kind', p_kind, 'amount', amt);
end $$;

-- Журнал выдач (только создатель)
create or replace function public.ts_issues_list(p_token text, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_need(p_token);
  if not ts_is_admin(s.username) then raise exception 'Журнал доступен только создателю'; end if;
  return coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at desc) from (
    select i.id, i.kind, i.amount, i.gift_id, i.note, i.created_at,
           (select username from ts_accounts where id::text = i.target_id) as to_user
    from ts_issues i order by i.created_at desc limit least(greatest(coalesce(p_limit, 50), 1), 200)) x), '[]'::jsonb);
end $$;

-- Роллы текущего пользователя
create or replace function public.ts_rolls_me(p_token text)
returns int language plpgsql stable security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_session_user(p_token);
  if s.token_hash is null then return 0; end if;
  return coalesce((select rolls from ts_rolls where user_id = s.user_id), 0);
end $$;

-- ---------- Права на вызов с сайта ----------
revoke all on function public.ts_bootstrap_creator(text, text) from public, anon, authenticated;
grant execute on function public.ts_creator_issue(text, text, text, int, bigint, text) to anon, authenticated;
grant execute on function public.ts_issues_list(text, int) to anon, authenticated;
grant execute on function public.ts_rolls_me(text) to anon, authenticated;

notify pgrst, 'reload schema';

-- ============================================================================
-- СОЗДАТЬ АККАУНТ СОЗДАТЕЛЯ (выполнить ОДИН раз в SQL Editor, подставив пароль):
--   select ts_bootstrap_creator('tscompany', 'ВАШ_ПАРОЛЬ');
-- Аккаунт timatik остаётся создателем через ts_config.admin_username.
-- ============================================================================
