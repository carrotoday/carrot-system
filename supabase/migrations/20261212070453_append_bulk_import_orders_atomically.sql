CREATE OR REPLACE FUNCTION private._leader_import_orders(p_new_records jsonb,p_expected_revision bigint DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_uid uuid := auth.uid(); v_row public.leader_data%rowtype; v_added jsonb; v_added_count integer; v_total_count integer;
BEGIN
 IF v_uid IS NULL THEN RAISE EXCEPTION '需要登录后才能导入'; END IF;
 IF p_new_records IS NULL OR jsonb_typeof(p_new_records) <> 'array' THEN RAISE EXCEPTION '导入数据格式无效'; END IF;
 IF jsonb_array_length(p_new_records) < 1 OR jsonb_array_length(p_new_records) > 5000 THEN RAISE EXCEPTION '单次导入数量必须在 1 到 5000 条之间'; END IF;
 SELECT * INTO v_row FROM public.leader_data WHERE user_id=v_uid FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION '团队数据不存在'; END IF;
 IF p_expected_revision IS NOT NULL AND v_row.revision <> p_expected_revision THEN RAISE EXCEPTION '数据已在其他页面更新，请先刷新再导入'; END IF;
 SELECT COALESCE(jsonb_agg(n.value),'[]'::jsonb) INTO v_added
 FROM jsonb_array_elements(p_new_records) n(value)
 WHERE COALESCE(n.value->>'id','') <> ''
 AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_row.group_data) old(value) WHERE old.value->>'id'=n.value->>'id');
 v_added_count := jsonb_array_length(v_added);
 IF v_added_count = 0 THEN RAISE EXCEPTION '导入记录均已存在或缺少唯一 ID'; END IF;
 UPDATE public.leader_data SET group_data=v_row.group_data || v_added, revision=revision+1, updated_at=now()
 WHERE user_id=v_uid RETURNING revision,jsonb_array_length(group_data) INTO v_row.revision,v_total_count;
 RETURN jsonb_build_object('success',true,'inserted_count',v_added_count,'total_count',v_total_count,'revision',v_row.revision);
END;
$function$;
CREATE OR REPLACE FUNCTION public.leader_import_orders(p_new_records jsonb,p_expected_revision bigint DEFAULT NULL)
RETURNS jsonb LANGUAGE sql SET search_path TO ''
AS $function$ SELECT private._leader_import_orders(p_new_records,p_expected_revision); $function$;
REVOKE EXECUTE ON FUNCTION private._leader_import_orders(jsonb,bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION private._leader_import_orders(jsonb,bigint) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.leader_import_orders(jsonb,bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.leader_import_orders(jsonb,bigint) TO authenticated;
