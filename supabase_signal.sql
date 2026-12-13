-- ============================================================================
-- TScompany · сигналы для бота «tscompany» в Quik.
-- Запускать в SQL Editor ПРОЕКТА TSCOMPANY, ПОСЛЕ supabase.sql и supabase_grants.sql.
-- Нужно расширение http (оно уже есть в этом проекте). Повторный запуск безопасен.
--
-- Схема: создатель выдаёт -> сигнал в очереди (ts_signals) -> при открытии сайта
-- ts_signals_flush отправляет их боту в Quik через bot_deliver.
-- plus points зачисляются через 1 час (pending), чтобы проверить на накрутку.
-- ============================================================================

-- ---------- Настройки моста ----------
insert into ts_config (key, value) values
  ('quik_url', 'https://tdzumkljkyihugzidiui.supabase.co'),
  ('quik_key', 'sb_publishable_mRU8lKiQKtC_kGrSO-ILqw_u70pKHo4'),
  ('quik_secret', '')                       -- задаётся командой ts_set_quik_secret
on conflict (key) do nothing;

-- ---------- Очередь сигналов ----------
create table if not exists ts_signals (
  id              bigint generated always as identity primary key,
  kind            text not null check (kind in ('notice','plus','rolls')),
  target_id       text not null,                      -- ts_accounts.id
  target_username text not null,
  amount          int,
  text            text not null check (char_length(text) between 1 and 1000),
  created_at      timestamptz not null default now(),
  due_at          timestamptz not null,               -- когда отправить
  status          text not null default 'pending' check (status in ('pending','sent','cancelled','failed')),
  attempts        int not null default 0,
  last_error      text
);
create index if not exists ts_signals_due on ts_signals (status, due_at);
alter table ts_signals enable row level security;

-- Секрет моста: задаётся один раз в SQL Editor, он же задан в Quik (bot_set_secret)
create or replace function public.ts_set_quik_secret(p_secret text)
returns void language sql security definer set search_path = public as $$
  update ts_config set value = p_secret where key = 'quik_secret';
$$;

-- Внутренняя постановка в очередь
create or replace function public.ts_signal_enqueue(p_kind text, p_target_id text, p_username text,
  p_amount int, p_text text, p_due timestamptz)
returns void language sql security definer set search_path = public as $$
  insert into ts_signals (kind, target_id, target_username, amount, text, due_at)
  values (p_kind, p_target_id, p_username, p_amount, p_text, p_due);
$$;

-- ---------- Выдача создателя (заменяет версию из supabase_grants.sql) ----------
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
    perform ts_signal_enqueue('notice', tgt.id::text, tgt.username, amt,
      'Вы получили ' || amt || ' plus points — они в статусе pending. Зачисление примерно через 1 час: так мы проверяем, что это не накрутка.',
      now());
    perform ts_signal_enqueue('plus', tgt.id::text, tgt.username, amt,
      'Вы получили ' || amt || ' plus points!', now() + interval '1 hour');

  elsif p_kind = 'rolls' then
    if amt not between 1 and 500 then raise exception 'Роллы: от 1 до 500'; end if;
    perform ts_signal_enqueue('rolls', tgt.id::text, tgt.username, amt,
      'Вы получили ' || amt || ' роллов!', now());

  elsif p_kind = 'prize' then
    select * into g from ts_gifts where id = p_gift_id;
    if g.id is null then raise exception 'Карточка приза не найдена'; end if;
    if exists (select 1 from ts_gift_claims where gift_id = g.id and user_id = tgt.id::text) then
      raise exception 'У пользователя уже есть этот приз';
    end if;
    insert into ts_gift_claims (gift_id, user_id, username, display_name, avatar, points)
    values (g.id, tgt.id::text, tgt.username, tgt.display_name, tgt.avatar, g.points);
    perform ts_signal_enqueue('notice', tgt.id::text, tgt.username, 1,
      'Вы забрали приз «' || g.title || '»!', now());
    amt := 1;

  else
    raise exception 'Неизвестный тип выдачи: %', p_kind;
  end if;

  insert into ts_issues (actor_id, target_id, kind, amount, gift_id, note)
  values (s.user_id, tgt.id::text, p_kind, amt, case when p_kind = 'prize' then p_gift_id end,
          nullif(left(trim(coalesce(p_note, '')), 200), ''));
  return jsonb_build_object('ok', true, 'to', tgt.username, 'kind', p_kind, 'amount', amt);
end $$;

-- ---------- Отправка очереди боту ----------
-- Вызывается сайтом при открытии (вошедшим пользователем). Cron не нужен.
create or replace function public.ts_signals_flush(p_token text)
returns jsonb language plpgsql security definer set search_path = public, extensions
as $$
declare
  s ts_sessions; r ts_signals; qurl text; qkey text; qsec text;
  resp extensions.http_response; body text; sent int := 0; failed int := 0;
begin
  s := ts_need(p_token);
  select value into qurl from ts_config where key = 'quik_url';
  select value into qkey from ts_config where key = 'quik_key';
  select value into qsec from ts_config where key = 'quik_secret';
  if coalesce(qsec, '') = '' then return jsonb_build_object('sent', 0, 'failed', 0, 'note', 'secret not set'); end if;

  for r in select * from ts_signals where status = 'pending' and due_at <= now()
           order by id limit 20 for update skip locked
  loop
    begin
      -- plus points зачисляются только здесь, после паузы
      if r.kind = 'plus' then
        insert into ts_wallets (user_id, balance) values (r.target_id, r.amount)
        on conflict (user_id) do update set balance = ts_wallets.balance + excluded.balance;
      end if;

      body := json_build_object(
        'p_secret', qsec, 'p_signal_id', 'ts-' || r.id, 'p_username', r.target_username,
        'p_kind', case when r.kind = 'rolls' then 'rolls' else 'message' end,
        'p_amount', r.amount, 'p_text', r.text)::text;

      resp := extensions.http((
        'POST', qurl || '/rest/v1/rpc/bot_deliver',
        array[row('apikey', qkey)::extensions.http_header, row('Authorization', 'Bearer ' || qkey)::extensions.http_header],
        'application/json', body)::extensions.http_request);

      if resp.status between 200 and 299 then
        update ts_signals set status = 'sent' where id = r.id;
        sent := sent + 1;
      else
        raise exception 'Quik % : %', resp.status, left(coalesce(resp.content, ''), 200);
      end if;
    exception when others then
      -- ошибка отката: зачисление plus points тоже откатывается
      update ts_signals
         set attempts = attempts + 1, last_error = left(sqlerrm, 300),
             status = case when attempts + 1 >= 5 then 'failed' else 'pending' end,
             due_at = case when attempts + 1 >= 5 then due_at else now() + interval '5 minutes' end
       where id = r.id;
      failed := failed + 1;
    end;
  end loop;
  return jsonb_build_object('sent', sent, 'failed', failed);
end $$;

-- Отмена сигнала создателем, пока он не отправлен (например, при накрутке)
create or replace function public.ts_signal_cancel(p_token text, p_id bigint)
returns jsonb language plpgsql security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_need(p_token);
  if not ts_is_admin(s.username) then raise exception 'Отменять может только создатель'; end if;
  update ts_signals set status = 'cancelled' where id = p_id and status = 'pending';
  if not found then raise exception 'Сигнал не найден или уже отправлен'; end if;
  return jsonb_build_object('ok', true);
end $$;

-- Журнал сигналов для создателя
create or replace function public.ts_signals_list(p_token text, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path = public, extensions
as $$
declare s ts_sessions;
begin
  s := ts_need(p_token);
  if not ts_is_admin(s.username) then raise exception 'Журнал доступен только создателю'; end if;
  return coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at desc) from (
    select id, kind, target_username, amount, text, status, due_at, created_at, last_error
    from ts_signals order by created_at desc limit least(greatest(coalesce(p_limit, 50), 1), 200)) x), '[]'::jsonb);
end $$;

-- ---------- Права ----------
revoke all on function public.ts_set_quik_secret(text), public.ts_signal_enqueue(text,text,text,int,text,timestamptz)
  from public, anon, authenticated;
grant execute on function public.ts_signals_flush(text) to anon, authenticated;
grant execute on function public.ts_signal_cancel(text, bigint) to anon, authenticated;
grant execute on function public.ts_signals_list(text, int) to anon, authenticated;

notify pgrst, 'reload schema';

-- ============================================================================
-- ЗАДАТЬ СЕКРЕТ МОСТА (один раз, одинаковый в обоих проектах):
--   в TScompany:  select ts_set_quik_secret('ваш_секрет');
--   в Quik:       select bot_set_secret('ваш_секрет');
-- Сгенерировать секрет: select encode(gen_random_bytes(24), 'hex');
-- ============================================================================
