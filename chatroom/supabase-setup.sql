-- 在 Supabase 控制台 → SQL Editor 里执行这段，建表和权限一次搞定

create table if not exists messages (
  id uuid primary key default gen_random_uuid(),
  room text not null,
  name text not null,
  type text not null check (type in ('text','image','file')),
  text text,
  file_name text,
  file_url text,
  file_size bigint default 0,
  color text,
  created_at timestamptz default now()
);

create index if not exists idx_messages_room_time on messages (room, created_at);

-- 公开聊天室：允许匿名读写（任何人都能进房间发消息）
alter table messages disable row level security;

-- 建一个存图片/文件的 bucket，设为公开读
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'chat-files',
  'chat-files',
  true,
  10485760,
  array['image/*','application/pdf','text/*','application/zip','application/msword','application/vnd.openxmlformats-officedocument.*','application/vnd.ms-excel','application/vnd.ms-powerpoint','audio/*','video/*']::text[]
)
on conflict (id) do update set
  public = true,
  file_size_limit = 10485760;

-- 允许匿名与登录用户上传/读取/删除该 bucket 的文件（重复执行也不报错）
-- 注意：登录后角色是 authenticated，必须一并授权，否则登录用户上传会报 "new row violates row-level security policy"
drop policy if exists "public upload" on storage.objects;
create policy "public upload" on storage.objects for insert to anon, authenticated with check (bucket_id = 'chat-files');
drop policy if exists "public read" on storage.objects;
create policy "public read" on storage.objects for select to anon, authenticated using (bucket_id = 'chat-files');
drop policy if exists "public delete" on storage.objects;
create policy "public delete" on storage.objects for delete to anon, authenticated using (bucket_id = 'chat-files');

-- 关键：把 messages 加入 realtime publication，否则前端订阅收不到新消息
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'messages'
  ) then
    alter publication supabase_realtime add table messages;
  end if;
end $$;
