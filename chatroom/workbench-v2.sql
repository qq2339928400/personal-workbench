-- ============================================================
-- AI 获客工作台 · 业务管理 V2 迁移
-- 作用：系统设置 / 员工权限 / 供应商关联 / 订单发货 / 售后管理 / 客户共享
-- 用法：Supabase 控制台 → SQL Editor → 粘贴全文 → Run
-- 可重复执行，不破坏已有数据
-- 重要：员工需先在 Supabase Authentication → Users 创建，再在系统里用同一邮箱登记
-- ============================================================

-- ---------- 0. 基础表 ----------
create table if not exists app_settings (
  key text primary key,
  value text default '',
  updated_at timestamptz default now()
);

create table if not exists employees (
  id uuid primary key default gen_random_uuid(),
  email text not null unique,
  name text not null default '',
  modules text[] default '{}',
  can_login boolean default true,
  is_admin boolean default false,
  created_at timestamptz default now()
);

create table if not exists after_sales (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid,
  customer_name text not null default '',
  product_id uuid,
  product_name text default '',
  serial_number text default '',
  issue text default '',
  status text default '待处理',
  handler_email text default '',
  after_sale_time timestamptz default now(),
  created_by text default '',
  created_at timestamptz default now()
);

-- ---------- 1. 字段扩展 ----------
alter table customers add column if not exists owner_email text default '';
alter table customers add column if not exists is_public boolean default false;
alter table customers add column if not exists created_by text default '';

alter table products add column if not exists supplier_id uuid;
alter table products add column if not exists supplier_url text default '';
alter table products add column if not exists created_by text default '';

alter table suppliers add column if not exists website text default '';
alter table suppliers add column if not exists created_by text default '';

alter table orders add column if not exists shipped_at timestamptz;
alter table orders add column if not exists serial_numbers text default '';
alter table orders add column if not exists tracking_no text default '';
alter table orders add column if not exists ship_note text default '';
alter table orders add column if not exists created_by text default '';

-- 旧客户没有归属人，先设为公共客户，避免升级后谁都看不到
update customers set is_public = true
where coalesce(owner_email, '') = '' and coalesce(is_public, false) = false;

-- ---------- 2. 权限辅助函数 ----------
create or replace function public.wb_current_email()
returns text language sql stable as $$
  select lower(coalesce(auth.jwt() ->> 'email', ''));
$$;

create or replace function public.wb_is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from employees e
    where lower(e.email) = public.wb_current_email()
      and e.can_login = true
      and e.is_admin = true
  );
$$;

create or replace function public.wb_has_module(mod text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from employees e
    where lower(e.email) = public.wb_current_email()
      and e.can_login = true
      and (e.is_admin = true or mod = any(e.modules))
  );
$$;

grant execute on function public.wb_current_email() to anon, authenticated;
grant execute on function public.wb_is_admin() to anon, authenticated;
grant execute on function public.wb_has_module(text) to anon, authenticated;

-- ---------- 3. 清空业务表旧策略（幂等重置）----------
do $$
declare r record;
begin
  for r in
    select policyname, tablename from pg_policies
    where schemaname = 'public'
      and tablename in ('app_settings','employees','after_sales','customers','products','suppliers','orders','rooms')
  loop
    execute format('drop policy if exists %I on %I', r.policyname, r.tablename);
  end loop;
end $$;

-- ---------- 4. RLS 策略 ----------
alter table app_settings enable row level security;
create policy "public read app_settings" on app_settings for select to anon, authenticated using (true);
create policy "admin write app_settings" on app_settings for all to authenticated using (public.wb_is_admin()) with check (public.wb_is_admin());

alter table employees enable row level security;
create policy "admin all employees" on employees for all to authenticated using (public.wb_is_admin()) with check (public.wb_is_admin());
create policy "self read employees" on employees for select to authenticated using (lower(email) = public.wb_current_email());

alter table rooms enable row level security;
create policy "public read rooms" on rooms for select to anon, authenticated using (true);
create policy "room module write" on rooms for all to authenticated using (public.wb_has_module('rooms')) with check (public.wb_has_module('rooms'));

alter table customers enable row level security;
create policy "customer module read" on customers for select to authenticated
  using (public.wb_has_module('customers') and (public.wb_is_admin() or is_public or owner_email = public.wb_current_email()));
create policy "customer module insert" on customers for insert to authenticated
  with check (public.wb_has_module('customers') and (public.wb_is_admin() or owner_email = public.wb_current_email()));
create policy "customer module update" on customers for update to authenticated
  using (public.wb_has_module('customers') and (public.wb_is_admin() or owner_email = public.wb_current_email() or is_public))
  with check (public.wb_has_module('customers') and (public.wb_is_admin() or owner_email = public.wb_current_email() or is_public));
create policy "customer module delete" on customers for delete to authenticated
  using (public.wb_has_module('customers') and (public.wb_is_admin() or owner_email = public.wb_current_email()));

alter table products enable row level security;
create policy "public read products" on products for select to anon, authenticated using (true);
create policy "product module write" on products for all to authenticated using (public.wb_has_module('products')) with check (public.wb_has_module('products'));

alter table suppliers enable row level security;
create policy "supplier module read" on suppliers for select to authenticated using (public.wb_has_module('suppliers'));
create policy "supplier module write" on suppliers for all to authenticated using (public.wb_has_module('suppliers')) with check (public.wb_has_module('suppliers'));

alter table orders enable row level security;
create policy "public insert orders" on orders for insert to anon, authenticated with check (true);
create policy "order module read" on orders for select to authenticated using (public.wb_has_module('orders'));
create policy "order module update" on orders for update to authenticated using (public.wb_has_module('orders')) with check (public.wb_has_module('orders'));
create policy "order module delete" on orders for delete to authenticated using (public.wb_has_module('orders'));

alter table after_sales enable row level security;
create policy "aftersale module all" on after_sales for all to authenticated
  using (public.wb_has_module('aftersales')) with check (public.wb_has_module('aftersales'));

-- ---------- 5. Realtime（新表多端同步）----------
do $$
begin
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='after_sales') then
    alter publication supabase_realtime add table after_sales;
  end if;
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='employees') then
    alter publication supabase_realtime add table employees;
  end if;
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='app_settings') then
    alter publication supabase_realtime add table app_settings;
  end if;
end $$;

-- ---------- 6. 索引 ----------
create index if not exists idx_products_supplier on products(supplier_id);
create index if not exists idx_customers_owner on customers(owner_email);
create index if not exists idx_orders_created on orders(created_at desc);
create index if not exists idx_after_sales_time on after_sales(after_sale_time desc);

-- ---------- 7. 完成验证 ----------
-- select key, value from app_settings;
-- select email, name, modules, can_login, is_admin from employees;
-- select id, name, supplier_id, supplier_url from products limit 5;
-- select id, name, is_public, owner_email from customers limit 5;
-- select id, shipped_at, serial_numbers from orders limit 5;
