-- ============================================================
-- AI 获客工作台 · 产品图文 + 购买申请 迁移脚本
-- 作用：产品加图片字段、新建购买申请表、配置权限
-- 用法：Supabase 控制台 → SQL Editor → 粘贴全文 → Run
-- 可重复执行，不破坏已有数据
-- ============================================================

-- ---------- 1. products 加图片字段 ----------
alter table products add column if not exists image_url text default '';
-- 多图数组（JSON 字符串），首图同步写入 image_url；完整迁移见 product-images.sql
alter table products add column if not exists images text default '[]';

-- ---------- 2. 购买申请表 orders ----------
create table if not exists orders (
  id uuid primary key default gen_random_uuid(),
  product_id uuid,
  product_name text not null,
  product_image text default '',
  price numeric(12,2) default 0,
  qty int default 1,
  customer_name text not null,
  phone text default '',
  note text default '',
  status text default '待处理',
  created_at timestamptz default now()
);

-- ---------- 3. 权限（RLS）----------
-- products：所有人可读（客户要浏览产品），仅登录管理员可写
drop policy if exists "auth all products" on products;
drop policy if exists "public read products" on products;
drop policy if exists "auth write products" on products;
alter table products enable row level security;
create policy "public read products" on products for select to anon, authenticated using (true);
create policy "auth write products" on products for all to authenticated using (true) with check (true);

-- orders：所有人可提交申请（insert），仅登录管理员可查看/改状态/删除
drop policy if exists "public insert orders" on orders;
drop policy if exists "auth read orders" on orders;
drop policy if exists "auth update orders" on orders;
drop policy if exists "auth delete orders" on orders;
alter table orders enable row level security;
create policy "public insert orders" on orders for insert to anon, authenticated with check (true);
create policy "auth read orders" on orders for select to authenticated using (true);
create policy "auth update orders" on orders for update to authenticated using (true) with check (true);
create policy "auth delete orders" on orders for delete to authenticated using (true);

-- ---------- 4. Realtime（订单/产品多端同步，可选）----------
do $$
begin
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='orders') then
    alter publication supabase_realtime add table orders;
  end if;
end $$;

-- ---------- 完成 ----------
-- 产品图片存 chat-files 公开桶（supabase-setup.sql 已建，匿名可上传/读取）
-- 验证：SELECT id, name, image_url FROM products LIMIT 1; 应返回 200
