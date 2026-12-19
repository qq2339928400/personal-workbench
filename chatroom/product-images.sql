-- ============================================================
-- AI 获客工作台 · 产品多图迁移
-- 作用：products 增加 images 字段，用于保存图片 URL 数组（JSON 字符串）
-- 规则：images[0] 为首图；image_url 继续保存首图，兼容旧页面/订单截图
-- 用法：Supabase 控制台 → SQL Editor → 粘贴全文 → Run
-- 可重复执行，不破坏已有数据
-- ============================================================

alter table products add column if not exists images text default '[]';

-- 旧单图数据迁移到数组；已有 images 数据的产品不会被覆盖
update products
set images = json_build_array(image_url)::text
where coalesce(btrim(images), '') = ''
  and coalesce(image_url, '') <> '';

-- 验证：应返回 id / name / image_url / images
select id, name, image_url, images from products limit 5;
