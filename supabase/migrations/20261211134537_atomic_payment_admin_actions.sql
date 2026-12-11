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


revoke execute on function private._leader_manage_payment_request(text,text,text) from public, anon;
grant execute on function private._leader_manage_payment_request(text,text,text) to authenticated;
revoke execute on function public.leader_manage_payment_request(text,text,text) from public, anon;
grant execute on function public.leader_manage_payment_request(text,text,text) to authenticated;
