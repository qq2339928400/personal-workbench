-- ============================================================
-- AI 获客工作台 · 默认系统管理员（超级用户）开通脚本
--
-- 管理员账号：2339928400@qq.com
-- 权限级别  ：超级管理员（is_admin = true）
--             可见全部模块（房间/客户/产品/供应商/订单/售后/获客）
--             可见全部客户（含其他员工的私有客户）
--
-- 用法：Supabase 控制台 → SQL Editor → 粘贴全文 → Run
--        执行完成后，从下方【输出】里复制【初始密码】
--        登录 https://qq2339928400.github.io/personal-workbench/ 后
--        立刻在「系统设置 → 修改密码」改成自己的密码
--
-- 可重复执行：每次执行会重置该账号密码并输出新的初始密码
-- 前置条件：已执行 chatroom/workbench-v2.sql（建 employees 表 + wb_is_admin 权限函数）
-- ============================================================

-- ---------- 0. 必要扩展（pgcrypto 用于生成密码哈希）----------
do $$ begin
  create extension if not exists pgcrypto;
exception when others then
  raise notice 'pgcrypto 已存在或无法创建，继续执行';
end $$;

-- ---------- 1. 清理同邮箱的重复账号（保留最早创建的一条）----------
do $$
declare v_keep uuid;
begin
  select id into v_keep from auth.users
   where email = '2339928400@qq.com'
   order by created_at asc limit 1;

  if v_keep is not null then
    begin
      delete from auth.identities
       where user_id in (select id from auth.users
                          where email = '2339928400@qq.com' and id <> v_keep);
    exception when others then
      raise notice '清理 identities 跳过：%', sqlerrm;
    end;

    begin
      delete from auth.users
       where email = '2339928400@qq.com' and id <> v_keep;
    exception when others then
      raise notice '清理重复 users 跳过：%', sqlerrm;
    end;
  end if;
end $$;

-- ---------- 2. 激活账号 + 设置随机初始密码 + 补齐 email 身份 ----------
do $$
declare
  v_uid    uuid;
  v_pwd    text;
  v_conf   boolean := false;
begin
  select id into v_uid from auth.users
   where email = '2339928400@qq.com'
   order by created_at asc limit 1;

  if v_uid is null then
    raise exception '未找到 Auth 用户 2339928400@qq.com。请先到 Supabase 后台 Authentication → Users → Add user 用该邮箱创建账号（密码可随意填），再重新运行本脚本。';
  end if;

  -- 生成 16 位十六进制随机密码 + 固定复杂度尾巴
  v_pwd := 'Wb' || substr(encode(gen_random_bytes(10), 'hex'), 1, 16) || '!aA1';

  -- 密码哈希（GoTrue 使用 bcrypt；cost=10 对齐 GoTrue 的 bcrypt.DefaultCost）
  update auth.users
     set encrypted_password = crypt(v_pwd, gen_salt('bf', 10))
   where id = v_uid;

  -- 邮箱验证（不同 GoTrue 版本字段名不同，逐个尝试）
  begin
    update auth.users set email_confirmed_at = now() where id = v_uid;
  exception when others then null; end;

  begin
    update auth.users set confirmed_at = now() where id = v_uid;
  exception when others then null; end;

  -- 归一化令牌列：必须写空字符串 ''，绝对不能写 NULL
  -- GoTrue v2.200.0 把这些列读成非空 Go string，扫描 NULL 会报
  -- 「converting NULL to string is unsupported」→ 读不出用户行
  -- → 登录/注册/重置密码全部返回 500「Database error querying schema」
  -- 逐列执行：本版本不存在的列会被单独跳过，不影响其余列
  declare v_tok text;
  begin
    foreach v_tok in array array[
      'confirmation_token', 'recovery_token',
      'email_change_token_current', 'email_change_token_new', 'email_change',
      'phone_change_token', 'phone_change', 'reauthentication_token'
    ] loop
      begin
        execute format('update auth.users set %I = coalesce(%I, '''') where id = $1', v_tok, v_tok)
         using v_uid;
      exception when others then null; end;
    end loop;
  end;

  -- 账号封禁/软删除标记一并清干净
  begin
    update auth.users set deleted_at = null where id = v_uid and deleted_at is not null;
  exception when others then null; end;

  -- 确保存在 email 身份行（否则密码登录可能失败）
  if not exists (select 1 from auth.identities where user_id = v_uid) then
    begin
      insert into auth.identities
        (id, provider_id, user_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
      values
        (v_uid, v_uid::text, v_uid,
         jsonb_build_object('sub', v_uid::text, 'email', '2339928400@qq.com',
                            'email_verified', true, 'phone_verified', false),
         'email', now(), now(), now());
    exception when others then
      raise notice '补齐 auth.identities 跳过：%', sqlerrm;
    end;
  end if;

  -- 记录到临时表，供最后输出初始密码
  create temp table if not exists wb_admin_pwd (pwd text);
  delete from wb_admin_pwd;
  insert into wb_admin_pwd (pwd) values (v_pwd);

  raise notice '超级管理员账号已就绪：2339928400@qq.com';
end $$;

-- ---------- 3. 登记为 employees 超级管理员 ----------
insert into employees (email, name, modules, can_login, is_admin)
values ('2339928400@qq.com', '超级管理员',
        array['rooms','customers','products','suppliers','orders','aftersales','acquire'],
        true, true)
on conflict (email) do update
   set name       = excluded.name,
       modules    = excluded.modules,
       can_login  = true,
       is_admin   = true;

-- ---------- 4. 自助开通 RPC ----------
-- 登录后如果 employees 里没有该邮箱的记录，前端会调用它：
--   · 邮箱 = 2339928400@qq.com → 直接授予超级管理员
--   · employees 表完全为空（全新部署）→ 首个登录者成为管理员
create or replace function public.wb_bootstrap_admin()
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_email   text;
  v_default boolean := false;
  v_fresh   boolean := false;
  v_row     uuid;
begin
  v_email := lower(coalesce(public.wb_current_email(), ''));
  if v_email = '' then
    return jsonb_build_object('ok', false, 'reason', 'not_authenticated');
  end if;

  v_default := (v_email = '2339928400@qq.com');
  select not exists (select 1 from employees) into v_fresh;

  if not (v_default or v_fresh) then
    return jsonb_build_object('ok', false, 'reason', 'admin_slot_taken', 'email', v_email);
  end if;

  insert into employees (email, name, modules, can_login, is_admin)
  values (v_email, '超级管理员',
          array['rooms','customers','products','suppliers','orders','aftersales','acquire'],
          true, true)
  on conflict (email) do update
     set can_login = true,
         is_admin  = employees.is_admin or excluded.is_admin;

  select id into v_row from employees where email = v_email;

  return jsonb_build_object('ok', true, 'email', v_email, 'id', v_row,
                            'is_admin', (v_default or v_fresh));
end $$;

grant execute on function public.wb_bootstrap_admin() to authenticated;

-- ---------- 5. 验证输出 ----------
select e.email,
       e.name,
       e.can_login,
       e.is_admin,
       e.modules,
       (select pwd from wb_admin_pwd) as "初始密码（登录后请立即修改）"
  from employees e
 where e.email = '2339928400@qq.com';

drop table if exists wb_admin_pwd;
