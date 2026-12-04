-- V004 校验：切换前的门禁
-- 与 PG/CH 的 verify 对齐，但校验对象是语义层：
--   物理镜像行数、dataset 结构镜像、chart 定义镜像、看板绑定完整性、映射孤儿对象。

CREATE OR REPLACE FUNCTION bluegreen.ss_dashboard_chart_ids(p_position text)
RETURNS integer[] LANGUAGE sql AS $$
    SELECT coalesce(array_agg(DISTINCT (m[1])::integer), '{}'::integer[])
    FROM regexp_matches(coalesce(p_position, ''), '"chartId"\s*:\s*(\d+)', 'g') AS m;
$$;

CREATE OR REPLACE FUNCTION bluegreen.ss_verify()
RETURNS TABLE (check_name text, passed boolean, detail text)
LANGUAGE plpgsql AS $$
DECLARE
    v_target      record;
    v_dash        record;
    v_blue_ds     integer;
    v_green_ds    integer;
    v_blue_rows   bigint;
    v_green_rows  bigint;
    v_total       integer;
    v_bad         integer;
    v_missing     integer;
    v_details     text;
    v_chart_ids   integer[];
    v_id          integer;
BEGIN
    -- 1. 物理镜像：blue / green 行数一致
    v_total := 0;
    v_bad := 0;
    v_details := '';
    FOR v_target IN SELECT * FROM bluegreen.ss_targets ORDER BY id LOOP
        v_total := v_total + 1;
        IF NOT bluegreen.ss_physical_exists(v_target.green_schema, v_target.green_table) THEN
            v_bad := v_bad + 1;
            v_details := v_details || format('%s.%s 缺少 green 表；', v_target.blue_schema, v_target.blue_table);
            CONTINUE;
        END IF;
        EXECUTE format('SELECT count(*) FROM %I.%I', v_target.blue_schema, v_target.blue_table) INTO v_blue_rows;
        EXECUTE format('SELECT count(*) FROM %I.%I', v_target.green_schema, v_target.green_table) INTO v_green_rows;
        IF v_blue_rows <> v_green_rows THEN
            v_bad := v_bad + 1;
            v_details := v_details || format('%s blue=%s green=%s；',
                v_target.blue_table, v_blue_rows, v_green_rows);
        END IF;
    END LOOP;

    check_name := 'physical_rows';
    passed := v_bad = 0;
    detail := CASE WHEN v_bad = 0 THEN format('%s 组表行数一致', v_total) ELSE v_details END;
    RETURN NEXT;

    -- 2. dataset 结构镜像（仅 shadow 目标需要 green dataset）
    v_total := 0;
    v_bad := 0;
    v_details := '';
    FOR v_target IN SELECT * FROM bluegreen.ss_targets ORDER BY id LOOP
        CONTINUE WHEN bluegreen.ss_target_mode(v_target.id) <> 'shadow';

        v_total := v_total + 1;
        v_blue_ds := bluegreen.ss_blue_dataset_id(
            v_target.database_name, v_target.blue_schema, v_target.blue_table);
        SELECT p.green_id INTO v_green_ds
        FROM bluegreen.ss_plan AS p
        WHERE p.kind = 'dataset' AND p.blue_id = v_blue_ds;

        IF v_green_ds IS NULL OR NOT EXISTS (SELECT 1 FROM public.tables WHERE id = v_green_ds) THEN
            v_bad := v_bad + 1;
            v_details := v_details || format('%s 缺少影子 dataset；', v_target.blue_table);
            CONTINUE;
        END IF;

        SELECT count(*) INTO v_missing
        FROM public.table_columns AS bc
        WHERE bc.table_id = v_blue_ds
          AND coalesce(bc.is_active, true)
          AND NOT EXISTS (
              SELECT 1
              FROM public.table_columns AS gc
              WHERE gc.table_id = v_green_ds
                AND gc.column_name = coalesce(
                    (SELECT r.green_column FROM bluegreen.ss_column_renames AS r
                     WHERE r.target_id = v_target.id AND r.blue_column = bc.column_name),
                    bc.column_name));

        IF v_missing > 0 THEN
            v_bad := v_bad + 1;
            v_details := v_details || format('%s 影子 dataset 缺 %s 列；', v_target.blue_table, v_missing);
        END IF;
    END LOOP;

    check_name := 'dataset_mirror';
    passed := v_bad = 0;
    detail := CASE WHEN v_bad = 0 THEN format('%s 个 shadow dataset 结构完整', v_total) ELSE v_details END;
    RETURN NEXT;

    -- 3. chart 定义镜像：影子 chart 的 params 必须等于按改名清单改写后的 blue params
    v_total := 0;
    v_bad := 0;
    v_details := '';
    FOR v_target IN SELECT * FROM bluegreen.ss_targets ORDER BY id LOOP
        CONTINUE WHEN bluegreen.ss_target_mode(v_target.id) <> 'shadow';

        v_blue_ds := bluegreen.ss_blue_dataset_id(
            v_target.database_name, v_target.blue_schema, v_target.blue_table);
        v_green_ds := (SELECT p.green_id FROM bluegreen.ss_plan AS p
                       WHERE p.kind = 'dataset' AND p.blue_id = v_blue_ds);

        SELECT count(*) INTO v_total FROM public.slices AS s WHERE s.datasource_id = v_blue_ds;

        SELECT count(*) INTO v_missing
        FROM public.slices AS s
        WHERE s.datasource_id = v_blue_ds
          AND NOT EXISTS (
              SELECT 1
              FROM bluegreen.ss_plan AS p
              JOIN public.slices AS g ON g.id = p.green_id
              WHERE p.kind = 'chart'
                AND p.blue_id = s.id
                AND g.datasource_id IS NOT DISTINCT FROM v_green_ds
                AND coalesce(g.params, '') = coalesce(bluegreen.ss_rewrite_text(s.params, v_target.id), ''));

        IF v_missing > 0 THEN
            v_bad := v_bad + v_missing;
            v_details := v_details || format('%s 有 %s 个 chart 没有匹配的影子定义；',
                v_target.blue_table, v_missing);
        END IF;
    END LOOP;

    check_name := 'chart_mirror';
    passed := v_bad = 0;
    detail := CASE WHEN v_bad = 0 THEN format('%s 个 chart 定义已镜像', v_total) ELSE v_details END;
    RETURN NEXT;

    -- 4. 看板绑定：布局中引用的 chart 必须存在，且被跟踪的 chart 必须有影子
    v_total := 0;
    v_bad := 0;
    v_details := '';
    FOR v_dash IN
        SELECT d.id, d.dashboard_title, d.position_json
        FROM public.dashboards AS d
        WHERE d.id IN (SELECT dashboard_id FROM bluegreen.ss_dashboard_layouts)
           OR EXISTS (
               SELECT 1
               FROM public.dashboard_slices AS ds
               JOIN bluegreen.ss_plan AS p
                 ON p.kind = 'chart' AND (p.blue_id = ds.slice_id OR p.green_id = ds.slice_id)
               WHERE ds.dashboard_id = d.id)
        ORDER BY d.id
    LOOP
        v_total := v_total + 1;
        v_chart_ids := bluegreen.ss_dashboard_chart_ids(v_dash.position_json);

        SELECT count(*) INTO v_missing
        FROM unnest(v_chart_ids) AS x(id)
        WHERE NOT EXISTS (SELECT 1 FROM public.slices AS s WHERE s.id = x.id);
        IF v_missing > 0 THEN
            v_bad := v_bad + 1;
            v_details := v_details || format('%s 有 %s 个 chart 引用已失效；',
                v_dash.dashboard_title, v_missing);
        END IF;

        SELECT count(*) INTO v_missing
        FROM unnest(v_chart_ids) AS x(id)
        JOIN bluegreen.ss_plan AS p ON p.kind = 'chart' AND p.blue_id = x.id
        WHERE p.green_id IS NULL OR NOT EXISTS (SELECT 1 FROM public.slices AS s WHERE s.id = p.green_id);
        IF v_missing > 0 THEN
            v_bad := v_bad + 1;
            v_details := v_details || format('%s 有 %s 个 chart 缺少影子对象；',
                v_dash.dashboard_title, v_missing);
        END IF;
    END LOOP;

    check_name := 'dashboard_bindings';
    passed := v_bad = 0;
    detail := CASE WHEN v_bad = 0 THEN format('%s 个看板引用完整', v_total) ELSE v_details END;
    RETURN NEXT;

    -- 5. 映射孤儿：映射指向的对象必须仍然存在
    SELECT count(*) INTO v_bad
    FROM bluegreen.ss_plan AS p
    WHERE p.green_id IS NOT NULL
      AND (
          (p.kind = 'chart' AND NOT EXISTS (SELECT 1 FROM public.slices AS s WHERE s.id = p.green_id))
          OR (p.kind = 'dataset' AND NOT EXISTS (SELECT 1 FROM public.tables AS t WHERE t.id = p.green_id))
      );

    check_name := 'orphan_objects';
    passed := v_bad = 0;
    detail := CASE WHEN v_bad = 0 THEN '映射完整' ELSE format('%s 个映射指向已删除对象', v_bad) END;
    RETURN NEXT;
END;
$$;
