-- 收尾（Contraction）：删除 blue 侧语义对象与物理表，此后不可回滚
-- 只能由 scripts/bluegreen.ps1 contract -Engine superset 在确认已切到 green 后执行

DO $$
DECLARE
    v_state  text;
    v_target record;
BEGIN
    SELECT active_target INTO v_state FROM bluegreen.ss_state WHERE name = 'semantic';
    IF v_state IS DISTINCT FROM 'green' THEN
        RAISE EXCEPTION '当前 active_target=%，请先切到 green 再 contract', coalesce(v_state, 'null');
    END IF;

    -- 影子模式：先删 blue chart（dashboard_slices 级联），再删 blue dataset（列 / 指标级联）
    DELETE FROM public.slices
    WHERE id IN (
        SELECT blue_id FROM bluegreen.ss_plan
        WHERE kind = 'chart' AND mode = 'shadow' AND blue_id IS NOT NULL);

    DELETE FROM public.tables
    WHERE id IN (
        SELECT blue_id FROM bluegreen.ss_plan
        WHERE kind = 'dataset' AND mode = 'shadow' AND blue_id IS NOT NULL);

    -- 物理 blue 表
    FOR v_target IN SELECT * FROM bluegreen.ss_targets ORDER BY id LOOP
        EXECUTE format('DROP TABLE IF EXISTS %I.%I', v_target.blue_schema, v_target.blue_table);
    END LOOP;

    -- 回滚所需的布局快照与影子映射不再需要
    DELETE FROM bluegreen.ss_dashboard_layouts;
    DELETE FROM bluegreen.ss_plan WHERE mode = 'shadow';
END;
$$;
