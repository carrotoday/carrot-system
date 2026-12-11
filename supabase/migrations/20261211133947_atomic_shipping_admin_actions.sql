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


CREATE OR REPLACE FUNCTION public.leader_manage_shipping_request(p_action text, p_req_id text, p_field text DEFAULT NULL::text, p_value text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ select private._leader_manage_shipping_request(p_action,p_req_id,p_field,p_value); $function$


revoke execute on function private._leader_manage_shipping_request(text,text,text,text) from public, anon;
grant execute on function private._leader_manage_shipping_request(text,text,text,text) to authenticated;
revoke execute on function public.leader_manage_shipping_request(text,text,text,text) from public, anon;
grant execute on function public.leader_manage_shipping_request(text,text,text,text) to authenticated;
