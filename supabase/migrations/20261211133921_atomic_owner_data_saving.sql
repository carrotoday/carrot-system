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


CREATE OR REPLACE FUNCTION public.leader_save_data(p_group_data jsonb, p_image_data jsonb, p_save_group boolean DEFAULT true, p_save_image boolean DEFAULT true, p_expected_revision bigint DEFAULT NULL::bigint)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ select private._leader_save_data(p_group_data,p_image_data,p_save_group,p_save_image,p_expected_revision); $function$


revoke execute on function private._leader_save_data(jsonb,jsonb,boolean,boolean,bigint) from public, anon;
grant execute on function private._leader_save_data(jsonb,jsonb,boolean,boolean,bigint) to authenticated;
revoke execute on function public.leader_save_data(jsonb,jsonb,boolean,boolean,bigint) from public, anon;
grant execute on function public.leader_save_data(jsonb,jsonb,boolean,boolean,bigint) to authenticated;
