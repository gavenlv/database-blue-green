-- V003 回填：按主键区间分批复制蓝表历史数据到绿表
-- 幂等、可中断续跑、可重复调用；进度记录在 meta.backfill_progress

CREATE OR REPLACE FUNCTION meta.backfill_orders(p_batch integer DEFAULT 1000)
RETURNS TABLE (processed integer, last_id bigint, finished boolean)
LANGUAGE plpgsql AS $$
DECLARE
    v_last  bigint;
    v_max   bigint;
    v_next  bigint;
    v_rows  integer;
    v_prev  text;
    v_seq   text;
BEGIN
    INSERT INTO meta.backfill_progress (table_name) VALUES ('orders')
    ON CONFLICT (table_name) DO NOTHING;

    -- 同一时刻只允许一个回填进程推进进度（限定别名，避免与 OUT 参数 last_id 冲突）
    SELECT p.last_id INTO v_last
    FROM meta.backfill_progress AS p
    WHERE p.table_name = 'orders'
    FOR UPDATE;

    SELECT coalesce(max(id), 0) INTO v_max FROM app.orders_blue;
    v_next := LEAST(v_last + p_batch, v_max);

    IF v_next <= v_last THEN
        RETURN QUERY SELECT 0, v_last, true;
        RETURN;
    END IF;

    -- 回填时关闭本事务的双写，避免把快照值反向覆盖到蓝表的新数据
    v_prev := coalesce(current_setting('bluegreen.replicating', true), 'off');
    PERFORM set_config('bluegreen.replicating', 'on', true);

    INSERT INTO app.orders_green (id, customer_id, amount, status, created_at, currency, note, updated_at)
    SELECT id, customer_id, amount, status, created_at, currency, note, updated_at
    FROM app.orders_blue
    WHERE id > v_last AND id <= v_next
    -- 双写可能已经写入更新的版本，回填只补缺，不覆盖
    ON CONFLICT (id) DO NOTHING;

    GET DIAGNOSTICS v_rows = ROW_COUNT;

    PERFORM set_config('bluegreen.replicating', v_prev, true);

    UPDATE meta.backfill_progress
    SET last_id      = v_next,
        updated_at   = now(),
        completed_at = CASE WHEN v_next >= v_max THEN now() ELSE completed_at END
    WHERE table_name = 'orders';

    -- 回填结束后对齐绿表自增序列，保证切换后不带 id 的写入不会撞主键
    IF v_next >= v_max THEN
        v_seq := pg_get_serial_sequence('app.orders_green', 'id');
        PERFORM setval(v_seq, GREATEST(v_max, 1), v_max > 0);
    END IF;

    RETURN QUERY SELECT v_rows, v_next, v_next >= v_max;
END;
$$;
