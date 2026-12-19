-- ============================================================
-- AI 获客工作台 · 管理员权限（RLS）脚本
-- 作用：只锁管理模块，聊天室保持公开
-- 用法：Supabase 控制台 → SQL Editor → 粘贴全文 → Run
-- 可重复执行，不破坏已有数据
-- ============================================================

-- ---------- 0. 确保四张表存在（与 migration.sql 一致，幂等）----------
create table if not exists rooms (
  id uuid primary key default gen_random_uuid(),
  name text not null, topic text not null default '', description text default '',
  admin_hash text not null default '', created_by text default '', created_at timestamptz default now()
);
create table if not exists customers (
  id uuid primary key default gen_random_uuid(),
  name text not null, company text default '', phone text default '', channel text default '',
  stage text default '新线索', intent_score int default 0, note text default '',
  next_follow timestamptz, created_at timestamptz default now()
);
create table if not exists products (
  id uuid primary key default gen_random_uuid(),
  name text not null, sku text default '', category text default '', price numeric(12,2) default 0,
  status text default '在售', note text default '', created_at timestamptz default now()
);
create table if not exists suppliers (
  id uuid primary key default gen_random_uuid(),
  name text not null, contact text default '', phone text default '', category text default '',
  status text default '合作中', note text default '', created_at timestamptz default now()
);

-- ---------- 1. 先清空这四张表上所有旧策略（幂等重置）----------
drop policy if exists "public read rooms" on rooms;
drop policy if exists "public insert rooms" on rooms;
drop policy if exists "public update rooms" on rooms;
drop policy if exists "public delete rooms" on rooms;
drop policy if exists "auth read rooms" on rooms;
drop policy if exists "auth insert rooms" on rooms;
drop policy if exists "auth update rooms" on rooms;
drop policy if exists "auth delete rooms" on rooms;
drop policy if exists "public all rooms" on rooms;

drop policy if exists "public read customers" on customers;
drop policy if exists "public insert customers" on customers;
drop policy if exists "public update customers" on customers;
drop policy if exists "public delete customers" on customers;
drop policy if exists "auth all customers" on customers;
drop policy if exists "public all customers" on customers;

drop policy if exists "public read products" on products;
drop policy if exists "public insert products" on products;
drop policy if exists "public update products" on products;
drop policy if exists "public delete products" on products;
drop policy if exists "auth all products" on products;
drop policy if exists "public all products" on products;

drop policy if exists "public read suppliers" on suppliers;
drop policy if exists "public insert suppliers" on suppliers;
drop policy if exists "public update suppliers" on suppliers;
drop policy if exists "public delete suppliers" on suppliers;
drop policy if exists "auth all suppliers" on suppliers;
drop policy if exists "public all suppliers" on suppliers;

-- ---------- 2. rooms：所有人可读（客户要看到房间列表才能进房聊天），仅登录管理员可写 ----------
alter table rooms enable row level security;
create policy "auth read rooms" on rooms for select to anon, authenticated using (true);
create policy "auth insert rooms" on rooms for insert to authenticated with check (true);
create policy "auth update rooms" on rooms for update to authenticated using (true) with check (true);
create policy "auth delete rooms" on rooms for delete to authenticated using (true);

-- ---------- 3. customers / products / suppliers：仅登录管理员可读写 ----------
alter table customers enable row level security;
create policy "auth all customers" on customers for all to authenticated using (true) with check (true);

alter table products enable row level security;
create policy "auth all products" on products for all to authenticated using (true) with check (true);

alter table suppliers enable row level security;
create policy "auth all suppliers" on suppliers for all to authenticated using (true) with check (true);

-- ---------- 4. messages 表与 chat-files 存储桶保持公开（聊天室不锁）----------
-- 说明：messages 的匿名读写策略在 supabase-setup.sql 中已配置，此处不改动。
-- 若当初是用 alter table messages disable row level security 建的，则本来就是全公开，无需改动。

-- ---------- 5. 完成 ----------
-- 验证：未登录时 REST 读 customers 应返回 401/空；登录后返回数据。
