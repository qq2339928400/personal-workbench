-- ============================================================
-- 商品评价表 reviews（星级 + 文字 + 图片）
-- 依赖：先跑 shop.sql（products 表）与 storage-fix.sql（chat-files 桶权限）
-- 用法：Supabase SQL Editor 全文粘贴 → Run（幂等，可重复执行）
-- ============================================================

create table if not exists reviews (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  user_name text not null default '',
  rating int not null check (rating between 1 and 5),
  content text not null default '',
  image_url text,
  created_at timestamptz default now()
);

create index if not exists idx_reviews_product_time on reviews (product_id, created_at desc);

alter table reviews enable row level security;

-- 所有人（访客 + 登录用户）都能看评价
drop policy if exists "reviews read" on reviews;
create policy "reviews read" on reviews for select to anon, authenticated using (true);

-- 只有登录用户能提交，且只能绑定自己的 user_id
drop policy if exists "reviews insert" on reviews;
create policy "reviews insert" on reviews for insert to authenticated
  with check (auth.uid() = user_id);

-- 登录用户只能改自己的评价
drop policy if exists "reviews update own" on reviews;
create policy "reviews update own" on reviews for update to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- 登录用户只能删自己的评价
drop policy if exists "reviews delete own" on reviews;
create policy "reviews delete own" on reviews for delete to authenticated
  using (auth.uid() = user_id);

-- 说明：评价图片存 chat-files 桶的 reviews/ 前缀下，
-- 上传权限由 storage-fix.sql 的 "public upload"（to anon, authenticated）覆盖，无需额外配置。
