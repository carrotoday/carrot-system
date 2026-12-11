-- carrot-system secure schema and RPC migration
-- Based on Group-Buy-Management-System upstream snapshot c237f00b4720a4ff69aeb6bc13abe1d90dd6fabc
create table if not exists public.leader_data (
  user_id uuid primary key references auth.users(id) on delete cascade,
  query_key text unique,
  group_data jsonb not null default '[]'::jsonb,
  image_data jsonb not null default '{}'::jsonb,
  revision bigint not null default 1,
  updated_at timestamptz not null default now(),
  constraint leader_data_group_array check (jsonb_typeof(group_data) = 'array'),
  constraint leader_data_image_object check (jsonb_typeof(image_data) = 'object')
);
alter table public.leader_data enable row level security;
revoke all on table public.leader_data from anon, public;
grant select, insert, update, delete on table public.leader_data to authenticated;
drop policy if exists leader_owner_select on public.leader_data;
drop policy if exists leader_owner_insert on public.leader_data;
drop policy if exists leader_owner_update on public.leader_data;
drop policy if exists leader_owner_delete on public.leader_data;
create policy leader_owner_select on public.leader_data for select to authenticated using ((select auth.uid()) = user_id);
create policy leader_owner_insert on public.leader_data for insert to authenticated with check ((select auth.uid()) = user_id);
create policy leader_owner_update on public.leader_data for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
create policy leader_owner_delete on public.leader_data for delete to authenticated using ((select auth.uid()) = user_id);
create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to anon, authenticated;
alter default privileges for role postgres revoke execute on functions from public;
alter default privileges for role postgres in schema public revoke execute on functions from anon, authenticated;
alter default privileges for role postgres in schema private revoke execute on functions from anon, authenticated;

CREATE OR REPLACE FUNCTION private._buyer_portal_read(p_key text, p_cn text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_row public.leader_data%rowtype;
  v_cn text := lower(btrim(coalesce(p_cn,'')));
  v_items jsonb;
  v_images jsonb := '{}'::jsonb;
  v_payment jsonb := '[]'::jsonb;
  v_shipping jsonb := '[]'::jsonb;
  v_key text;
  v_item jsonb;
begin
  if length(v_cn) < 1 or length(v_cn) > 160 or length(coalesce(p_key,'')) < 1 or length(p_key) > 256 then raise exception '查询信息无效'; end if;
  select * into v_row from public.leader_data where query_key = p_key limit 1;
  if not found then return null; end if;
  select coalesce(jsonb_agg(x), '[]'::jsonb) into v_items
  from jsonb_array_elements(v_row.group_data) x
  where lower(btrim(coalesce(x->>'cn',''))) = v_cn;
  for v_item in select value from jsonb_array_elements(v_items) loop
    v_key := coalesce(v_item->>'batch','') || '|' || coalesce(v_item->>'category','') || '|' || coalesce(v_item->>'character','');
    if v_row.image_data ? v_key then v_images := v_images || jsonb_build_object(v_key, v_row.image_data->v_key); end if;
  end loop;
  if v_row.image_data ? '__PAYMENT_REQS__' then
    begin
      select coalesce(jsonb_agg(x), '[]'::jsonb) into v_payment
      from jsonb_array_elements((v_row.image_data->>'__PAYMENT_REQS__')::jsonb) x
      where lower(btrim(coalesce(x->>'cn',''))) = v_cn;
    exception when others then v_payment := '[]'::jsonb; end;
  end if;
  if v_row.image_data ? '__SHIPPING_REQS__' then
    begin
      select coalesce(jsonb_agg(x), '[]'::jsonb) into v_shipping
      from jsonb_array_elements((v_row.image_data->>'__SHIPPING_REQS__')::jsonb) x
      where lower(btrim(coalesce(x->>'cn',''))) = v_cn;
    exception when others then v_shipping := '[]'::jsonb; end;
  end if;
  return jsonb_build_object(
    'items', v_items, 'images', v_images, 'payment_reqs', v_payment, 'shipping_reqs', v_shipping,
    'payment_settings', coalesce((v_row.image_data->>'__PAYMENT_SETTINGS__')::jsonb, '{}'::jsonb),
    'location_settings', coalesce((v_row.image_data->>'__LOCATION_SETTINGS__')::jsonb, '{}'::jsonb)
  );
end;
$function$


CREATE OR REPLACE FUNCTION private._buyer_portal_write(p_action text, p_key text, p_cn text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_row public.leader_data%rowtype;
  v_cn text := lower(btrim(coalesce(p_cn,'')));
  v_img jsonb;
  v_items jsonb;
  v_ids text[];
  v_req jsonb;
  v_reqs jsonb;
  v_amount numeric;
  v_batch text;
  v_loc text;
  v_new_id text;
begin
  if length(v_cn) < 1 or length(v_cn) > 160 or length(coalesce(p_key,'')) < 1 or length(p_key) > 256 then raise exception '请求信息无效'; end if;
  select * into v_row from public.leader_data where query_key = p_key for update;
  if not found then raise exception '查询密钥无效'; end if;
  v_img := v_row.image_data;
  if p_action = 'payment_submit' then
    select array_agg(value) into v_ids from jsonb_array_elements_text(coalesce(p_payload->'items','[]'::jsonb));
    if coalesce(array_length(v_ids,1),0) = 0 or array_length(v_ids,1) > 200 then raise exception '商品选择无效'; end if;
    if length(coalesce(p_payload->>'proofImg','')) < 1 or length(p_payload->>'proofImg') > 8000000 then raise exception '付款截图无效或过大'; end if;
    select coalesce(jsonb_agg(x), '[]'::jsonb),
      coalesce(sum(coalesce(nullif(x->>'price','')::numeric,0)*coalesce(nullif(x->>'count','')::numeric,0)),0),
      min(x->>'batch')
    into v_items, v_amount, v_batch
    from jsonb_array_elements(v_row.group_data) x
    where x->>'id' = any(v_ids)
      and lower(btrim(coalesce(x->>'cn',''))) = v_cn
      and coalesce(x->>'paidStatus','') <> '已交'
      and coalesce(x->>'batch','') = coalesce(p_payload->>'batch','');
    if jsonb_array_length(v_items) <> array_length(v_ids,1) then raise exception '所选商品已变化，请重新查询'; end if;
    if abs(v_amount - coalesce((p_payload->>'amount')::numeric, -1)) > 0.01 then raise exception '金额已变化，请重新查询'; end if;
    begin v_reqs := coalesce((v_img->>'__PAYMENT_REQS__')::jsonb,'[]'::jsonb); exception when others then v_reqs := '[]'::jsonb; end;
    if exists(
      select 1 from jsonb_array_elements(v_reqs) r
      cross join lateral jsonb_array_elements_text(coalesce(r->'items','[]'::jsonb)) old_id
      where lower(btrim(coalesce(r->>'cn',''))) = v_cn
        and coalesce(r->>'status','') = '待审核'
        and old_id = any(v_ids)
    ) then raise exception '部分商品已有待审核的交肾申请'; end if;
    v_new_id := coalesce(nullif(p_payload->>'id',''), gen_random_uuid()::text);
    v_req := jsonb_build_object('id',v_new_id,'cn',btrim(p_cn),'batch',v_batch,'items',to_jsonb(v_ids),'amount',v_amount,'proofImg',p_payload->>'proofImg','remark',left(coalesce(p_payload->>'remark',''),1000),'status','待审核','time',extract(epoch from clock_timestamp())*1000);
    v_img := jsonb_set(v_img,'{__PAYMENT_REQS__}',to_jsonb((v_reqs || jsonb_build_array(v_req))::text),true);
  elsif p_action = 'shipping_submit' then
    select array_agg(value) into v_ids from jsonb_array_elements_text(coalesce(p_payload->'items','[]'::jsonb));
    if coalesce(array_length(v_ids,1),0) = 0 or array_length(v_ids,1) > 200 then raise exception '商品选择无效'; end if;
    if length(btrim(coalesce(p_payload->>'address',''))) < 5 or length(p_payload->>'address') > 1000 then raise exception '请填写有效的收件地址'; end if;
    if coalesce(p_payload->>'isPaid','') not in ('是','否') then raise exception '邮费状态无效'; end if;
    if length(coalesce(p_payload->>'buyerProofImg','')) > 8000000 then raise exception '邮费凭证图片过大'; end if;
    select coalesce(jsonb_agg(x), '[]'::jsonb), min(coalesce(x->>'location','默认未分配仓库'))
    into v_items, v_loc
    from jsonb_array_elements(v_row.group_data) x
    where x->>'id' = any(v_ids)
      and lower(btrim(coalesce(x->>'cn',''))) = v_cn
      and coalesce(x->>'status','') = '已到货'
      and coalesce(x->>'paidStatus','') = '已交';
    if jsonb_array_length(v_items) <> array_length(v_ids,1) then raise exception '所选商品状态已变化，请重新查询'; end if;
    if exists(select 1 from jsonb_array_elements(v_items) x where coalesce(x->>'location','默认未分配仓库') <> v_loc) then raise exception '不同仓库不能合并申请'; end if;
    begin v_reqs := coalesce((v_img->>'__SHIPPING_REQS__')::jsonb,'[]'::jsonb); exception when others then v_reqs := '[]'::jsonb; end;
    if exists(select 1 from jsonb_array_elements(v_reqs) r cross join lateral jsonb_array_elements_text(coalesce(r->'items','[]'::jsonb)) rid where lower(btrim(coalesce(r->>'cn',''))) = v_cn and rid = any(v_ids) and coalesce(r->>'status','') <> '已排发') then raise exception '部分商品已有排发申请'; end if;
    v_new_id := coalesce(nullif(p_payload->>'id',''), gen_random_uuid()::text);
    v_req := jsonb_build_object('id',v_new_id,'cn',btrim(p_cn),'items',to_jsonb(v_ids),'address',btrim(p_payload->>'address'),'express',left(coalesce(p_payload->>'express',''),200),'isPaid',p_payload->>'isPaid','status','处理中','trackingNo','','remark','','time',extract(epoch from clock_timestamp())*1000,'buyerProofImg',p_payload->>'buyerProofImg');
    v_img := jsonb_set(v_img,'{__SHIPPING_REQS__}',to_jsonb((v_reqs || jsonb_build_array(v_req))::text),true);
  elsif p_action = 'shipping_cancel' then
    begin v_reqs := coalesce((v_img->>'__SHIPPING_REQS__')::jsonb,'[]'::jsonb); exception when others then v_reqs := '[]'::jsonb; end;
    if not exists(select 1 from jsonb_array_elements(v_reqs) r where r->>'id'=p_payload->>'id' and lower(btrim(coalesce(r->>'cn',''))) = v_cn and coalesce(r->>'status','') <> '已排发') then raise exception '申请不存在或已处理'; end if;
    select coalesce(jsonb_agg(r),'[]'::jsonb) into v_reqs from jsonb_array_elements(v_reqs) r where not (r->>'id'=p_payload->>'id' and lower(btrim(coalesce(r->>'cn',''))) = v_cn);
    v_img := jsonb_set(v_img,'{__SHIPPING_REQS__}',to_jsonb(v_reqs::text),true);
  elsif p_action = 'shipping_feedback' then
    if coalesce(p_payload->>'status','') not in ('未查看','已查看，无问题','已查看，有问题') then raise exception '反馈状态无效'; end if;
    begin v_reqs := coalesce((v_img->>'__SHIPPING_REQS__')::jsonb,'[]'::jsonb); exception when others then v_reqs := '[]'::jsonb; end;
    select coalesce(jsonb_agg(case when r->>'id'=p_payload->>'id' and lower(btrim(coalesce(r->>'cn',''))) = v_cn then
      r || jsonb_build_object('buyerFeedbackStatus',p_payload->>'status','buyerFeedbackRemark',left(coalesce(p_payload->>'remark',''),1000))
      else r end),'[]'::jsonb) into v_reqs from jsonb_array_elements(v_reqs) r;
    if not exists(select 1 from jsonb_array_elements(v_reqs) r where r->>'id'=p_payload->>'id' and lower(btrim(coalesce(r->>'cn',''))) = v_cn) then raise exception '申请不存在'; end if;
    v_img := jsonb_set(v_img,'{__SHIPPING_REQS__}',to_jsonb(v_reqs::text),true);
  else raise exception '未知操作';
  end if;
  update public.leader_data set image_data=v_img, updated_at=now() where user_id=v_row.user_id;
  return jsonb_build_object('success',true);
end;
$function$


CREATE OR REPLACE FUNCTION private._buyer_rank(p_key text, p_cn text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_result jsonb;
begin
  with items as (
    select lower(btrim(coalesce(x->>'cn',''))) cn,
           coalesce(nullif(x->>'count','')::numeric,0) qty,
           coalesce(nullif(x->>'price','')::numeric,0) price
    from public.leader_data d cross join lateral jsonb_array_elements(d.group_data) x
    where d.query_key = p_key
      and lower(btrim(coalesce(x->>'cn',''))) not like '%代排%'
      and lower(btrim(coalesce(x->>'cn',''))) not like '%代发%'
  ), stats as (
    select cn, sum(qty) cnt, sum(qty*price) amount from items group by cn
  ), mine as (
    select * from stats where cn = lower(btrim(coalesce(p_cn,'')))
  )
  select jsonb_build_object(
      'count', mine.cnt, 'amount', mine.amount,
      'count_rank', 1 + (select count(*) from stats s where s.cnt > mine.cnt),
      'amount_rank', 1 + (select count(*) from stats s where s.amount > mine.amount),
      'total_buyers', (select count(*) from stats)
    ) into v_result from mine;
  return v_result;
end;
$function$


CREATE OR REPLACE FUNCTION private._leader_manage_shipping_request(p_action text, p_req_id text, p_field text DEFAULT NULL::text, p_value text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 v_uid uuid := auth.uid();
 v_row public.leader_data%rowtype;
 v_img jsonb;
 v_reqs jsonb;
 v_req jsonb;
 v_group jsonb;
 v_ids jsonb;
begin
 if v_uid is null then raise exception '需要登录'; end if;
 select * into v_row from public.leader_data where user_id=v_uid for update;
 if not found then raise exception '团队数据不存在'; end if;
 v_img:=v_row.image_data;
 begin v_reqs:=coalesce((v_img->>'__SHIPPING_REQS__')::jsonb,'[]'::jsonb); exception when others then v_reqs:='[]'::jsonb; end;
 select r into v_req from jsonb_array_elements(v_reqs) r where r->>'id'=p_req_id limit 1;
 if v_req is null then raise exception '排发申请不存在或已被撤销'; end if;
 if p_action='delete' then
   select coalesce(jsonb_agg(r),'[]'::jsonb) into v_reqs from jsonb_array_elements(v_reqs) r where r->>'id'<>p_req_id;
 elsif p_action='update' then
   if p_field not in ('status','trackingNo','remark','proofImg') then raise exception '不允许修改该字段'; end if;
   if p_field='status' and p_value not in ('处理中','需补邮','已排发') then raise exception '排发状态无效'; end if;
   if p_field in ('trackingNo','remark') and length(coalesce(p_value,''))>500 then raise exception '输入内容过长'; end if;
   select coalesce(jsonb_agg(case when r->>'id'=p_req_id then r || jsonb_build_object(p_field,p_value) else r end),'[]'::jsonb) into v_reqs from jsonb_array_elements(v_reqs) r;
   if p_field='status' then
     v_ids:=coalesce(v_req->'items','[]'::jsonb);
     select coalesce(jsonb_agg(case when x->>'id' in (select jsonb_array_elements_text(v_ids)) then
       x || jsonb_build_object('status',case when p_value='已排发' then '已排发' else '已到货' end)
       else x end),'[]'::jsonb)
     into v_group from jsonb_array_elements(v_row.group_data) x;
     update public.leader_data set group_data=v_group, image_data=jsonb_set(v_img,'{__SHIPPING_REQS__}',to_jsonb(v_reqs::text),true),revision=revision+1,updated_at=now() where user_id=v_uid;
     return jsonb_build_object('success',true);
   end if;
 else raise exception '未知操作'; end if;
 update public.leader_data set image_data=jsonb_set(v_img,'{__SHIPPING_REQS__}',to_jsonb(v_reqs::text),true),revision=revision+1,updated_at=now() where user_id=v_uid;
 return jsonb_build_object('success',true);
end;
$function$


CREATE OR REPLACE FUNCTION private._leader_save_data(p_group_data jsonb, p_image_data jsonb, p_save_group boolean DEFAULT true, p_save_image boolean DEFAULT true, p_expected_revision bigint DEFAULT NULL::bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid uuid := auth.uid();
  v_row public.leader_data%rowtype;
  v_img jsonb;
  v_existing jsonb;
  v_incoming jsonb;
  v_merged jsonb;
  v_key text;
begin
  if v_uid is null then raise exception '需要登录后才能保存'; end if;
  if p_save_group and (p_group_data is null or jsonb_typeof(p_group_data) <> 'array') then raise exception '订单数据格式无效'; end if;
  if p_save_image and (p_image_data is null or jsonb_typeof(p_image_data) <> 'object') then raise exception '图片数据格式无效'; end if;
  select * into v_row from public.leader_data where user_id=v_uid for update;
  if not found then raise exception '团队数据不存在'; end if;
  if p_expected_revision is not null and v_row.revision <> p_expected_revision then
    raise exception '数据已在其他页面更新，请先刷新再保存';
  end if;
  v_img := case when p_save_image then p_image_data else v_row.image_data end;
  if p_save_image then
    foreach v_key in array array['__PAYMENT_REQS__','__SHIPPING_REQS__'] loop
      begin v_existing := coalesce((v_row.image_data->>v_key)::jsonb,'[]'::jsonb); exception when others then v_existing := '[]'::jsonb; end;
      begin v_incoming := coalesce((v_img->>v_key)::jsonb,'[]'::jsonb); exception when others then v_incoming := '[]'::jsonb; end;
      select coalesce(jsonb_agg(x),'[]'::jsonb) into v_merged
      from (
        select value x from jsonb_array_elements(v_incoming)
        union all
        select e.value from jsonb_array_elements(v_existing) e
        where not exists (
          select 1 from jsonb_array_elements(v_incoming) i
          where i.value->>'id' = e.value->>'id'
        )
      ) q;
      v_img := jsonb_set(v_img, array[v_key], to_jsonb(v_merged::text), true);
    end loop;
  end if;
  update public.leader_data
  set group_data = case when p_save_group then p_group_data else group_data end,
      image_data = case when p_save_image then v_img else image_data end,
      revision = revision + 1,
      updated_at = now()
  where user_id = v_uid
  returning revision into v_row.revision;
  return jsonb_build_object('success',true,'revision',v_row.revision);
end;
$function$


CREATE OR REPLACE FUNCTION public.buyer_portal_read(p_key text, p_cn text)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ select private._buyer_portal_read(p_key,p_cn); $function$


CREATE OR REPLACE FUNCTION public.buyer_portal_write(p_action text, p_key text, p_cn text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ select private._buyer_portal_write(p_action,p_key,p_cn,p_payload); $function$


CREATE OR REPLACE FUNCTION public.buyer_rank_read(p_key text, p_cn text)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ select private._buyer_rank(p_key,p_cn); $function$


CREATE OR REPLACE FUNCTION private._leader_manage_payment_request(p_action text, p_req_id text, p_remark text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 v_uid uuid:=auth.uid();
 v_row public.leader_data%rowtype;
 v_img jsonb;
 v_reqs jsonb;
 v_req jsonb;
 v_ids jsonb;
 v_group jsonb;
begin
 if v_uid is null then raise exception '需要登录'; end if;
 select * into v_row from public.leader_data where user_id=v_uid for update;
 if not found then raise exception '团队数据不存在'; end if;
 v_img:=v_row.image_data;
 begin v_reqs:=coalesce((v_img->>'__PAYMENT_REQS__')::jsonb,'[]'::jsonb); exception when others then v_reqs:='[]'::jsonb; end;
 select r into v_req from jsonb_array_elements(v_reqs) r where r->>'id'=p_req_id limit 1;
 if v_req is null then raise exception '交肾申请不存在或已被删除'; end if;
 if p_action='approve' then
   if coalesce(v_req->>'status','')<>'待审核' then raise exception '该申请已处理'; end if;
   v_ids:=coalesce(v_req->'items','[]'::jsonb);
   select coalesce(jsonb_agg(case when x->>'id' in (select jsonb_array_elements_text(v_ids)) then x || jsonb_build_object('paidStatus','已交') else x end),'[]'::jsonb)
   into v_group from jsonb_array_elements(v_row.group_data) x;
   select coalesce(jsonb_agg(case when r->>'id'=p_req_id then r || jsonb_build_object('status','审核通过') else r end),'[]'::jsonb)
   into v_reqs from jsonb_array_elements(v_reqs) r;
   update public.leader_data set group_data=v_group,image_data=jsonb_set(v_img,'{__PAYMENT_REQS__}',to_jsonb(v_reqs::text),true),revision=revision+1,updated_at=now() where user_id=v_uid;
 elsif p_action='reject' then
   if coalesce(v_req->>'status','')<>'待审核' then raise exception '该申请已处理'; end if;
   select coalesce(jsonb_agg(case when r->>'id'=p_req_id then r || jsonb_build_object('status','被驳回','remark',left(coalesce(p_remark,''),1000)) else r end),'[]'::jsonb)
   into v_reqs from jsonb_array_elements(v_reqs) r;
   update public.leader_data set image_data=jsonb_set(v_img,'{__PAYMENT_REQS__}',to_jsonb(v_reqs::text),true),revision=revision+1,updated_at=now() where user_id=v_uid;
 elsif p_action='delete' then
   select coalesce(jsonb_agg(r),'[]'::jsonb) into v_reqs from jsonb_array_elements(v_reqs) r where r->>'id'<>p_req_id;
   update public.leader_data set image_data=jsonb_set(v_img,'{__PAYMENT_REQS__}',to_jsonb(v_reqs::text),true),revision=revision+1,updated_at=now() where user_id=v_uid;
 else raise exception '未知操作'; end if;
 return jsonb_build_object('success',true);
end;
$function$


CREATE OR REPLACE FUNCTION public.leader_manage_payment_request(p_action text, p_req_id text, p_remark text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ select private._leader_manage_payment_request(p_action,p_req_id,p_remark); $function$


CREATE OR REPLACE FUNCTION public.leader_manage_shipping_request(p_action text, p_req_id text, p_field text DEFAULT NULL::text, p_value text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ select private._leader_manage_shipping_request(p_action,p_req_id,p_field,p_value); $function$


CREATE OR REPLACE FUNCTION public.leader_save_data(p_group_data jsonb, p_image_data jsonb, p_save_group boolean DEFAULT true, p_save_image boolean DEFAULT true, p_expected_revision bigint DEFAULT NULL::bigint)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ select private._leader_save_data(p_group_data,p_image_data,p_save_group,p_save_image,p_expected_revision); $function$


revoke execute on function private._buyer_portal_read(text,text) from public;
revoke execute on function private._buyer_rank(text,text) from public;
revoke execute on function private._buyer_portal_write(text,text,text,jsonb) from public;
revoke execute on function private._leader_save_data(jsonb,jsonb,boolean,boolean,bigint) from public, anon;
revoke execute on function private._leader_manage_shipping_request(text,text,text,text) from public, anon;
grant execute on function private._buyer_portal_read(text,text) to anon, authenticated;
grant execute on function private._buyer_rank(text,text) to anon, authenticated;
grant execute on function private._buyer_portal_write(text,text,text,jsonb) to anon, authenticated;
grant execute on function private._leader_save_data(jsonb,jsonb,boolean,boolean,bigint) to authenticated;
grant execute on function private._leader_manage_shipping_request(text,text,text,text) to authenticated;
revoke execute on function public.buyer_portal_read(text,text) from public;
revoke execute on function public.buyer_rank_read(text,text) from public;
revoke execute on function public.buyer_portal_write(text,text,text,jsonb) from public;
revoke execute on function public.leader_save_data(jsonb,jsonb,boolean,boolean,bigint) from public, anon;
revoke execute on function public.leader_manage_shipping_request(text,text,text,text) from public, anon;
grant execute on function public.buyer_portal_read(text,text) to anon, authenticated;
grant execute on function public.buyer_rank_read(text,text) to anon, authenticated;
grant execute on function public.buyer_portal_write(text,text,text,jsonb) to anon, authenticated;
grant execute on function public.leader_save_data(jsonb,jsonb,boolean,boolean,bigint) to authenticated;
grant execute on function public.leader_manage_shipping_request(text,text,text,text) to authenticated;
