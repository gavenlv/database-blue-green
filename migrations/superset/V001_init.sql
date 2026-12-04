-- V001 Superset 语义层蓝绿：基线
--
-- 范围：dashboard / chart / dataset 三层对象，包含用户在发布窗口内保存的对象。
-- 原则：与 PG/CH 一致 —— 读入口（dashboard 的 id/slug、chart 的 id）在整个发布过程中不变，
--       切换只重指向其引用的 dataset，因此用户收藏的 URL 不受影响。
--
-- 只操作 Superset 元数据库：
--   1) report schema 存放演示用物理表（独立 schema，不触碰 Superset 系统表数据）；
--   2) bluegreen schema 存放发布元数据（目标、列改名清单、状态、对象映射、看板布局快照）；
--   3) 下面 public.* 的 CREATE TABLE IF NOT EXISTS 只在没有 Superset 实例的 CI/自测环境生效，
--      接入真实实例时全部是空操作。

CREATE SCHEMA IF NOT EXISTS bluegreen;
CREATE SCHEMA IF NOT EXISTS report;

-- ---------------------------------------------------------------------------
-- 最小结构兜底：真实 Superset 元数据库里这些表已存在，IF NOT EXISTS 直接跳过
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.dbs (
    id                    serial PRIMARY KEY,
    database_name         varchar(250) NOT NULL,
    sqlalchemy_uri        text         NOT NULL,
    expose_in_sqllab      boolean      DEFAULT true,
    allow_file_upload     boolean      DEFAULT false,
    is_managed_externally boolean      NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS public.tables (
    created_on            timestamp,
    changed_on            timestamp,
    id                    serial PRIMARY KEY,
    table_name            varchar(250) NOT NULL,
    main_dttm_col         varchar(250),
    database_id           integer      NOT NULL,
    description           text,
    is_featured           boolean,
    cache_timeout         integer,
    schema                varchar(255),
    sql                   text,
    params                text,
    perm                  varchar(1000),
    filter_select_enabled boolean,
    schema_perm           varchar(1000),
    extra                 text,
    uuid                  uuid,
    is_managed_externally boolean      NOT NULL DEFAULT false,
    normalize_columns     boolean      DEFAULT false,
    always_filter_main_dttm boolean    DEFAULT false,
    catalog               varchar(256),
    catalog_perm          varchar(1000)
);

CREATE TABLE IF NOT EXISTS public.table_columns (
    created_on         timestamp,
    changed_on         timestamp,
    id                 serial PRIMARY KEY,
    table_id           integer,
    column_name        varchar(255) NOT NULL,
    is_dttm            boolean,
    is_active          boolean,
    type               text,
    groupby            boolean,
    filterable         boolean,
    description        text,
    expression         text,
    verbose_name       varchar(1024),
    python_date_format varchar(255),
    uuid               uuid,
    extra              text,
    advanced_data_type varchar(255)
);

CREATE TABLE IF NOT EXISTS public.sql_metrics (
    created_on    timestamp,
    changed_on    timestamp,
    id            serial PRIMARY KEY,
    metric_name   varchar(255) NOT NULL,
    verbose_name  varchar(1024),
    metric_type   varchar(32),
    table_id      integer,
    expression    text         NOT NULL,
    description   text,
    d3format      varchar(128),
    warning_text  text,
    extra         text,
    uuid          uuid
);

CREATE TABLE IF NOT EXISTS public.slices (
    created_on            timestamp,
    changed_on            timestamp,
    id                    serial PRIMARY KEY,
    slice_name            varchar(250),
    datasource_type       varchar(200),
    datasource_name       varchar(2000),
    viz_type              varchar(250),
    params                text,
    description           text,
    cache_timeout         integer,
    perm                  varchar(2000),
    datasource_id         integer,
    schema_perm           varchar(1000),
    uuid                  uuid,
    query_context         text,
    last_saved_at         timestamp,
    certified_by          text,
    certification_details text,
    is_managed_externally boolean NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS public.dashboards (
    created_on            timestamp,
    changed_on            timestamp,
    id                    serial PRIMARY KEY,
    dashboard_title       varchar(500),
    position_json         text,
    css                   text,
    description           text,
    slug                  varchar(255),
    json_metadata         text,
    published             boolean,
    uuid                  uuid,
    certified_by          text,
    certification_details text,
    is_managed_externally boolean NOT NULL DEFAULT false,
    theme_id              integer
);

CREATE TABLE IF NOT EXISTS public.dashboard_slices (
    id           serial PRIMARY KEY,
    dashboard_id integer,
    slice_id     integer
);

CREATE UNIQUE INDEX IF NOT EXISTS bg_dashboard_slices_uniq
    ON public.dashboard_slices (dashboard_id, slice_id);

-- ---------------------------------------------------------------------------
-- 发布元数据
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS bluegreen.schema_migrations (
    version    text PRIMARY KEY,
    applied_at timestamptz NOT NULL DEFAULT now()
);

-- 兜底环境（CI / 自测）没有 Superset 数据源，补一条演示数据源；真实实例上是空操作
INSERT INTO public.dbs (database_name, sqlalchemy_uri, expose_in_sqllab, is_managed_externally)
SELECT 'examples', 'postgresql+psycopg2://bg:bg@postgres:5432/bluegreen', true, false
WHERE NOT EXISTS (SELECT 1 FROM public.dbs WHERE database_name = 'examples');

-- 发布目标：一个物理 blue 表 → green 表的对应关系
CREATE TABLE IF NOT EXISTS bluegreen.ss_targets (
    id            serial PRIMARY KEY,
    database_name text NOT NULL,
    blue_schema   text NOT NULL,
    blue_table    text NOT NULL,
    green_schema  text NOT NULL,
    green_table   text NOT NULL,
    primary_key   text NOT NULL DEFAULT 'id',
    -- auto：由 chart 是否引用被改名列自动判定 repoint/shadow
    mode          text NOT NULL DEFAULT 'auto' CHECK (mode IN ('auto', 'repoint', 'shadow')),
    created_at    timestamptz NOT NULL DEFAULT now(),
    UNIQUE (database_name, blue_schema, blue_table)
);

-- 本次发布涉及的列改名（blue → green），生产上由发布清单提供
CREATE TABLE IF NOT EXISTS bluegreen.ss_column_renames (
    target_id    integer NOT NULL REFERENCES bluegreen.ss_targets (id) ON DELETE CASCADE,
    blue_column  text NOT NULL,
    green_column text NOT NULL,
    PRIMARY KEY (target_id, blue_column)
);

CREATE TABLE IF NOT EXISTS bluegreen.ss_state (
    name          text PRIMARY KEY,
    active_target text NOT NULL CHECK (active_target IN ('blue', 'green')),
    switched_at   timestamptz NOT NULL DEFAULT now()
);

-- 对象映射：blue 对象与其 green 影子对象的关系（expand/sync 生成）
CREATE TABLE IF NOT EXISTS bluegreen.ss_plan (
    id         serial PRIMARY KEY,
    target_id  integer NOT NULL REFERENCES bluegreen.ss_targets (id) ON DELETE CASCADE,
    kind       text NOT NULL CHECK (kind IN ('dataset', 'chart', 'dashboard')),
    mode       text NOT NULL CHECK (mode IN ('repoint', 'shadow')),
    blue_id    integer,
    green_id   integer,
    name       text,
    signature  text,
    synced_at  timestamptz NOT NULL DEFAULT now(),
    UNIQUE (kind, blue_id)
);

CREATE INDEX IF NOT EXISTS ss_plan_green_idx ON bluegreen.ss_plan (kind, green_id);

-- 看板布局快照：切换前保存 blue 布局，回滚时原样恢复
CREATE TABLE IF NOT EXISTS bluegreen.ss_dashboard_layouts (
    dashboard_id  integer PRIMARY KEY,
    blue_position text,
    green_position text,
    blue_metadata text,
    green_metadata text,
    blue_slices   integer[] NOT NULL DEFAULT '{}',
    green_slices  integer[] NOT NULL DEFAULT '{}',
    updated_at    timestamptz NOT NULL DEFAULT now()
);

-- 影子对象复制进度（等价于 PG/CH 的历史回填进度）
CREATE TABLE IF NOT EXISTS bluegreen.ss_progress (
    target_id          integer PRIMARY KEY REFERENCES bluegreen.ss_targets (id) ON DELETE CASCADE,
    total_objects      integer NOT NULL DEFAULT 0,
    replicated_objects integer NOT NULL DEFAULT 0,
    completed_at       timestamptz,
    updated_at         timestamptz NOT NULL DEFAULT now()
);

INSERT INTO bluegreen.ss_state (name, active_target)
VALUES ('semantic', 'blue')
ON CONFLICT (name) DO NOTHING;

-- ---------------------------------------------------------------------------
-- 服务账号：只授予语义层所需的表与函数权限，不授予 DROP / 建表权限
-- （生产环境由 Secret Manager 注入密码，这里给 PoC 一个默认口令）
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION bluegreen.ss_grant_service_role()
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'bg_superset') THEN
        CREATE ROLE bg_superset LOGIN PASSWORD 'bg_superset';
    END IF;

    EXECUTE 'GRANT USAGE ON SCHEMA public, bluegreen, report TO bg_superset';
    EXECUTE 'GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA bluegreen TO bg_superset';
    EXECUTE 'GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA report TO bg_superset';
    EXECUTE 'GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public, bluegreen TO bg_superset';
    EXECUTE 'GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA bluegreen TO bg_superset';
    -- Superset 自身的元数据表：只给语义层需要的 6 张
    EXECUTE 'GRANT SELECT, INSERT, UPDATE, DELETE ON
             public.tables, public.table_columns, public.sql_metrics,
             public.slices, public.dashboards, public.dashboard_slices TO bg_superset';
END;
$$;

-- ---------------------------------------------------------------------------
-- 演示物理表（独立 report schema）
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS report.customers_blue (
    id         bigint PRIMARY KEY,
    name       text NOT NULL,
    segment    text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS report.orders_blue (
    id          bigint PRIMARY KEY,
    customer_id bigint NOT NULL,
    amount      numeric(12, 2) NOT NULL,
    status      text NOT NULL DEFAULT 'created',
    created_at  timestamptz NOT NULL DEFAULT now()
);

INSERT INTO report.customers_blue (id, name, segment, created_at)
SELECT g,
       'customer-' || lpad(g::text, 3, '0'),
       (ARRAY['enterprise', 'smb', 'personal'])[1 + g % 3],
       now() - make_interval(days => g % 90)
FROM generate_series(1, 60) AS g
WHERE NOT EXISTS (SELECT 1 FROM report.customers_blue);

INSERT INTO report.orders_blue (id, customer_id, amount, status, created_at)
SELECT g,
       (g % 60) + 1,
       round((random() * 900 + 100)::numeric, 2),
       (ARRAY['created', 'paid', 'shipped'])[1 + g % 3],
       now() - make_interval(mins => g)
FROM generate_series(1, 400) AS g
WHERE NOT EXISTS (SELECT 1 FROM report.orders_blue);

-- ---------------------------------------------------------------------------
-- 发布目标与列改名清单
-- ---------------------------------------------------------------------------
INSERT INTO bluegreen.ss_targets (database_name, blue_schema, blue_table, green_schema, green_table, primary_key, mode)
VALUES ('examples', 'report', 'orders_blue', 'report', 'orders_green', 'id', 'auto')
ON CONFLICT (database_name, blue_schema, blue_table) DO NOTHING;

INSERT INTO bluegreen.ss_targets (database_name, blue_schema, blue_table, green_schema, green_table, primary_key, mode)
VALUES ('examples', 'report', 'customers_blue', 'report', 'customers_green', 'id', 'auto')
ON CONFLICT (database_name, blue_schema, blue_table) DO NOTHING;

INSERT INTO bluegreen.ss_column_renames (target_id, blue_column, green_column)
SELECT t.id, 'status', 'order_status'
FROM bluegreen.ss_targets AS t
WHERE t.blue_table = 'orders_blue'
ON CONFLICT (target_id, blue_column) DO NOTHING;

-- ---------------------------------------------------------------------------
-- 对象构造工具（幂等）
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION bluegreen.ss_dataset_perm(p_database text, p_schema text, p_table text, p_id integer)
RETURNS text LANGUAGE sql AS $$
    SELECT format('[%s].[%s].[%s](id:%s)', p_database, p_schema, p_table, p_id);
$$;

CREATE OR REPLACE FUNCTION bluegreen.ss_schema_perm(p_database text, p_schema text)
RETURNS text LANGUAGE sql AS $$
    SELECT format('[%s].[%s]', p_database, p_schema);
$$;

-- 找到或创建 dataset，返回 dataset id
CREATE OR REPLACE FUNCTION bluegreen.ss_ensure_dataset(
    p_database text,
    p_schema text,
    p_table text,
    p_dttm_column text,
    p_description text DEFAULT ''
) RETURNS integer LANGUAGE plpgsql AS $$
DECLARE
    v_database_id integer;
    v_dataset_id  integer;
BEGIN
    SELECT id INTO v_database_id
    FROM public.dbs
    WHERE database_name = p_database
    ORDER BY id
    LIMIT 1;

    IF v_database_id IS NULL THEN
        RAISE EXCEPTION 'Superset 元数据库中找不到数据源 %', p_database;
    END IF;

    SELECT id INTO v_dataset_id
    FROM public.tables
    WHERE database_id = v_database_id AND schema = p_schema AND table_name = p_table
    LIMIT 1;

    IF v_dataset_id IS NULL THEN
        INSERT INTO public.tables (
            created_on, changed_on, table_name, main_dttm_col, database_id, description, is_featured,
            schema, perm, filter_select_enabled, schema_perm, uuid, is_managed_externally,
            normalize_columns, always_filter_main_dttm)
        VALUES (
            localtimestamp, localtimestamp, p_table, p_dttm_column, v_database_id, p_description, false,
            p_schema, NULL, true, bluegreen.ss_schema_perm(p_database, p_schema), gen_random_uuid(), false,
            false, false)
        RETURNING id INTO v_dataset_id;

        UPDATE public.tables
        SET perm = bluegreen.ss_dataset_perm(p_database, p_schema, p_table, v_dataset_id)
        WHERE id = v_dataset_id;
    END IF;

    RETURN v_dataset_id;
END;
$$;

CREATE OR REPLACE FUNCTION bluegreen.ss_ensure_column(
    p_dataset_id integer,
    p_column_name text,
    p_type text,
    p_is_dttm boolean DEFAULT false,
    p_groupby boolean DEFAULT true,
    p_filterable boolean DEFAULT true
) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.table_columns WHERE table_id = p_dataset_id AND column_name = p_column_name) THEN
        INSERT INTO public.table_columns (
            created_on, changed_on, table_id, column_name, is_dttm, is_active, type,
            groupby, filterable, uuid)
        VALUES (localtimestamp, localtimestamp, p_dataset_id, p_column_name, p_is_dttm, true, p_type,
                p_groupby, p_filterable, gen_random_uuid());
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION bluegreen.ss_ensure_metric(
    p_dataset_id integer,
    p_metric_name text,
    p_expression text,
    p_verbose_name text DEFAULT ''
) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.sql_metrics WHERE table_id = p_dataset_id AND metric_name = p_metric_name) THEN
        INSERT INTO public.sql_metrics (
            created_on, changed_on, metric_name, verbose_name, metric_type, table_id, expression, uuid)
        VALUES (localtimestamp, localtimestamp, p_metric_name, p_verbose_name, 'sum', p_dataset_id,
                p_expression, gen_random_uuid());
    END IF;
END;
$$;

-- 找到或创建 chart（按 slice_name + datasource_id 识别），返回 chart id
CREATE OR REPLACE FUNCTION bluegreen.ss_ensure_chart(
    p_name text,
    p_dataset_id integer,
    p_viz_type text,
    p_params jsonb,
    p_description text DEFAULT ''
) RETURNS integer LANGUAGE plpgsql AS $$
DECLARE
    v_chart_id integer;
    v_perm     text;
    v_schema_perm text;
BEGIN
    SELECT s.id INTO v_chart_id
    FROM public.slices AS s
    WHERE s.slice_name = p_name AND s.datasource_id = p_dataset_id
    ORDER BY s.id
    LIMIT 1;

    SELECT t.perm, t.schema_perm INTO v_perm, v_schema_perm
    FROM public.tables AS t
    WHERE t.id = p_dataset_id;

    IF v_chart_id IS NULL THEN
        INSERT INTO public.slices (
            created_on, changed_on, slice_name, datasource_type, datasource_name, viz_type, params,
            description, perm, datasource_id, schema_perm, uuid, last_saved_at, is_managed_externally)
        VALUES (localtimestamp, localtimestamp, p_name, 'table', NULL, p_viz_type, p_params::text,
                p_description, v_perm, p_dataset_id, v_schema_perm, gen_random_uuid(), localtimestamp, false)
        RETURNING id INTO v_chart_id;
    ELSE
        UPDATE public.slices
        SET viz_type = p_viz_type,
            params = p_params::text,
            changed_on = localtimestamp
        WHERE id = v_chart_id
          AND (params IS DISTINCT FROM p_params::text OR viz_type IS DISTINCT FROM p_viz_type);
    END IF;

    RETURN v_chart_id;
END;
$$;

CREATE OR REPLACE FUNCTION bluegreen.ss_ensure_dashboard(p_title text, p_slug text)
RETURNS integer LANGUAGE plpgsql AS $$
DECLARE
    v_dashboard_id integer;
BEGIN
    SELECT id INTO v_dashboard_id FROM public.dashboards WHERE slug = p_slug LIMIT 1;
    IF v_dashboard_id IS NULL THEN
        INSERT INTO public.dashboards (
            created_on, changed_on, dashboard_title, position_json, json_metadata, slug,
            published, uuid, is_managed_externally)
        VALUES (localtimestamp, localtimestamp, p_title, '{}', '{}', p_slug,
                true, gen_random_uuid(), false)
        RETURNING id INTO v_dashboard_id;
    END IF;
    RETURN v_dashboard_id;
END;
$$;

CREATE OR REPLACE FUNCTION bluegreen.ss_bind_chart(p_dashboard_id integer, p_chart_id integer)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.dashboard_slices
        WHERE dashboard_id = p_dashboard_id AND slice_id = p_chart_id
    ) THEN
        INSERT INTO public.dashboard_slices (dashboard_id, slice_id)
        VALUES (p_dashboard_id, p_chart_id);
    END IF;
END;
$$;

-- 只为初始创建写布局；已有布局（含用户后续编辑）不覆盖
CREATE OR REPLACE FUNCTION bluegreen.ss_init_dashboard_layout(
    p_dashboard_id integer,
    p_position jsonb,
    p_metadata jsonb
) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    UPDATE public.dashboards
    SET position_json = p_position::text,
        json_metadata = p_metadata::text,
        changed_on = localtimestamp
    WHERE id = p_dashboard_id
      AND (position_json IS NULL OR position_json IN ('', '{}'));
END;
$$;

-- ---------------------------------------------------------------------------
-- Blue 侧演示对象（等价于发布前用户已保存的 dataset / chart / dashboard）
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    v_ds_orders    integer;
    v_ds_customers integer;
    v_chart_status integer;
    v_chart_count  integer;
    v_chart_pie    integer;
    v_dash_orders  integer;
    v_dash_cust    integer;
    v_node_c1      text;
    v_node_c2      text;
    v_node_c3      text;
    v_pos          jsonb;
    v_meta         jsonb;
BEGIN
    -- dataset：orders_blue（发布前元数据只包含旧列）
    v_ds_orders := bluegreen.ss_ensure_dataset(
        'examples', 'report', 'orders_blue', 'created_at', '演示数据集：订单蓝表（发布前结构）');
    PERFORM bluegreen.ss_ensure_column(v_ds_orders, 'id', 'BIGINT', false, true);
    PERFORM bluegreen.ss_ensure_column(v_ds_orders, 'customer_id', 'BIGINT', false, true);
    PERFORM bluegreen.ss_ensure_column(v_ds_orders, 'amount', 'NUMERIC(12, 2)', false, true);
    PERFORM bluegreen.ss_ensure_column(v_ds_orders, 'status', 'VARCHAR(16)', false, true);
    PERFORM bluegreen.ss_ensure_column(v_ds_orders, 'created_at', 'TIMESTAMP WITH TIME ZONE', true, false);
    PERFORM bluegreen.ss_ensure_metric(v_ds_orders, 'total_amount', 'SUM(amount)', '订单金额合计');

    v_ds_customers := bluegreen.ss_ensure_dataset(
        'examples', 'report', 'customers_blue', 'created_at', '演示数据集：客户蓝表（结构不变，走数据集重指向）');
    PERFORM bluegreen.ss_ensure_column(v_ds_customers, 'id', 'BIGINT', false, true);
    PERFORM bluegreen.ss_ensure_column(v_ds_customers, 'name', 'VARCHAR(64)', false, true);
    PERFORM bluegreen.ss_ensure_column(v_ds_customers, 'segment', 'VARCHAR(32)', false, true);
    PERFORM bluegreen.ss_ensure_column(v_ds_customers, 'created_at', 'TIMESTAMP WITH TIME ZONE', true, false);

    -- chart：引用被改名列 status → 需要 green 影子对象
    v_chart_status := bluegreen.ss_ensure_chart(
        '订单金额按状态',
        v_ds_orders,
        'echarts_timeseries_bar',
        '{"viz_type":"echarts_timeseries_bar","metrics":["total_amount"],"groupby":["status"],"x_axis":"status","x_axis_sort_asc":true,"row_limit":100,"time_range":"No filter"}'::jsonb,
        '按订单状态汇总金额');

    -- chart：只引用稳定列 → 跟随数据集重指向即可
    v_chart_count := bluegreen.ss_ensure_chart(
        '订单总数',
        v_ds_orders,
        'big_number_total',
        '{"viz_type":"big_number_total","metric":"count","time_range":"No filter"}'::jsonb,
        '订单总量');

    v_chart_pie := bluegreen.ss_ensure_chart(
        '客户分群分布',
        v_ds_customers,
        'pie',
        '{"viz_type":"pie","metric":"count","groupby":["segment"],"row_limit":20,"time_range":"No filter"}'::jsonb,
        '客户按分群分布');

    v_dash_orders := bluegreen.ss_ensure_dashboard('订单运营看板', 'orders-overview');
    v_dash_cust := bluegreen.ss_ensure_dashboard('客户分群分析（用户自建）', 'customer-segments');

    PERFORM bluegreen.ss_bind_chart(v_dash_orders, v_chart_status);
    PERFORM bluegreen.ss_bind_chart(v_dash_orders, v_chart_count);
    PERFORM bluegreen.ss_bind_chart(v_dash_cust, v_chart_pie);

    v_node_c1 := 'CHART-' || substr(md5('orders-overview-status'), 1, 10);
    v_node_c2 := 'CHART-' || substr(md5('orders-overview-count'), 1, 10);
    v_node_c3 := 'CHART-' || substr(md5('customer-segments-pie'), 1, 10);

    v_pos := jsonb_build_object(
        'ROOT_ID', jsonb_build_object('id', 'ROOT_ID', 'type', 'ROOT', 'children', jsonb_build_array('GRID_ID')),
        'GRID_ID', jsonb_build_object('id', 'GRID_ID', 'type', 'GRID', 'children', jsonb_build_array('ROW-orders'),
                                      'parents', jsonb_build_array('ROOT_ID')),
        'ROW-orders', jsonb_build_object('id', 'ROW-orders', 'type', 'ROW',
                                         'children', jsonb_build_array(v_node_c1, v_node_c2),
                                         'parents', jsonb_build_array('ROOT_ID', 'GRID_ID'),
                                         'meta', jsonb_build_object('background', 'BACKGROUND_TRANSPARENT')),
        v_node_c1, jsonb_build_object(
            'id', v_node_c1, 'type', 'CHART', 'children', jsonb_build_array(),
            'parents', jsonb_build_array('ROOT_ID', 'GRID_ID', 'ROW-orders'),
            'meta', jsonb_build_object(
                'chartId', v_chart_status, 'width', 6, 'height', 50, 'sliceName', '订单金额按状态',
                'uuid', (SELECT uuid::text FROM public.slices WHERE id = v_chart_status))),
        v_node_c2, jsonb_build_object(
            'id', v_node_c2, 'type', 'CHART', 'children', jsonb_build_array(),
            'parents', jsonb_build_array('ROOT_ID', 'GRID_ID', 'ROW-orders'),
            'meta', jsonb_build_object(
                'chartId', v_chart_count, 'width', 6, 'height', 50, 'sliceName', '订单总数',
                'uuid', (SELECT uuid::text FROM public.slices WHERE id = v_chart_count))));

    v_meta := jsonb_build_object(
        'native_filter_configuration', jsonb_build_array(
            jsonb_build_object(
                'id', 'NATIVE_FILTER-status',
                'name', '订单状态',
                'filterType', 'filter_select',
                'targets', jsonb_build_array(
                    jsonb_build_object('datasetId', v_ds_orders, 'column', jsonb_build_object('name', 'status'))),
                'scope', jsonb_build_object('rootPath', jsonb_build_array('ROOT_ID'), 'excluded', jsonb_build_array()),
                'controlValues', jsonb_build_object('enableEmptyFilter', false, 'multiSelect', true))));

    PERFORM bluegreen.ss_init_dashboard_layout(v_dash_orders, v_pos, v_meta);

    v_pos := jsonb_build_object(
        'ROOT_ID', jsonb_build_object('id', 'ROOT_ID', 'type', 'ROOT', 'children', jsonb_build_array('GRID_ID')),
        'GRID_ID', jsonb_build_object('id', 'GRID_ID', 'type', 'GRID', 'children', jsonb_build_array('ROW-cust'),
                                      'parents', jsonb_build_array('ROOT_ID')),
        'ROW-cust', jsonb_build_object('id', 'ROW-cust', 'type', 'ROW',
                                       'children', jsonb_build_array(v_node_c3),
                                       'parents', jsonb_build_array('ROOT_ID', 'GRID_ID'),
                                       'meta', jsonb_build_object('background', 'BACKGROUND_TRANSPARENT')),
        v_node_c3, jsonb_build_object(
            'id', v_node_c3, 'type', 'CHART', 'children', jsonb_build_array(),
            'parents', jsonb_build_array('ROOT_ID', 'GRID_ID', 'ROW-cust'),
            'meta', jsonb_build_object(
                'chartId', v_chart_pie, 'width', 12, 'height', 50, 'sliceName', '客户分群分布',
                'uuid', (SELECT uuid::text FROM public.slices WHERE id = v_chart_pie))));

    PERFORM bluegreen.ss_init_dashboard_layout(
        v_dash_cust, v_pos, jsonb_build_object('label_colors', jsonb_build_object()));
END;
$$;

-- 演示表创建完成后再赋权（包含 report schema 下的物理表）
SELECT bluegreen.ss_grant_service_role();
