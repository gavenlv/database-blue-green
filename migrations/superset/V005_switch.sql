-- V005 切流：把 Superset 语义层的读入口原子地指向 green 对象
--
-- 两种模式在同一个事务里完成，前端（Superset）不会看到中间态：
--   repoint：dataset 原地把 table_name 指向 green 物理表，chart / dashboard 完全不动；
--   shadow ：看板保持 id / slug 不变，只把布局里的 chart 引用换成影子 chart，
--            并改写筛选器里的 datasetId 与列名。blue 布局快照用于回滚。

CREATE OR REPLACE FUNCTION bluegreen.ss_green_position(p_dashboard_id integer)
RETURNS text LANGUAGE plpgsql AS $$
DECLARE
    v_position   text;
    v_plan       record;
    v_blue_name  text;
    v_green_name text;
    v_blue_uuid  text;
    v_green_uuid text;
BEGIN
    SELECT coalesce(position_json, '{}') INTO v_position
    FROM public.dashboards WHERE id = p_dashboard_id;

    FOR v_plan IN
        SELECT p.blue_id, p.green_id, p.target_id
        FROM bluegreen.ss_plan AS p
        WHERE p.kind = 'chart'
          AND p.blue_id IS NOT NULL
          AND p.green_id IS NOT NULL
          AND EXISTS (
              SELECT 1 FROM public.dashboard_slices AS ds
              WHERE ds.dashboard_id = p_dashboard_id AND ds.slice_id = p.blue_id)
        ORDER BY p.blue_id
    LOOP
        SELECT slice_name, uuid::text INTO v_blue_name, v_blue_uuid
        FROM public.slices WHERE id = v_plan.blue_id;
        SELECT slice_name, uuid::text INTO v_green_name, v_green_uuid
        FROM public.slices WHERE id = v_plan.green_id;

        v_position := regexp_replace(
            v_position,
            '"chartId"\s*:\s*' || v_plan.blue_id || '\M',
            '"chartId": ' || v_plan.green_id,
            'g');
        IF v_blue_uuid IS NOT NULL AND v_green_uuid IS NOT NULL THEN
            v_position := replace(v_position, v_blue_uuid, v_green_uuid);
        END IF;
        IF v_blue_name IS NOT NULL AND v_green_name IS NOT NULL THEN
            v_position := replace(v_position,
                '"sliceName": "' || v_blue_name || '"',
                '"sliceName": "' || v_green_name || '"');
        END IF;
        v_position := bluegreen.ss_rewrite_text(v_position, v_plan.target_id);
    END LOOP;

    RETURN v_position;
END;
$$;

CREATE OR REPLACE FUNCTION bluegreen.ss_green_metadata(p_dashboard_id integer)
RETURNS text LANGUAGE plpgsql AS $$
DECLARE
    v_metadata text;
    v_plan     record;
BEGIN
    SELECT coalesce(json_metadata, '{}') INTO v_metadata
    FROM public.dashboards WHERE id = p_dashboard_id;

    FOR v_plan IN
        SELECT p.target_id, p.blue_id, p.green_id
        FROM bluegreen.ss_plan AS p
        WHERE p.kind = 'dataset'
          AND p.mode = 'shadow'
          AND p.green_id IS NOT NULL
        ORDER BY p.blue_id
    LOOP
        v_metadata := regexp_replace(
            v_metadata,
            '"datasetId"\s*:\s*' || v_plan.blue_id || '\M',
            '"datasetId": ' || v_plan.green_id,
            'g');
        v_metadata := bluegreen.ss_rewrite_text(v_metadata, v_plan.target_id);
    END LOOP;

    RETURN v_metadata;
END;
$$;

CREATE OR REPLACE FUNCTION bluegreen.ss_green_slices(p_dashboard_id integer)
RETURNS integer[] LANGUAGE sql AS $$
    SELECT coalesce(array_agg(DISTINCT mapped.id ORDER BY mapped.id), '{}'::integer[])
    FROM (
        SELECT coalesce(p.green_id, ds.slice_id) AS id
        FROM public.dashboard_slices AS ds
        LEFT JOIN bluegreen.ss_plan AS p
               ON p.kind = 'chart' AND p.blue_id = ds.slice_id AND p.green_id IS NOT NULL
        WHERE ds.dashboard_id = p_dashboard_id
    ) AS mapped
    WHERE EXISTS (SELECT 1 FROM public.slices AS s WHERE s.id = mapped.id);
$$;

CREATE OR REPLACE FUNCTION bluegreen.ss_switch(p_target text, p_force boolean DEFAULT false)
RETURNS text LANGUAGE plpgsql AS $$
DECLARE
    v_state          text;
    v_pending        integer;
    v_target         record;
    v_dashboard      record;
    v_blue_position  text;
    v_blue_metadata  text;
    v_blue_slices    integer[];
    v_green_position text;
    v_green_metadata text;
    v_green_slices   integer[];
BEGIN
    IF p_target NOT IN ('blue', 'green') THEN
        RAISE EXCEPTION '非法切换目标: %', p_target;
    END IF;

    SELECT active_target INTO v_state
    FROM bluegreen.ss_state WHERE name = 'semantic'
    FOR UPDATE;

    IF v_state = p_target THEN
        RETURN format('已在 %s，无需切换', p_target);
    END IF;

    IF p_target = 'green' AND NOT p_force THEN
        SELECT count(*) INTO v_pending
        FROM bluegreen.ss_progress WHERE completed_at IS NULL;
        IF v_pending > 0 THEN
            RAISE EXCEPTION '影子对象尚未复制完成，拒绝切换；确需强切请用 -Force';
        END IF;
        IF EXISTS (SELECT 1 FROM bluegreen.ss_verify() WHERE NOT passed) THEN
            RAISE EXCEPTION '一致性校验未通过，拒绝切换；确需强切请用 -Force';
        END IF;
    END IF;

    IF p_target = 'green' THEN
        -- 1) repoint 模式：dataset 原地重指向 green 物理表
        FOR v_target IN SELECT * FROM bluegreen.ss_targets ORDER BY id LOOP
            UPDATE public.tables AS t
            SET table_name = v_target.green_table,
                schema = v_target.green_schema,
                perm = bluegreen.ss_dataset_perm(
                    v_target.database_name, v_target.green_schema, v_target.green_table, t.id),
                schema_perm = bluegreen.ss_schema_perm(v_target.database_name, v_target.green_schema),
                changed_on = localtimestamp
            WHERE t.id IN (
                SELECT p.blue_id FROM bluegreen.ss_plan AS p
                WHERE p.kind = 'dataset' AND p.mode = 'repoint' AND p.target_id = v_target.id);

            -- chart 的权限字符串跟随 dataset
            UPDATE public.slices AS s
            SET perm = t.perm, schema_perm = t.schema_perm
            FROM public.tables AS t
            WHERE s.datasource_id = t.id
              AND t.schema = v_target.green_schema
              AND t.table_name = v_target.green_table;
        END LOOP;

        -- 2) shadow 模式：看板 id / slug 不变，只换内部引用
        FOR v_dashboard IN
            SELECT DISTINCT d.id
            FROM public.dashboards AS d
            JOIN public.dashboard_slices AS ds ON ds.dashboard_id = d.id
            JOIN bluegreen.ss_plan AS p
              ON p.kind = 'chart' AND p.blue_id = ds.slice_id
             AND p.green_id IS NOT NULL AND p.green_id <> p.blue_id
            ORDER BY d.id
        LOOP
            SELECT position_json, json_metadata INTO v_blue_position, v_blue_metadata
            FROM public.dashboards WHERE id = v_dashboard.id;

            SELECT array_agg(slice_id ORDER BY slice_id) INTO v_blue_slices
            FROM public.dashboard_slices WHERE dashboard_id = v_dashboard.id;

            v_green_position := bluegreen.ss_green_position(v_dashboard.id);
            v_green_metadata := bluegreen.ss_green_metadata(v_dashboard.id);
            v_green_slices := bluegreen.ss_green_slices(v_dashboard.id);

            INSERT INTO bluegreen.ss_dashboard_layouts (
                dashboard_id, blue_position, green_position, blue_metadata, green_metadata,
                blue_slices, green_slices, updated_at)
            VALUES (
                v_dashboard.id, v_blue_position, v_green_position, v_blue_metadata, v_green_metadata,
                coalesce(v_blue_slices, '{}'), v_green_slices, now())
            ON CONFLICT (dashboard_id) DO UPDATE
            SET blue_position = EXCLUDED.blue_position,
                green_position = EXCLUDED.green_position,
                blue_metadata = EXCLUDED.blue_metadata,
                green_metadata = EXCLUDED.green_metadata,
                blue_slices = EXCLUDED.blue_slices,
                green_slices = EXCLUDED.green_slices,
                updated_at = now();

            UPDATE public.dashboards
            SET position_json = v_green_position,
                json_metadata = v_green_metadata,
                changed_on = localtimestamp
            WHERE id = v_dashboard.id;

            DELETE FROM public.dashboard_slices WHERE dashboard_id = v_dashboard.id;
            INSERT INTO public.dashboard_slices (dashboard_id, slice_id)
            SELECT v_dashboard.id, unnest(v_green_slices);
        END LOOP;

        UPDATE bluegreen.ss_state
        SET active_target = 'green', switched_at = now()
        WHERE name = 'semantic';

        RETURN '已切换到 green';
    END IF;

    -- 回滚：blue 结构必须还在（contract 之后不可回滚）
    IF NOT EXISTS (SELECT 1 FROM bluegreen.ss_targets AS t
                   WHERE bluegreen.ss_physical_exists(t.blue_schema, t.blue_table)) THEN
        RAISE EXCEPTION 'blue 物理结构已不存在（可能已执行 contract），无法回滚';
    END IF;

    FOR v_target IN SELECT * FROM bluegreen.ss_targets ORDER BY id LOOP
        UPDATE public.tables AS t
        SET table_name = v_target.blue_table,
            schema = v_target.blue_schema,
            perm = bluegreen.ss_dataset_perm(
                v_target.database_name, v_target.blue_schema, v_target.blue_table, t.id),
            schema_perm = bluegreen.ss_schema_perm(v_target.database_name, v_target.blue_schema),
            changed_on = localtimestamp
        WHERE t.id IN (
            SELECT p.blue_id FROM bluegreen.ss_plan AS p
            WHERE p.kind = 'dataset' AND p.mode = 'repoint' AND p.target_id = v_target.id);

        UPDATE public.slices AS s
        SET perm = t.perm, schema_perm = t.schema_perm
        FROM public.tables AS t
        WHERE s.datasource_id = t.id
          AND t.schema = v_target.blue_schema
          AND t.table_name = v_target.blue_table;
    END LOOP;

    FOR v_dashboard IN SELECT * FROM bluegreen.ss_dashboard_layouts ORDER BY dashboard_id LOOP
        UPDATE public.dashboards
        SET position_json = v_dashboard.blue_position,
            json_metadata = v_dashboard.blue_metadata,
            changed_on = localtimestamp
        WHERE id = v_dashboard.dashboard_id;

        DELETE FROM public.dashboard_slices WHERE dashboard_id = v_dashboard.dashboard_id;
        INSERT INTO public.dashboard_slices (dashboard_id, slice_id)
        SELECT v_dashboard.dashboard_id, unnest(v_dashboard.blue_slices);
    END LOOP;

    UPDATE bluegreen.ss_state
    SET active_target = 'blue', switched_at = now()
    WHERE name = 'semantic';

    RETURN '已回滚到 blue';
END;
$$;
