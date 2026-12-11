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
 if v_req is null or coalesce(v_req->>'status','')='已删除' then raise exception '排发申请不存在或已被删除'; end if;
 if p_action='delete' then
   select coalesce(jsonb_agg(case when r->>'id'=p_req_id then r || jsonb_build_object('status','已删除','deletedAt',extract(epoch from clock_timestamp())*1000) else r end),'[]'::jsonb) into v_reqs from jsonb_array_elements(v_reqs) r;
 elsif p_action='update' then
   if p_field not in ('status','trackingNo','remark','proofImg') then raise exception '不允许修改该字段'; end if;
   if p_field='status' and p_value not in ('处理中','需补邮','已排发') then raise exception '排发状态无效'; end if;
   if p_field in ('trackingNo','remark') and length(coalesce(p_value,''))>500 then raise exception '输入内容过长'; end if;
   select coalesce(jsonb_agg(case when r->>'id'=p_req_id then r || jsonb_build_object(p_field,p_value) else r end),'[]'::jsonb) into v_reqs from jsonb_array_elements(v_reqs) r;
   if p_field='status' then
     v_ids:=coalesce(v_req->'items','[]'::jsonb);
     select coalesce(jsonb_agg(case when x->>'id' in (select jsonb_array_elements_text(v_ids)) then x || jsonb_build_object('status',case when p_value='已排发' then '已排发' else '已到货' end) else x end),'[]'::jsonb) into v_group from jsonb_array_elements(v_row.group_data) x;
     update public.leader_data set group_data=v_group,image_data=jsonb_set(v_img,'{__SHIPPING_REQS__}',to_jsonb(v_reqs::text),true),revision=revision+1,updated_at=now() where user_id=v_uid;
     return jsonb_build_object('success',true);
   end if;
 else raise exception '未知操作'; end if;
 update public.leader_data set image_data=jsonb_set(v_img,'{__SHIPPING_REQS__}',to_jsonb(v_reqs::text),true),revision=revision+1,updated_at=now() where user_id=v_uid;
 return jsonb_build_object('success',true);
end;
$function$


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
  select coalesce(jsonb_agg(x), '[]'::jsonb) into v_items from jsonb_array_elements(v_row.group_data) x where lower(btrim(coalesce(x->>'cn',''))) = v_cn;
  for v_item in select value from jsonb_array_elements(v_items) loop
    v_key := coalesce(v_item->>'batch','') || '|' || coalesce(v_item->>'category','') || '|' || coalesce(v_item->>'character','');
    if v_row.image_data ? v_key then v_images := v_images || jsonb_build_object(v_key, v_row.image_data->v_key); end if;
  end loop;
  if v_row.image_data ? '__PAYMENT_REQS__' then
    begin select coalesce(jsonb_agg(x), '[]'::jsonb) into v_payment from jsonb_array_elements((v_row.image_data->>'__PAYMENT_REQS__')::jsonb) x where lower(btrim(coalesce(x->>'cn',''))) = v_cn and coalesce(x->>'status','') <> '已删除';
    exception when others then v_payment := '[]'::jsonb; end;
  end if;
  if v_row.image_data ? '__SHIPPING_REQS__' then
    begin select coalesce(jsonb_agg(x), '[]'::jsonb) into v_shipping from jsonb_array_elements((v_row.image_data->>'__SHIPPING_REQS__')::jsonb) x where lower(btrim(coalesce(x->>'cn',''))) = v_cn and coalesce(x->>'status','') <> '已删除';
    exception when others then v_shipping := '[]'::jsonb; end;
  end if;
  return jsonb_build_object('items',v_items,'images',v_images,'payment_reqs',v_payment,'shipping_reqs',v_shipping,
    'payment_settings',coalesce((v_row.image_data->>'__PAYMENT_SETTINGS__')::jsonb,'{}'::jsonb),
    'location_settings',coalesce((v_row.image_data->>'__LOCATION_SETTINGS__')::jsonb,'{}'::jsonb));
end;
$function$


revoke execute on function private._leader_manage_shipping_request(text,text,text,text) from public, anon; grant execute on function private._leader_manage_shipping_request(text,text,text,text) to authenticated;
revoke execute on function private._buyer_portal_read(text,text) from public; grant execute on function private._buyer_portal_read(text,text) to anon, authenticated;
