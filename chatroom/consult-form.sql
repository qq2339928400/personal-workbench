-- ============================================================
-- 在线咨询表单 → 写入客户台账（幂等，可重复执行）
-- 用法：Supabase 控制台 → SQL Editor → 粘贴全文 → Run
-- 说明：
--   访客未登录也能提交需求。RLS 不允许 anon 直接写 customers，
--   故用 security definer 的 RPC 在服务端写入，带校验与防灌水。
--   需求分析：需求原文完整保留在 note，类型写入 tags，来源固定「网站咨询」。
-- ============================================================

-- ---------- 1. 兜底：确保客户表有需要的列 ----------
alter table customers add column if not exists owner_email text default '';
alter table customers add column if not exists is_public   boolean default false;
alter table customers add column if not exists created_by  text default '';
alter table customers add column if not exists tags        text[] default '{}';

-- ---------- 2. 提交咨询的 RPC ----------
create or replace function public.wb_submit_consult(
  p_name    text,
  p_contact text,
  p_type    text,
  p_budget  text,
  p_desc    text,
  p_company text default '',
  p_email   text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id   uuid;
  v_note text;
  v_tags text[] := '{}';
begin
  -- 基础校验（前端也校验，这里防绕过）
  if p_name is null or length(btrim(p_name)) = 0 then
    return jsonb_build_object('ok', false, 'error', '请填写称呼');
  end if;
  if p_contact is null or length(btrim(p_contact)) = 0 then
    return jsonb_build_object('ok', false, 'error', '请填写联系方式');
  end if;
  if p_desc is null or length(btrim(p_desc)) = 0 then
    return jsonb_build_object('ok', false, 'error', '请填写需求描述');
  end if;
  if length(btrim(p_name)) > 50 or length(btrim(p_contact)) > 100 or length(btrim(p_desc)) > 2000 then
    return jsonb_build_object('ok', false, 'error', '内容过长，请精简后重试');
  end if;

  -- 防灌水：同一联系方式 5 分钟内不能重复提交
  if exists (
    select 1 from customers
     where phone = btrim(p_contact)
       and created_at > now() - interval '5 minutes'
       and channel = '网站咨询'
  ) then
    return jsonb_build_object('ok', false, 'error', '提交过于频繁，请稍后再试');
  end if;

  -- 需求类型作为标签（便于在客户管理按标签筛选）
  if p_type is not null and length(btrim(p_type)) > 0 then
    v_tags := array[btrim(p_type)];
  end if;

  -- 保留需求原文 + 结构化信息
  v_note := '【网站在线咨询】' || E'\n' ||
            '需求类型：' || coalesce(nullif(btrim(p_type), ''), '未填') || E'\n' ||
            '预算范围：' || coalesce(nullif(btrim(p_budget), ''), '未填') || E'\n' ||
            '联系方式：' || btrim(p_contact) || E'\n' ||
            case when coalesce(btrim(p_email), '') <> '' then '账号邮箱：' || btrim(p_email) || E'\n' else '' end ||
            '需求原文：' || btrim(p_desc);

  -- 写入客户台账；公共客户让全员可见，管理员始终可见
  insert into customers (
    name, company, phone, channel, stage, note, budget, tags,
    is_public, owner_email, created_by
  ) values (
    btrim(p_name),
    coalesce(btrim(p_company), ''),
    btrim(p_contact),
    '网站咨询',
    '新线索',
    v_note,
    coalesce(btrim(p_budget), ''),
    v_tags,
    true,
    coalesce(btrim(p_email), ''),
    'website-consult'
  ) returning id into v_id;

  return jsonb_build_object('ok', true, 'id', v_id);
end;
$$;

-- 允许访客与登录用户调用
grant execute on function public.wb_submit_consult(text, text, text, text, text, text, text) to anon, authenticated;

-- ---------- 3. 验证输出 ----------
select 'consult rpc ready' as item;
