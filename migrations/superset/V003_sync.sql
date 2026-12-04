-- V003 同步阶段（Sync / Dual-write 等价物）
--
-- Superset 元数据没有应用侧触发器，发布窗口内用户仍会保存 chart / dashboard。
-- 因此提供一个可重复执行的同步入口：
--   1) 把 blue 物理表的变化镜像到 green 物理表（等价于 PG 的双写 + 回填）；
--   2) 重新发现 blue 侧的 dataset / chart，刷新影子对象的定义；
--   3) 刷新复制进度。
-- 切换前的门禁会再校验一次，同步本身可以随时中断、重复执行。

CREATE OR REPLACE FUNCTION bluegreen.ss_mirror_data(p_target_id integer)
RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
    v_target     record;
    v_green_cols text;
    v_blue_cols  text;
    v_updates    text;
    v_sql        text;
    v_rows       bigint;
BEGIN
    SELECT * INTO v_target FROM bluegreen.ss_targets WHERE id = p_target_id;
    IF v_target.id IS NULL THEN
        RETURN 0;
    END IF;

    SELECT string_agg(format('%I', gc.column_name), ', ' ORDER BY gc.ordinal_position),
           string_agg(format('%I', coalesce(r.blue_column, gc.column_name)), ', ' ORDER BY gc.ordinal_position),
           string_agg(format('%1$I = EXCLUDED.%1$I', gc.column_name), ', ' ORDER BY gc.ordinal_position)
               FILTER (WHERE gc.column_name <> v_target.primary_key)
    INTO v_green_cols, v_blue_cols, v_updates
    FROM information_schema.columns AS gc
    LEFT JOIN bluegreen.ss_column_renames AS r
           ON r.target_id = p_target_id AND r.green_column = gc.column_name
    WHERE gc.table_schema = v_target.green_schema
      AND gc.table_name = v_target.green_table
      AND gc.column_name <> 'updated_at'
      -- 只镜像两边都有的列；green 独有列交给默认值
      AND EXISTS (
          SELECT 1 FROM information_schema.columns AS bc
          WHERE bc.table_schema = v_target.blue_schema
            AND bc.table_name = v_target.blue_table
            AND bc.column_name = coalesce(r.blue_column, gc.column_name));

    IF v_green_cols IS NULL THEN
        RETURN 0;
    END IF;

    v_sql := format(
        'INSERT INTO %I.%I (%s) SELECT %s FROM %I.%I ON CONFLICT (%I) DO UPDATE SET %s',
        v_target.green_schema, v_target.green_table, v_green_cols, v_blue_cols,
        v_target.blue_schema, v_target.blue_table, v_target.primary_key, v_updates);
    EXECUTE v_sql;
    GET DIAGNOSTICS v_rows = ROW_COUNT;

    -- 删除源表已经删除的行，保证两边行数可比
    EXECUTE format(
        'DELETE FROM %I.%I AS g WHERE NOT EXISTS (SELECT 1 FROM %I.%I AS b WHERE b.%I = g.%I)',
        v_target.green_schema, v_target.green_table,
        v_target.blue_schema, v_target.blue_table, v_target.primary_key, v_target.primary_key);

    RETURN v_rows;
END;
$$;

CREATE OR REPLACE FUNCTION bluegreen.ss_sync()
RETURNS TABLE (object_kind text, object_name text, action text)
LANGUAGE plpgsql AS $$
DECLARE
    v_target record;
    v_rows   bigint;
BEGIN
    FOR v_target IN SELECT * FROM bluegreen.ss_targets ORDER BY id LOOP
        v_rows := bluegreen.ss_mirror_data(v_target.id);
        object_kind := 'data';
        object_name := v_target.green_schema || '.' || v_target.green_table;
        action := format('mirrored（写入或更新 %s 行）', v_rows);
        RETURN NEXT;
    END LOOP;

    RETURN QUERY SELECT * FROM bluegreen.ss_expand();
END;
$$;
