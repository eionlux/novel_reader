-- Wisebook：防止 Supabase 免费项目因 7 天低活动被自动暂停。
-- 在 Supabase SQL Editor 里整段执行一次即可，不需要重复执行。

-- 一张只有一行、谁都能读的哑表。它存在的意义只有一个：
-- 让每天一次的 REST 查询真正落到 Postgres 上，算作"用户数据库活动"。
create table if not exists public.keepalive (
  id         integer primary key default 1,
  updated_at timestamptz not null default now()
);

insert into public.keepalive (id) values (1)
on conflict (id) do nothing;

alter table public.keepalive enable row level security;

drop policy if exists keepalive_read on public.keepalive;
create policy keepalive_read
  on public.keepalive
  for select
  to anon, authenticated
  using (true);

grant select on public.keepalive to anon, authenticated;

-- 验一下：应当返回一行 {id:1, updated_at:...}
select * from public.keepalive;
