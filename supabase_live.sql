-- ============================================================================
-- НОВОГОДНИЙ ЭФИР (проект tknqsggjidearkzjgiuo)
-- Видео (YouTube / VK), музыка (загрузка файлов), опросы.
-- Выполнять в SQL Editor ПОСЛЕ supabase.sql и supabase_grants.sql.
-- Файл можно запускать повторно.
-- ============================================================================

-- ---------- Таблицы ----------

-- Загруженные треки. Файл хранится в base64 (до ~4 МБ на трек).
create table if not exists ts_tracks (
  id         bigint generated always as identity primary key,
  title      text not null check (char_length(title) between 1 and 120),
  mime       text not null,
  data       text not null check (char_length(data) <= 6000000),
  size_bytes int  not null,
  created_at timestamptz not null default now()
);

-- Единственная строка состояния эфира: видео и текущая музыка.
create table if not exists ts_stream (
  id          int primary key default 1 check (id = 1),
  video_kind  text,
  video_src   text,
  video_title text,
  track_id    bigint,
  playing     boolean     not null default false,
  pos         numeric     not null default 0,   -- позиция трека (сек) на момент changed_at
  changed_at  timestamptz not null default now()
);
insert into ts_stream (id) values (1) on conflict (id) do nothing;

create table if not exists ts_polls (
  id         bigint generated always as identity primary key,
  question   text not null check (char_length(question) between 1 and 300),
  closed     boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists ts_poll_options (
  id      bigint generated always as identity primary key,
  poll_id bigint not null references ts_polls(id) on delete cascade,
  label   text   not null check (char_length(label) between 1 and 200),
  pos     int    not null default 0
);

create table if not exists ts_poll_votes (
  poll_id    bigint not null references ts_polls(id) on delete cascade,
  user_id    text   not null,
  option_id  bigint not null references ts_poll_options(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (poll_id, user_id)
);

alter table ts_tracks       enable row level security;
alter table ts_stream       enable row level security;
alter table ts_polls        enable row level security;
alter table ts_poll_options enable row level security;
alter table ts_poll_votes   enable row level security;

-- ---------- Помощник: только создатель ----------
create or replace function public.ts_need_admin(p_token text)
returns ts_sessions language plpgsql stable security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_need(p_token);
  if not ts_is_admin(s.username) then raise exception 'Это может делать только создатель'; end if;
  return s;
end $$;
revoke all on function public.ts_need_admin(text) from public, anon, authenticated;

-- ---------- Состояние эфира (для всех зрителей, опрос раз в несколько секунд) ----------
create or replace function public.ts_stream_get(p_token text)
returns json language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; st ts_stream; ttl text;
begin
  s := ts_need(p_token);
  select * into st from ts_stream where id = 1;
  select t.title into ttl from ts_tracks t where t.id = st.track_id;
  return json_build_object(
    'now', now(),
    'is_admin', ts_is_admin(s.username),
    'video', case when st.video_src is null then null
                  else json_build_object('kind', st.video_kind, 'src', st.video_src, 'title', st.video_title) end,
    'music', case when st.track_id is null then null
                  else json_build_object('track_id', st.track_id, 'title', ttl, 'playing', st.playing,
                                         'pos', st.pos, 'changed_at', st.changed_at) end
  );
end $$;

-- ---------- Видео: только встраиваемые адреса YouTube / VK ----------
create or replace function public.ts_stream_set_video(p_token text, p_kind text, p_src text, p_title text default null)
returns json language plpgsql security definer set search_path = public, extensions
as $$
begin
  perform ts_need_admin(p_token);
  if p_kind is null or p_src is null then
    update ts_stream set video_kind = null, video_src = null, video_title = null where id = 1;
  else
    if p_kind = 'youtube' and p_src like 'https://www.youtube.com/embed/%' then null;
    elsif p_kind = 'vk' and p_src like 'https://vk.com/video_ext.php?%' then null;
    else raise exception 'Неверная ссылка на видео'; end if;
    update ts_stream
       set video_kind = p_kind,
           video_src = left(p_src, 500),
           video_title = left(nullif(trim(coalesce(p_title, '')), ''), 120)
     where id = 1;
  end if;
  return json_build_object('ok', true);
end $$;

-- ---------- Музыка ----------
create or replace function public.ts_tracks_list(p_token text)
returns json language plpgsql security definer set search_path = public, extensions
as $$
declare res json;
begin
  perform ts_need(p_token);
  select coalesce(json_agg(t order by t.created_at desc), '[]'::json) into res from (
    select id, title, size_bytes, created_at from ts_tracks
  ) t;
  return res;
end $$;

create or replace function public.ts_track_add(p_token text, p_title text, p_mime text, p_data text)
returns json language plpgsql security definer set search_path = public, extensions
as $$
declare tid bigint;
begin
  perform ts_need_admin(p_token);
  if length(trim(coalesce(p_title, ''))) not between 1 and 120 then
    raise exception 'Название трека: от 1 до 120 символов';
  end if;
  if coalesce(p_mime, '') not like 'audio/%' then raise exception 'Нужен аудиофайл'; end if;
  if coalesce(length(p_data), 0) = 0 or length(p_data) > 6000000 then
    raise exception 'Файл больше 4 МБ';
  end if;
  insert into ts_tracks (title, mime, data, size_bytes)
  values (trim(p_title), p_mime, p_data, floor(length(p_data) * 0.75)::int)
  returning id into tid;
  return json_build_object('ok', true, 'id', tid);
end $$;

-- Данные трека отдаём только когда он нужен плееру, а не в общем списке.
create or replace function public.ts_track_data(p_token text, p_id bigint)
returns json language plpgsql security definer set search_path = public, extensions
as $$
declare res json;
begin
  perform ts_need(p_token);
  select json_build_object('mime', t.mime, 'data', t.data) into res
    from ts_tracks t where t.id = p_id;
  if res is null then raise exception 'Трек не найден'; end if;
  return res;
end $$;

create or replace function public.ts_track_delete(p_token text, p_id bigint)
returns json language plpgsql security definer set search_path = public, extensions
as $$
begin
  perform ts_need_admin(p_token);
  update ts_stream set track_id = null, playing = false, changed_at = now() where track_id = p_id;
  delete from ts_tracks where id = p_id;
  return json_build_object('ok', true);
end $$;

-- Управление воспроизведением: трек, играет ли, позиция (сек) на момент сейчас.
create or replace function public.ts_music_control(p_token text, p_track_id bigint, p_playing boolean, p_pos numeric)
returns json language plpgsql security definer set search_path = public, extensions
as $$
begin
  perform ts_need_admin(p_token);
  if p_track_id is not null and not exists (select 1 from ts_tracks where id = p_track_id) then
    raise exception 'Трек не найден';
  end if;
  update ts_stream set
    track_id   = p_track_id,
    playing    = (p_track_id is not null and coalesce(p_playing, false)),
    pos        = greatest(coalesce(p_pos, 0), 0),
    changed_at = now()
  where id = 1;
  return json_build_object('ok', true);
end $$;

-- ---------- Опросы ----------
create or replace function public.ts_polls_list(p_token text)
returns json language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions; res json;
begin
  s := ts_need(p_token);
  select coalesce(json_agg(p order by p.created_at desc, p.id desc), '[]'::json) into res from (
    select pl.id, pl.question, pl.closed, pl.created_at,
      (select count(*) from ts_poll_votes v where v.poll_id = pl.id) as total,
      (select v.option_id from ts_poll_votes v
         where v.poll_id = pl.id and v.user_id = s.user_id) as my_option,
      (select coalesce(json_agg(o order by o.pos, o.id), '[]'::json) from (
         select op.id, op.label, op.pos,
                (select count(*) from ts_poll_votes v2 where v2.option_id = op.id) as votes
           from ts_poll_options op
          where op.poll_id = pl.id) o) as options
    from ts_polls pl
    order by pl.created_at desc, pl.id desc
    limit 30
  ) p;
  return res;
end $$;

create or replace function public.ts_poll_create(p_token text, p_question text, p_options text[])
returns json language plpgsql security definer set search_path = public, extensions
as $$
declare pid bigint; i int; opt text;
begin
  perform ts_need_admin(p_token);
  if length(trim(coalesce(p_question, ''))) not between 1 and 300 then
    raise exception 'Вопрос: от 1 до 300 символов';
  end if;
  if coalesce(array_length(p_options, 1), 0) not between 2 and 8 then
    raise exception 'Нужно от 2 до 8 вариантов';
  end if;
  insert into ts_polls (question) values (trim(p_question)) returning id into pid;
  for i in 1 .. array_length(p_options, 1) loop
    opt := trim(coalesce(p_options[i], ''));
    if opt = '' then raise exception 'Есть пустой вариант ответа'; end if;
    insert into ts_poll_options (poll_id, label, pos) values (pid, left(opt, 200), i);
  end loop;
  return json_build_object('ok', true, 'id', pid);
end $$;

-- Голос можно изменить, пока опрос открыт.
create or replace function public.ts_poll_vote(p_token text, p_poll_id bigint, p_option_id bigint)
returns json language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_need(p_token);
  if not exists (select 1 from ts_polls where id = p_poll_id and not closed) then
    raise exception 'Опрос закрыт или не найден';
  end if;
  if not exists (select 1 from ts_poll_options where id = p_option_id and poll_id = p_poll_id) then
    raise exception 'Нет такого варианта';
  end if;
  insert into ts_poll_votes (poll_id, user_id, option_id) values (p_poll_id, s.user_id, p_option_id)
  on conflict (poll_id, user_id) do update set option_id = excluded.option_id, created_at = now();
  return json_build_object('ok', true);
end $$;

create or replace function public.ts_poll_manage(p_token text, p_poll_id bigint, p_action text)
returns json language plpgsql security definer set search_path = public, extensions
as $$
begin
  perform ts_need_admin(p_token);
  if p_action = 'close' then update ts_polls set closed = true where id = p_poll_id;
  elsif p_action = 'open' then update ts_polls set closed = false where id = p_poll_id;
  elsif p_action = 'delete' then delete from ts_polls where id = p_poll_id;
  else raise exception 'Неизвестное действие'; end if;
  return json_build_object('ok', true);
end $$;

-- ---------- Права: сайт вызывает функции с публичным ключом ----------
do $$ declare f text; begin
  foreach f in array array[
    'ts_stream_get(text)',
    'ts_stream_set_video(text,text,text,text)',
    'ts_music_control(text,bigint,boolean,numeric)',
    'ts_tracks_list(text)',
    'ts_track_add(text,text,text,text)',
    'ts_track_data(text,bigint)',
    'ts_track_delete(text,bigint)',
    'ts_polls_list(text)',
    'ts_poll_create(text,text,text[])',
    'ts_poll_vote(text,bigint,bigint)',
    'ts_poll_manage(text,bigint,text)'
  ] loop
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
