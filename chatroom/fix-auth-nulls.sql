-- ============================================================
-- AI 获客工作台 · Auth 登录 500 修复脚本
--   报错：登录失败：Database error querying schema
--
-- 【根因】
--   早先的 default-admin.sql 把 auth.users 的 8 个令牌列写成了 NULL：
--     update auth.users
--        set confirmation_token = null, recovery_token = null,
--            email_change_token_new = null, email_change = null;
--   GoTrue v2.200.0 把这 8 列读成「非空 Go string」：
--     ConfirmationToken string / RecoveryToken string /
--     EmailChangeTokenCurrent string / EmailChangeTokenNew string /
--     EmailChange string / PhoneChangeToken string /
--     PhoneChange string / ReauthenticationToken string
--   Go 的 string 装不了 SQL NULL → 扫描报
--     "converting NULL to string is unsupported"
--   → 用户行读不出来 → GoTrue 统一包装成 500
--     "Database error querying schema"（internal/api/token.go:113）
--   因为「读用户行」发生在「校验密码」之前，所以
--   密码对错都一样 500；而查无此邮箱则正常返回 400 invalid_credentials。
--
--   注：GoTrue 自己的 ClearAllPendingTokens 写入的是空字符串 '' 而非 NULL，
--       所以 Auth API 自己创建的账号永远不会踩这个坑，只有手写 SQL 会。
--
-- 【本脚本做四件事】
--   1) 逐列诊断 auth.users 中仍为 NULL 的令牌单元格
--   2) 全表回填：NULL → ''（动态取列，本版本没有的列自动跳过）
--   3) 修好超级管理员账号：清封禁标记 / 激活邮箱 / 补 email 身份行 /
--      重置密码并输出初始密码
--   4) 输出验证结果
--
-- 用法：Supabase 控制台 → SQL Editor → 粘贴全文 → Run
--       可重复执行（每次会重置密码并输出新的初始密码）
--
-- 执行完请立刻改密码（脚本每跑一次都会重置一次）。
-- ============================================================

-- ---------- 0. 必要扩展 ----------
do $$ begin
  create extension if not exists pgcrypto;
exception when others then
  raise notice 'pgcrypto 已存在或无法创建，继续执行';
end $$;

-- ---------- 1. 诊断：逐列统计仍为 NULL 的令牌单元格 ----------
do $$
declare
  v_cols text[] := array[
    'confirmation_token', 'recovery_token',
    'email_change_token_current', 'email_change_token_new', 'email_change',
    'phone_change_token', 'phone_change', 'reauthentication_token'
  ];
  r       record;
  v_n     bigint;
  v_total bigint := 0;
begin
  for r in
    select c.column_name
      from information_schema.columns c
     where c.table_schema = 'auth'
       and c.table_name   = 'users'
       and c.column_name  = any(v_cols)
  loop
    execute format('select count(*) from auth.users where %I is null', r.column_name) into v_n;
    v_total := v_total + v_n;
    raise notice '  列 %-26s NULL 行数 = %', r.column_name, v_n;
  end loop;

  if v_total = 0 then
    raise notice '>>> 诊断结果：没有 NULL 令牌单元格（账号可能已是好的）';
  else
    raise notice '>>> 诊断结果：共 % 个 NULL 令牌单元格，下面执行修复', v_total;
  end if;
end $$;

-- ---------- 2. 修复：全表 NULL 令牌列 → 空字符串 ----------
-- 动态取列名，某个列在本版本不存在时自动跳过，不会整条失败
do $$
declare
  v_cols  text[] := array[
    'confirmation_token', 'recovery_token',
    'email_change_token_current', 'email_change_token_new', 'email_change',
    'phone_change_token', 'phone_change', 'reauthentication_token'
  ];
  v_set   text;
  v_where text;
  v_rows  bigint;
begin
  select string_agg(format('%I = coalesce(%I, %L)', column_name, column_name, ''), ', ' order by column_name),
         string_agg(format('%I is null', column_name), ' or ' order by column_name)
    into v_set, v_where
    from information_schema.columns c
   where c.table_schema = 'auth'
     and c.table_name   = 'users'
     and c.column_name  = any(v_cols);

  if v_set is null then
    raise notice '未在 auth.users 找到任何令牌列，跳过修复';
    return;
  end if;

  execute format('update auth.users set %s where %s', v_set, v_where);
  get diagnostics v_rows = row_count;
  raise notice '>>> 已修复 % 行用户记录（NULL → 空字符串）', v_rows;
end $$;

-- ---------- 3. 修好超级管理员账号 ----------
do $$
declare
  v_uid    uuid;
  v_pwd    text;
  v_exists boolean := false;
begin
  select id into v_uid
    from auth.users
   where lower(email) = '2339928400@qq.com'
   order by created_at asc
   limit 1;

  if v_uid is null then
    raise exception '未找到 Auth 用户 2339928400@qq.com。请到 Supabase 后台 Authentication → Users → Add user 用该邮箱创建账号（密码可随意填），再重新运行本脚本。';
  end if;

  -- 生成 16 位十六进制随机密码 + 固定复杂度尾巴（与原脚本同格式）
  v_pwd := 'Wb' || substr(encode(gen_random_bytes(10), 'hex'), 1, 16) || '!aA1';

  -- bcrypt 密码哈希（GoTrue 用 bcrypt；cost=10 对齐 GoTrue 的 bcrypt.DefaultCost）
  update auth.users
     set encrypted_password = crypt(v_pwd, gen_salt('bf', 10))
   where id = v_uid;

  -- 清掉软删除 / 封禁标记
  begin
    update auth.users set deleted_at = null where id = v_uid and deleted_at is not null;
  exception when others then null; end;

  -- 激活邮箱（不同 GoTrue 版本字段名不同，逐个尝试）
  begin
    update auth.users set email_confirmed_at = now() where id = v_uid;
  exception when others then null; end;

  begin
    update auth.users set confirmed_at = now() where id = v_uid;
  exception when others then null; end;

  -- 补齐 email 身份行
  if exists (select 1 from auth.identities where user_id = v_uid) then
    -- 已有身份行：把 identity_data 里的 email / email_verified / sub 补齐
    begin
      update auth.identities
         set identity_data = identity_data || jsonb_build_object(
               'sub', provider_id,
               'email', '2339928400@qq.com',
               'email_verified', true),
             updated_at = now()
       where user_id = v_uid
         and provider = 'email'
         and coalesce(identity_data->>'email', '') <> '2339928400@qq.com';
    exception when others then
      raise notice '更新 auth.identities 跳过：%', sqlerrm;
    end;
  else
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

  raise notice '>>> 超级管理员账号已就绪：2339928400@qq.com';
end $$;

-- ---------- 4. 登记为 employees 超级管理员 ----------
do $$
begin
  insert into employees (email, name, modules, can_login, is_admin)
  values ('2339928400@qq.com', '超级管理员',
          array['rooms','customers','products','suppliers','orders','aftersales','acquire'],
          true, true)
  on conflict (email) do update
     set name      = excluded.name,
         modules   = excluded.modules,
         can_login = true,
         is_admin  = true;
exception when others then
  raise notice '写 employees 失败（表可能还没建）：%', sqlerrm;
end $$;

-- ---------- 5. 自助开通 RPC（与 default-admin.sql 保持一致）----------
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

-- ---------- 6. 验证输出 ----------
-- 残留 NULL 检查（逐列统计，结果落到临时表）
do $$
declare
  v_cols text[] := array[
    'confirmation_token', 'recovery_token',
    'email_change_token_current', 'email_change_token_new', 'email_change',
    'phone_change_token', 'phone_change', 'reauthentication_token'
  ];
  r record; v_n bigint;
begin
  create temp table if not exists wb_null_check (col text, nulls bigint);
  delete from wb_null_check;
  for r in
    select c.column_name from information_schema.columns c
     where c.table_schema = 'auth' and c.table_name = 'users'
       and c.column_name = any(v_cols)
  loop
    execute format('select count(*) from auth.users where %I is null', r.column_name) into v_n;
    insert into wb_null_check values (r.column_name, v_n);
  end loop;
end $$;

select u.email,
       u.email_confirmed_at,
       u.deleted_at,
       (select count(*) from wb_null_check where nulls > 0) as "仍有NULL的列数",
       (select sum(nulls)   from wb_null_check)               as "剩余NULL单元格",
       (select pwd from wb_admin_pwd)                          as "初始密码（登录后立即改）"
  from auth.users u
 where lower(u.email) = '2339928400@qq.com';

select e.email, e.name, e.can_login, e.is_admin, e.modules
  from employees e
 where e.email = '2339928400@qq.com';

-- =================================================================
-- 执行完请做两件事：
--
-- ① 浏览器登录：https://qq2339928400.github.io/personal-workbench/
--    → 系统设置 → 修改密码，改成你自己的密码
--
-- ② 命令行自测（把 <初始密码> 换成上面输出的密码）：
--
--    curl -s -o /dev/null -w "%{http_code}\n" -X POST \
--      "https://ktdqtdezjmiqmblgvsli.supabase.co/auth/v1/token?grant_type=password" \
--      -H "apikey: sb_publishable_JemNHSkl1XwRpZQnU0yDYA_lhsTnlVD" \
--      -H "Content-Type: application/json" \
--      -d '{"email":"2339928400@qq.com","password":"<初始密码>"}'
--
--    期望输出 200（此前是 500 Database error querying schema）
-- =================================================================

drop table if exists pg_temp.wb_admin_pwd;
drop table if exists pg_temp.wb_null_check;
