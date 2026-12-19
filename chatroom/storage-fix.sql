-- ============================================================
-- 修复：登录管理员后上传图片/文件报 "new row violates row-level security policy"
-- 原因：chat-files 桶原策略只授权 anon，登录用户角色为 authenticated，未匹配任何策略
-- 用法：Supabase SQL Editor 全文粘贴 → Run（幂等，可重复执行，不破坏已有文件）
-- ============================================================

-- 1. 确保桶存在且公开（如果已存在则只更新属性）
insert into storage.buckets (id, name, public, file_size_limit)
values ('chat-files', 'chat-files', true, 10485760)
on conflict (id) do update set public = true, file_size_limit = 10485760;

-- 2. 上传：同时授权匿名与登录用户
drop policy if exists "public upload" on storage.objects;
create policy "public upload" on storage.objects
  for insert to anon, authenticated
  with check (bucket_id = 'chat-files');

-- 3. 读取：公开读
drop policy if exists "public read" on storage.objects;
create policy "public read" on storage.objects
  for select to anon, authenticated
  using (bucket_id = 'chat-files');

-- 4. 删除：管理员移除产品图片 / 清理文件时需要
drop policy if exists "public delete" on storage.objects;
create policy "public delete" on storage.objects
  for delete to anon, authenticated
  using (bucket_id = 'chat-files');

-- 完成后刷新页面，重新登录再发一次图片验证。
