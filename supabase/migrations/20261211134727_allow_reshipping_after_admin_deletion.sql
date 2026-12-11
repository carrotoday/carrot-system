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
    if exists(select 1 from jsonb_array_elements(v_reqs) r cross join lateral jsonb_array_elements_text(coalesce(r->'items','[]'::jsonb)) old_id where lower(btrim(coalesce(r->>'cn',''))) = v_cn and coalesce(r->>'status','') = '待审核' and old_id = any(v_ids)) then raise exception '部分商品已有待审核的交肾申请'; end if;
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
    where x->>'id' = any(v_ids) and lower(btrim(coalesce(x->>'cn',''))) = v_cn and coalesce(x->>'status','') = '已到货' and coalesce(x->>'paidStatus','') = '已交';
    if jsonb_array_length(v_items) <> array_length(v_ids,1) then raise exception '所选商品状态已变化，请重新查询'; end if;
    if exists(select 1 from jsonb_array_elements(v_items) x where coalesce(x->>'location','默认未分配仓库') <> v_loc) then raise exception '不同仓库不能合并申请'; end if;
    begin v_reqs := coalesce((v_img->>'__SHIPPING_REQS__')::jsonb,'[]'::jsonb); exception when others then v_reqs := '[]'::jsonb; end;
    if exists(select 1 from jsonb_array_elements(v_reqs) r cross join lateral jsonb_array_elements_text(coalesce(r->'items','[]'::jsonb)) rid where lower(btrim(coalesce(r->>'cn',''))) = v_cn and rid = any(v_ids) and coalesce(r->>'status','') not in ('已排发','已撤销','已删除')) then raise exception '部分商品已有排发申请'; end if;
    v_new_id := coalesce(nullif(p_payload->>'id',''), gen_random_uuid()::text);
    v_req := jsonb_build_object('id',v_new_id,'cn',btrim(p_cn),'items',to_jsonb(v_ids),'address',btrim(p_payload->>'address'),'express',left(coalesce(p_payload->>'express',''),200),'isPaid',p_payload->>'isPaid','status','处理中','trackingNo','','remark','','time',extract(epoch from clock_timestamp())*1000,'buyerProofImg',p_payload->>'buyerProofImg');
    v_img := jsonb_set(v_img,'{__SHIPPING_REQS__}',to_jsonb((v_reqs || jsonb_build_array(v_req))::text),true);
  elsif p_action = 'shipping_cancel' then
    begin v_reqs := coalesce((v_img->>'__SHIPPING_REQS__')::jsonb,'[]'::jsonb); exception when others then v_reqs := '[]'::jsonb; end;
    if not exists(select 1 from jsonb_array_elements(v_reqs) r where r->>'id'=p_payload->>'id' and lower(btrim(coalesce(r->>'cn',''))) = v_cn and coalesce(r->>'status','') not in ('已排发','已撤销')) then raise exception '申请不存在或已处理'; end if;
    select coalesce(jsonb_agg(case when r->>'id'=p_payload->>'id' and lower(btrim(coalesce(r->>'cn',''))) = v_cn then r || jsonb_build_object('status','已撤销','buyerCancelledAt',extract(epoch from clock_timestamp())*1000) else r end),'[]'::jsonb)
    into v_reqs from jsonb_array_elements(v_reqs) r;
    v_img := jsonb_set(v_img,'{__SHIPPING_REQS__}',to_jsonb(v_reqs::text),true);
  elsif p_action = 'shipping_feedback' then
    if coalesce(p_payload->>'status','') not in ('未查看','已查看，无问题','已查看，有问题') then raise exception '反馈状态无效'; end if;
    begin v_reqs := coalesce((v_img->>'__SHIPPING_REQS__')::jsonb,'[]'::jsonb); exception when others then v_reqs := '[]'::jsonb; end;
    select coalesce(jsonb_agg(case when r->>'id'=p_payload->>'id' and lower(btrim(coalesce(r->>'cn',''))) = v_cn then r || jsonb_build_object('buyerFeedbackStatus',p_payload->>'status','buyerFeedbackRemark',left(coalesce(p_payload->>'remark',''),1000)) else r end),'[]'::jsonb) into v_reqs from jsonb_array_elements(v_reqs) r;
    if not exists(select 1 from jsonb_array_elements(v_reqs) r where r->>'id'=p_payload->>'id' and lower(btrim(coalesce(r->>'cn',''))) = v_cn) then raise exception '申请不存在'; end if;
    v_img := jsonb_set(v_img,'{__SHIPPING_REQS__}',to_jsonb(v_reqs::text),true);
  else raise exception '未知操作';
  end if;
  update public.leader_data set image_data=v_img, updated_at=now() where user_id=v_row.user_id;
  return jsonb_build_object('success',true);
end;
$function$


revoke execute on function private._buyer_portal_write(text,text,text,jsonb) from public; grant execute on function private._buyer_portal_write(text,text,text,jsonb) to anon, authenticated;
