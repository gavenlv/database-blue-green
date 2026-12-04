-- V002 扩展阶段（Expand）：green 物理结构与影子语义对象
--
-- 与 PG/CH 的 Expand 阶段对应：
--   1) 新建 green 物理表（订单改了列名 status → order_status，并新增 currency/updated_at）；
--   2) 自动发现 blue 侧的 dataset / chart / dashboard（含用户已保存的对象），
--      为需要新结构的对象创建 green 影子，其余对象沿用“数据集原地重指向”；
--   3) 记录映射与复制进度，供 verify / switch 使用。

CREATE TABLE IF NOT EXISTS report.orders_green (
    id           bigint PRIMARY KEY,
    customer_id  bigint NOT NULL,
    amount       numeric(12, 2) NOT NULL,
    order_status text NOT NULL DEFAULT 'created',
    created_at   timestamptz NOT NULL DEFAULT now(),
    currency     text NOT NULL DEFAULT 'CNY',
    updated_at   timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS report.customers_green (
    id         bigint PRIMARY KEY,
    name       text NOT NULL,
    segment    text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

-- 影子表数据与源表保持镜像（等价于 PG 的双写 + 分批回填）
INSERT INTO report.orders_green (id, customer_id, amount, order_status, created_at, currency, updated_at)
SELECT id, customer_id, amount, status, created_at, 'CNY', now()
FROM report.orders_blue
ON CONFLICT (id) DO UPDATE
SET customer_id = EXCLUDED.customer_id,
    amount = EXCLUDED.amount,
    order_status = EXCLUDED.order_status,
    created_at = EXCLUDED.created_at,
    updated_at = now();

INSERT INTO report.customers_green (id, name, segment, created_at)
SELECT id, name, segment, created_at
FROM report.customers_blue
ON CONFLICT (id) DO UPDATE
SET name = EXCLUDED.name,
    segment = EXCLUDED.segment,
    created_at = EXCLUDED.created_at;

-- ---------------------------------------------------------------------------
-- 工具函数
-- ---------------------------------------------------------------------------
-- 把 blue 列名按发布清单改写为 green 列名（同时覆盖 JSON 里的 "col" 与 SQL 表达式里的裸标识符）
CREATE OR REPLACE FUNCTION bluegreen.ss_rewrite_text(p_text text, p_target_id integer)
RETURNS text LANGUAGE plpgsql AS $$
DECLARE
    v_text text := p_text;
    r      record;
BEGIN
    IF v_text IS NULL THEN
        RETURN NULL;
    END IF;
    FOR r IN SELECT blue_column, green_column FROM bluegreen.ss_column_renames WHERE target_id = p_target_id LOOP
        v_text := regexp_replace(v_text, '"' || r.blue_column || '"', '"' || r.green_column || '"', 'g');
        v_text := regexp_replace(v_text, '\m' || r.blue_column || '\M', r.green_column, 'g');
    END LOOP;
    RETURN v_text;
END;
$$;

CREATE OR REPLACE FUNCTION bluegreen.ss_blue_dataset_id(p_database text, p_schema text, p_table text)
RETURNS integer LANGUAGE plpgsql AS $$
DECLARE
    v_dataset_id integer;
BEGIN
    -- 优先用已有映射：repoint 切换会把 dataset 的 table_name 改到 green 表，
    -- 只按 schema/table 查找会在绿色状态重复创建 dataset
    SELECT t.id INTO v_dataset_id
    FROM bluegreen.ss_plan AS p
    JOIN bluegreen.ss_targets AS st ON st.id = p.target_id
    JOIN public.tables AS t ON t.id = p.blue_id
    WHERE p.kind = 'dataset'
      AND st.database_name = p_database
      AND st.blue_schema = p_schema
      AND st.blue_table = p_table
    ORDER BY p.id
    LIMIT 1;

    IF v_dataset_id IS NOT NULL THEN
        RETURN v_dataset_id;
    END IF;

    SELECT t.id INTO v_dataset_id
    FROM public.tables AS t
    JOIN public.dbs AS d ON d.id = t.database_id
    WHERE d.database_name = p_database
      AND t.schema = p_schema
      AND t.table_name = p_table
      AND t.sql IS NULL
    ORDER BY t.id
    LIMIT 1;

    RETURN v_dataset_id;
END;
$$;

CREATE OR REPLACE FUNCTION bluegreen.ss_physical_exists(p_schema text, p_table text)
RETURNS boolean LANGUAGE sql AS $$
    SELECT to_regclass(format('%I.%I', p_schema, p_table)) IS NOT NULL;
$$;

-- auto 模式的判定：有 chart 引用被改名的列 → 必须走影子对象；否则数据集原地重指向即可
CREATE OR REPLACE FUNCTION bluegreen.ss_target_mode(p_target_id integer)
RETURNS text LANGUAGE plpgsql AS $$
DECLARE
    v_mode    text;
    v_dataset integer;
BEGIN
    SELECT mode INTO v_mode FROM bluegreen.ss_targets WHERE id = p_target_id;
    IF v_mode IN ('repoint', 'shadow') THEN
        RETURN v_mode;
    END IF;

    SELECT bluegreen.ss_blue_dataset_id(database_name, blue_schema, blue_table)
    INTO v_dataset
    FROM bluegreen.ss_targets
    WHERE id = p_target_id;

    IF v_dataset IS NULL THEN
        RETURN 'repoint';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.slices AS s
        JOIN bluegreen.ss_column_renames AS r ON r.target_id = p_target_id
        WHERE s.datasource_id = v_dataset
          AND (coalesce(s.params, '') ~ ('\m' || r.blue_column || '\M')
               OR coalesce(s.query_context, '') ~ ('\m' || r.blue_column || '\M'))
    ) THEN
        RETURN 'shadow';
    END IF;

    RETURN 'repoint';
END;
$$;

-- 复制 dataset 结构（列 + 指标）到 green dataset
CREATE OR REPLACE FUNCTION bluegreen.ss_mirror_dataset(p_target_id integer, p_blue_dataset_id integer)
RETURNS integer LANGUAGE plpgsql AS $$
DECLARE
    v_target      record;
    v_green_id    integer;
    v_dttm        varchar(250);
    v_column      record;
    v_metric      record;
    v_new_name    text;
    v_physical    record;
BEGIN
    SELECT * INTO v_target FROM bluegreen.ss_targets WHERE id = p_target_id;
    SELECT main_dttm_col INTO v_dttm FROM public.tables WHERE id = p_blue_dataset_id;

    v_green_id := bluegreen.ss_ensure_dataset(
        v_target.database_name,
        v_target.green_schema,
        v_target.green_table,
        v_dttm,
        format('影子数据集：%s.%s（发布后结构）', v_target.green_schema, v_target.green_table));

    FOR v_column IN
        SELECT * FROM public.table_columns WHERE table_id = p_blue_dataset_id AND coalesce(is_active, true)
    LOOP
        SELECT r.green_column INTO v_new_name
        FROM bluegreen.ss_column_renames AS r
        WHERE r.target_id = p_target_id AND r.blue_column = v_column.column_name;

        PERFORM bluegreen.ss_ensure_column(
            v_green_id,
            coalesce(v_new_name, v_column.column_name),
            v_column.type,
            coalesce(v_column.is_dttm, false),
            coalesce(v_column.groupby, true),
            coalesce(v_column.filterable, true));
    END LOOP;

    -- 物理表新增的列（本次发布新增字段）也要补进 dataset 元数据
    FOR v_physical IN
        SELECT c.column_name, upper(c.data_type) AS data_type
        FROM information_schema.columns AS c
        WHERE c.table_schema = v_target.green_schema
          AND c.table_name = v_target.green_table
    LOOP
        IF NOT EXISTS (
            SELECT 1 FROM public.table_columns
            WHERE table_id = v_green_id AND column_name = v_physical.column_name
        ) THEN
            PERFORM bluegreen.ss_ensure_column(
                v_green_id,
                v_physical.column_name,
                v_physical.data_type,
                v_physical.column_name IN ('created_at', 'updated_at'),
                lower(v_physical.data_type) NOT LIKE '%timestamp%');
        END IF;
    END LOOP;

    FOR v_metric IN SELECT * FROM public.sql_metrics WHERE table_id = p_blue_dataset_id LOOP
        PERFORM bluegreen.ss_ensure_metric(
            v_green_id,
            v_metric.metric_name,
            bluegreen.ss_rewrite_text(v_metric.expression, p_target_id),
            coalesce(v_metric.verbose_name, ''));
    END LOOP;

    UPDATE public.tables
    SET main_dttm_col = v_dttm,
        changed_on = localtimestamp
    WHERE id = v_green_id AND main_dttm_col IS DISTINCT FROM v_dttm;

    RETURN v_green_id;
END;
$$;

-- 影子 chart：复制定义、改列名、绑定 green dataset
CREATE OR REPLACE FUNCTION bluegreen.ss_mirror_chart(p_target_id integer, p_blue_chart_id integer, p_green_dataset_id integer)
RETURNS integer LANGUAGE plpgsql AS $$
DECLARE
    v_chart       record;
    v_green_id    integer;
    v_params      text;
BEGIN
    SELECT * INTO v_chart FROM public.slices WHERE id = p_blue_chart_id;
    IF v_chart.id IS NULL THEN
        RETURN NULL;
    END IF;

    v_params := bluegreen.ss_rewrite_text(coalesce(v_chart.params, '{}'), p_target_id);

    v_green_id := bluegreen.ss_ensure_chart(
        v_chart.slice_name || ' [green]',
        p_green_dataset_id,
        v_chart.viz_type,
        v_params::jsonb,
        coalesce(v_chart.description, ''));

    UPDATE public.slices
    SET query_context = bluegreen.ss_rewrite_text(v_chart.query_context, p_target_id),
        changed_on = localtimestamp
    WHERE id = v_green_id
      AND query_context IS DISTINCT FROM bluegreen.ss_rewrite_text(v_chart.query_context, p_target_id);

    RETURN v_green_id;
END;
$$;

-- 复制进度：等价于 PG/CH 的历史回填进度
CREATE OR REPLACE FUNCTION bluegreen.ss_progress_refresh()
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    v_target   record;
    v_mode     text;
    v_blue_ds  integer;
    v_total    integer;
    v_done     integer;
    v_ready    boolean;
BEGIN
    FOR v_target IN SELECT * FROM bluegreen.ss_targets ORDER BY id LOOP
        v_blue_ds := bluegreen.ss_blue_dataset_id(
            v_target.database_name, v_target.blue_schema, v_target.blue_table);
        v_mode := bluegreen.ss_target_mode(v_target.id);

        v_total := CASE
            WHEN v_blue_ds IS NULL THEN 0
            ELSE 1 + (SELECT count(*) FROM public.slices WHERE datasource_id = v_blue_ds)::integer
        END;

        IF v_mode = 'shadow' THEN
            v_ready := EXISTS (
                SELECT 1 FROM public.tables AS t
                JOIN public.dbs AS d ON d.id = t.database_id
                WHERE d.database_name = v_target.database_name
                  AND t.schema = v_target.green_schema
                  AND t.table_name = v_target.green_table);
        ELSE
            v_ready := bluegreen.ss_physical_exists(v_target.green_schema, v_target.green_table);
        END IF;

        v_done := (CASE WHEN v_ready THEN 1 ELSE 0 END)
                + (SELECT count(*) FROM bluegreen.ss_plan
                   WHERE target_id = v_target.id
                     AND kind = 'chart'
                     AND blue_id IS NOT NULL
                     AND green_id IS NOT NULL)::integer;

        INSERT INTO bluegreen.ss_progress (target_id, total_objects, replicated_objects, completed_at, updated_at)
        VALUES (v_target.id, v_total, v_done,
                CASE WHEN v_done >= v_total THEN now() ELSE NULL END, now())
        ON CONFLICT (target_id) DO UPDATE
        SET total_objects = EXCLUDED.total_objects,
            replicated_objects = EXCLUDED.replicated_objects,
            completed_at = CASE
                WHEN EXCLUDED.replicated_objects >= EXCLUDED.total_objects
                    THEN coalesce(bluegreen.ss_progress.completed_at, now())
                ELSE NULL
            END,
            updated_at = now();
    END LOOP;
END;
$$;

-- ---------------------------------------------------------------------------
-- Expand：发现 blue 对象并准备 green 对象
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION bluegreen.ss_expand()
RETURNS TABLE (object_kind text, object_name text, action text)
LANGUAGE plpgsql AS $$
DECLARE
    v_target     record;
    v_mode       text;
    v_blue_ds    integer;
    v_green_ds   integer;
    v_chart      record;
    v_green_chart integer;
BEGIN
    FOR v_target IN SELECT * FROM bluegreen.ss_targets ORDER BY id LOOP
        v_blue_ds := bluegreen.ss_blue_dataset_id(
            v_target.database_name, v_target.blue_schema, v_target.blue_table);

        IF v_blue_ds IS NULL THEN
            object_kind := 'dataset';
            object_name := v_target.blue_schema || '.' || v_target.blue_table;
            action := 'skipped（元数据中不存在该 dataset）';
            RETURN NEXT;
            CONTINUE;
        END IF;

        v_mode := bluegreen.ss_target_mode(v_target.id);

        IF v_mode = 'repoint' THEN
            INSERT INTO bluegreen.ss_plan (target_id, kind, mode, blue_id, green_id, name, signature)
            VALUES (v_target.id, 'dataset', 'repoint', v_blue_ds, NULL,
                    v_target.blue_schema || '.' || v_target.blue_table, NULL)
            ON CONFLICT (kind, blue_id) DO UPDATE
            SET target_id = EXCLUDED.target_id, mode = 'repoint', green_id = NULL,
                name = EXCLUDED.name, synced_at = now();

            -- 该 dataset 上的 chart 全部跟随数据集重指向，不复制对象；
            -- 仍登记映射（green_id = blue_id），让状态与看板统计能看到它们
            INSERT INTO bluegreen.ss_plan (target_id, kind, mode, blue_id, green_id, name, signature)
            SELECT v_target.id, 'chart', 'repoint', s.id, s.id, s.slice_name,
                   md5(coalesce(s.params, '') || '|' || coalesce(s.query_context, ''))
            FROM public.slices AS s
            WHERE s.datasource_id = v_blue_ds
              AND coalesce(s.datasource_type, 'table') = 'table'
            ON CONFLICT (kind, blue_id) DO UPDATE
            SET target_id = EXCLUDED.target_id, mode = 'repoint', green_id = EXCLUDED.green_id,
                name = EXCLUDED.name, signature = EXCLUDED.signature, synced_at = now();

            object_kind := 'dataset';
            object_name := v_target.blue_schema || '.' || v_target.blue_table;
            action := 'repoint（切换时原地重指向 ' || v_target.green_schema || '.' || v_target.green_table || '）';
            RETURN NEXT;
            CONTINUE;
        END IF;

        v_green_ds := bluegreen.ss_mirror_dataset(v_target.id, v_blue_ds);

        INSERT INTO bluegreen.ss_plan (target_id, kind, mode, blue_id, green_id, name, signature)
        VALUES (v_target.id, 'dataset', 'shadow', v_blue_ds, v_green_ds,
                v_target.blue_schema || '.' || v_target.blue_table,
                md5(coalesce((SELECT string_agg(column_name, ',' ORDER BY column_name) FROM public.table_columns WHERE table_id = v_blue_ds), '')))
        ON CONFLICT (kind, blue_id) DO UPDATE
        SET target_id = EXCLUDED.target_id, mode = 'shadow', green_id = EXCLUDED.green_id,
            name = EXCLUDED.name, signature = EXCLUDED.signature, synced_at = now();

        object_kind := 'dataset';
        object_name := v_target.blue_schema || '.' || v_target.blue_table;
        action := format('shadow（影子 dataset id=%s）', v_green_ds);
        RETURN NEXT;

        FOR v_chart IN
            SELECT s.*
            FROM public.slices AS s
            WHERE s.datasource_id = v_blue_ds AND coalesce(s.datasource_type, 'table') = 'table'
            ORDER BY s.id
        LOOP
            v_green_chart := bluegreen.ss_mirror_chart(v_target.id, v_chart.id, v_green_ds);

            INSERT INTO bluegreen.ss_plan (target_id, kind, mode, blue_id, green_id, name, signature)
            VALUES (v_target.id, 'chart', 'shadow', v_chart.id, v_green_chart, v_chart.slice_name,
                    md5(coalesce(v_chart.params, '') || '|' || coalesce(v_chart.query_context, '')))
            ON CONFLICT (kind, blue_id) DO UPDATE
            SET target_id = EXCLUDED.target_id, mode = 'shadow', green_id = EXCLUDED.green_id,
                name = EXCLUDED.name, signature = EXCLUDED.signature, synced_at = now();

            object_kind := 'chart';
            object_name := v_chart.slice_name;
            action := format('shadow（影子 chart id=%s）', v_green_chart);
            RETURN NEXT;
        END LOOP;
    END LOOP;

    -- 清理已被用户或上一次演练删除的对象映射，避免状态统计出现幽灵对象
    DELETE FROM bluegreen.ss_plan AS p
    WHERE (p.blue_id IS NOT NULL AND p.kind = 'chart'
           AND NOT EXISTS (SELECT 1 FROM public.slices AS s WHERE s.id = p.blue_id))
       OR (p.blue_id IS NOT NULL AND p.kind = 'dataset'
           AND NOT EXISTS (SELECT 1 FROM public.tables AS t WHERE t.id = p.blue_id))
       OR (p.green_id IS NOT NULL AND p.green_id <> p.blue_id AND p.kind = 'chart'
           AND NOT EXISTS (SELECT 1 FROM public.slices AS s WHERE s.id = p.green_id))
       OR (p.green_id IS NOT NULL AND p.green_id <> p.blue_id AND p.kind = 'dataset'
           AND NOT EXISTS (SELECT 1 FROM public.tables AS t WHERE t.id = p.green_id));

    PERFORM bluegreen.ss_progress_refresh();
END;
$$;

SELECT bluegreen.ss_expand();

-- ---------------------------------------------------------------------------
-- 发布窗口内的用户操作：在 green dataset 上保存新 chart，并加到已有看板
-- 这两步用于验证“用户保存的对象”同样被蓝绿切换覆盖
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    v_green_ds  integer;
    v_chart     integer;
    v_dashboard integer;
    v_node      text;
    v_position  jsonb;
    v_node_json jsonb;
BEGIN
    v_green_ds := bluegreen.ss_blue_dataset_id('examples', 'report', 'orders_green');
    IF v_green_ds IS NULL THEN
        RETURN;
    END IF;

    PERFORM bluegreen.ss_ensure_metric(v_green_ds, 'total_amount', 'SUM(amount)', '订单金额合计');

    v_chart := bluegreen.ss_ensure_chart(
        '订单金额按币种',
        v_green_ds,
        'pie',
        '{"viz_type":"pie","metric":"total_amount","groupby":["currency"],"row_limit":20,"time_range":"No filter"}'::jsonb,
        '发布窗口内用户新增：按币种拆分金额');

    SELECT id, position_json::jsonb INTO v_dashboard, v_position
    FROM public.dashboards WHERE slug = 'orders-overview';

    IF v_dashboard IS NULL THEN
        RETURN;
    END IF;

    PERFORM bluegreen.ss_bind_chart(v_dashboard, v_chart);

    v_node := 'CHART-' || substr(md5('orders-overview-currency'), 1, 10);
    IF NOT (v_position ? v_node) THEN
        v_node_json := jsonb_build_object(
            'id', v_node, 'type', 'CHART', 'children', jsonb_build_array(),
            'parents', jsonb_build_array('ROOT_ID', 'GRID_ID', 'ROW-orders'),
            'meta', jsonb_build_object(
                'chartId', v_chart, 'width', 12, 'height', 40, 'sliceName', '订单金额按币种',
                'uuid', (SELECT uuid::text FROM public.slices WHERE id = v_chart)));

        v_position := jsonb_set(
            v_position,
            '{ROW-orders,children}',
            coalesce(v_position #> '{ROW-orders,children}', '[]'::jsonb) || jsonb_build_array(v_node));
        v_position := v_position || jsonb_build_object(v_node, v_node_json);

        UPDATE public.dashboards
        SET position_json = v_position::text, changed_on = localtimestamp
        WHERE id = v_dashboard;
    END IF;

    -- 新对象进入映射表：它本身已经是 green 对象，切换时无需复制
    INSERT INTO bluegreen.ss_plan (target_id, kind, mode, blue_id, green_id, name, signature)
    SELECT t.id, 'chart', 'shadow', NULL, v_chart, '订单金额按币种', 'green-only'
    FROM bluegreen.ss_targets AS t
    WHERE t.blue_table = 'orders_blue'
      AND NOT EXISTS (
          SELECT 1 FROM bluegreen.ss_plan AS p
          WHERE p.kind = 'chart' AND p.green_id = v_chart AND p.blue_id IS NULL);

    PERFORM bluegreen.ss_progress_refresh();
END;
$$;

-- green 物理表创建后重新赋权
SELECT bluegreen.ss_grant_service_role();
