-- ============================================================================
-- Quik · v39 · бот «TScompany» (галочка, права, личные каналы, приём сигналов)
-- Выполнять в SQL Editor ПРОЕКТА QUIK ЦЕЛИКОМ. Повторный запуск безопасен.
-- Нужны существующие таблицы: profiles, spaces, space_members, space_messages,
-- app_roles, role_perms, user_app_roles, ny_bonus, audit_log.
-- ============================================================================

-- ---------- 1. Галочка верификации ----------
alter table profiles add column if not exists is_verified boolean not null default false;

-- ---------- 2. Аккаунт бота. Пароля нет: войти как бот нельзя ----------
do $$
declare bid uuid := '00000000-0000-4000-8000-7473636f6d70';
begin
  insert into auth.users (id, aud, role, email, encrypted_password, email_confirmed_at,
                          created_at, updated_at, raw_user_meta_data)
  values (bid, 'authenticated', 'authenticated', 'bot-tscompany@quik.invalid', '', now(),
          now(), now(), jsonb_build_object('username', 'tscompany'))
  on conflict (id) do nothing;

  insert into profiles (id, username, display_name, is_verified)
  values (bid, 'tscompany', 'TScompany', true)
  on conflict (id) do update set username = 'tscompany', display_name = 'TScompany', is_verified = true;
end $$;

-- ---------- 3. Права бота: все разрешения, как у создателя ----------
insert into app_roles (key, title, emoji, color)
values ('tscompany_bot', 'Бот TScompany', '🤖', '#3ddc97')
on conflict (key) do nothing;

insert into role_perms (role_key, perm, allowed)
select 'tscompany_bot', p, true
from unnest(array['panel','users.ban','users.roles','gifts.send','nft.manage',
                  'leaderboard.manage','rolls.grant','theme.set']) as p
on conflict (role_key, perm) do update set allowed = true;

insert into user_app_roles (user_id, role_key)
values ('00000000-0000-4000-8000-7473636f6d70', 'tscompany_bot')
on conflict do nothing;

-- ---------- 4. Личный канал на каждого пользователя (вместо ЛС) ----------
-- Канал = группа (spaces) из двух участников: бот и пользователь.
create table if not exists bot_channels (
  user_id    uuid primary key references profiles(id) on delete cascade,
  space_id   uuid not null references spaces(id) on delete cascade,
  created_at timestamptz not null default now()
);

create or replace function bot_ensure_channel(p_user uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare bid uuid := '00000000-0000-4000-8000-7473636f6d70'; sid uuid;
begin
  select space_id into sid from bot_channels where user_id = p_user;
  if sid is not null then return sid; end if;
  insert into spaces (slug, name, owner_id, created_by)
  values ('ts-' || substr(replace(p_user::text, '-', ''), 1, 12), 'TScompany', bid, bid)
  returning id into sid;
  insert into space_members (space_id, user_id, role)
  values (sid, bid, 'owner'), (sid, p_user, 'member')
  on conflict do nothing;
  insert into bot_channels (user_id, space_id) values (p_user, sid) on conflict do nothing;
  return sid;
end $$;

create or replace function bot_on_new_profile() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.id <> '00000000-0000-4000-8000-7473636f6d70' then
    perform bot_ensure_channel(new.id);
  end if;
  return new;
end $$;

drop trigger if exists bot_on_new_profile on profiles;
create trigger bot_on_new_profile after insert on profiles
for each row execute function bot_on_new_profile();

-- Пользователи, которые уже есть: канал для каждого
do $$
declare r record;
begin
  for r in select id from profiles where id <> '00000000-0000-4000-8000-7473636f6d70' loop
    perform bot_ensure_channel(r.id);
  end loop;
end $$;

-- ---------- 5. Секрет моста и приём сигналов из TScompany ----------
create table if not exists bot_secrets (
  id          int primary key default 1 check (id = 1),
  secret_hash text not null
);
create table if not exists bot_signal_log (
  signal_id  text primary key,
  created_at timestamptz not null default now()
);
alter table bot_channels   enable row level security;
alter table bot_secrets    enable row level security;
alter table bot_signal_log enable row level security;

-- Задать секрет один раз в SQL Editor: select bot_set_secret('ваш_секрет');
create or replace function bot_set_secret(p_secret text) returns void
language sql security definer set search_path = public, extensions as $$
  insert into bot_secrets (id, secret_hash) values (1, encode(digest(p_secret, 'sha256'), 'hex'))
  on conflict (id) do update set secret_hash = excluded.secret_hash;
$$;

-- Доставка сигнала из TScompany. Вызывается сервером TScompany с секретом.
-- kind: 'message' — только текст от бота; 'rolls' — роллы + текст.
create or replace function bot_deliver(p_secret text, p_signal_id text, p_username text,
  p_kind text, p_amount int, p_text text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare uid uuid; sid uuid; bid uuid := '00000000-0000-4000-8000-7473636f6d70';
begin
  if not exists (select 1 from bot_secrets where secret_hash = encode(digest(coalesce(p_secret, ''), 'sha256'), 'hex')) then
    raise exception 'Нет доступа';
  end if;
  if exists (select 1 from bot_signal_log where signal_id = p_signal_id) then
    return jsonb_build_object('ok', true, 'duplicate', true);
  end if;
  select id into uid from profiles where lower(username) = lower(trim(coalesce(p_username, '')));
  if uid is null then raise exception 'Пользователь не найден'; end if;
  if p_kind = 'rolls' then
    if coalesce(p_amount, 0) not between 1 and 500 then raise exception 'Роллов от 1 до 500'; end if;
    insert into ny_bonus (user_id, rolls) values (uid, p_amount)
    on conflict (user_id) do update set rolls = ny_bonus.rolls + excluded.rolls;
    insert into audit_log (actor_id, target_id, action, value) values (bid, uid, 'rolls', '+' || p_amount);
  elsif p_kind <> 'message' then
    raise exception 'Неизвестный тип: %', p_kind;
  end if;
  sid := bot_ensure_channel(uid);
  insert into space_messages (space_id, sender_id, body)
  values (sid, bid, left(trim(coalesce(p_text, '')), 2000));
  insert into bot_signal_log (signal_id) values (p_signal_id);
  return jsonb_build_object('ok', true);
end $$;

-- ---------- 6. Права вызова ----------
revoke all on function bot_ensure_channel(uuid), bot_on_new_profile(), bot_set_secret(text) from public, anon, authenticated;
grant execute on function bot_deliver(text, text, text, text, int, text) to anon, authenticated;

notify pgrst, 'reload schema';
