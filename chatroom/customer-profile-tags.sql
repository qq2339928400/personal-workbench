-- ============================================================
-- 客户画像 + 标签管理 迁移脚本（幂等，可重复执行）
-- 用法：Supabase 控制台 → SQL Editor → 粘贴全文 → Run
-- 依赖：workbench-v2.sql 已执行（提供 wb_current_email / wb_is_admin / wb_has_module）
-- 说明：
--   1) customers 增加结构化画像字段 + tags 文本数组（存标签名）
--   2) 新建 customer_tags 标签字典表（名称/颜色/分类/排序），团队共享
--   3) 预置一批常用标签，可自行增删改
-- ============================================================

-- ---------- 1. customers 画像字段 ----------
alter table customers add column if not exists industry        text default '';
alter table customers add column if not exists company_size    text default '';
alter table customers add column if not exists role            text default '';
alter table customers add column if not exists customer_level  text default '';
alter table customers add column if not exists pain_points     text default '';
alter table customers add column if not exists budget          text default '';
alter table customers add column if not exists interests       text default '';
alter table customers add column if not exists persona_summary text default '';
alter table customers add column if not exists tags            text[] default '{}';

-- ---------- 2. 标签字典表 ----------
create table if not exists customer_tags (
  id         uuid primary key default gen_random_uuid(),
  name       text not null unique,
  color      text not null default '#6b46a8',
  category   text not null default '',
  sort_order int  not null default 0,
  created_by text not null default '',
  created_at timestamptz not null default now()
);

-- ---------- 3. 标签字典 RLS（有客户模块权限者可读写，团队共享）----------
alter table customer_tags enable row level security;
drop policy if exists "customer tags all" on customer_tags;
create policy "customer tags all" on customer_tags for all to authenticated
  using (public.wb_has_module('customers'))
  with check (public.wb_has_module('customers'));

-- ---------- 4. 预置常用标签（按分类，颜色分组）----------
insert into customer_tags (name, color, category, sort_order) values
  ('B端企业',   '#6b46a8', '身份', 10),
  ('个人客户',   '#3d7fd6', '身份', 11),
  ('渠道商',     '#7c4dab', '身份', 12),
  ('老客户',     '#2e9e6b', '身份', 13),
  ('高意向',     '#2e9e6b', '意向', 20),
  ('价格敏感',   '#d98a1f', '意向', 21),
  ('观望中',     '#8b8b9a', '意向', 22),
  ('待培育',     '#3d7fd6', '意向', 23),
  ('软件定制',   '#4a2f80', '行业', 30),
  ('电商零售',   '#3d7fd6', '行业', 31),
  ('制造业',     '#8b8b9a', '行业', 32),
  ('教育培训',   '#d98a1f', '行业', 33),
  ('已安装',     '#2e9e6b', '状态', 40),
  ('待部署',     '#d98a1f', '状态', 41),
  ('需维护',     '#d9534f', '状态', 42),
  ('转介绍来源', '#7c4dab', '状态', 43)
on conflict (name) do nothing;

-- ---------- 5. 标签重命名/删除时同步客户 tags（security definer 绕过 RLS，全量同步）----------
create or replace function public.wb_tag_rename(old_name text, new_name text)
returns integer language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  if old_name is null or new_name is null or old_name = new_name then return 0; end if;
  update customers set tags = array_replace(tags, old_name, new_name) where old_name = any(tags);
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.wb_tag_remove(tag_name text)
returns integer language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  if tag_name is null then return 0; end if;
  update customers set tags = array_remove(tags, tag_name) where tag_name = any(tags);
  get diagnostics n = row_count;
  return n;
end $$;

grant execute on function public.wb_tag_rename(text, text) to authenticated;
grant execute on function public.wb_tag_remove(text) to authenticated;

-- ---------- 6. 标签检索索引 ----------
create index if not exists idx_customers_tags on customers using gin (tags);

-- ---------- 6. 验证输出 ----------
select '画像字段' as item, count(*)::text as val
  from information_schema.columns
 where table_name = 'customers'
   and column_name in ('industry','company_size','role','customer_level','pain_points','budget','interests','persona_summary','tags')
union all
select '标签字典条数', count(*)::text from customer_tags;
