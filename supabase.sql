-- Выполните в Supabase → SQL Editor.
-- RLS включён без политик: читать и писать может только сервер (service-ключ).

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

alter table ts_sessions     enable row level security;
alter table ts_news         enable row level security;
alter table ts_posts        enable row level security;
alter table ts_moves_claims enable row level security;

-- Пример новости (добавлять можно и через Table Editor)
insert into ts_news (title, body) values
  ('Добро пожаловать', 'Мы запустили TScompany. Следите за новостями здесь.');
