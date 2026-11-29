-- V005 切流：把 api.orders 视图原子地指向目标表
-- 视图重写与状态更新在同一事务内提交，应用侧不会观察到中间态

CREATE OR REPLACE FUNCTION meta.switch_orders(p_target text, p_force boolean DEFAULT false)
RETURNS text
LANGUAGE plpgsql AS $$
DECLARE
    v_state     text;
    v_last      bigint;
    v_completed timestamptz;
    v_max       bigint;
    v_seq       text;
BEGIN
    IF p_target NOT IN ('blue', 'green') THEN
        RAISE EXCEPTION '非法切换目标: %', p_target;
    END IF;

    SELECT active_target INTO v_state
    FROM meta.bluegreen_state
    WHERE name = 'orders'
    FOR UPDATE;

    IF v_state = p_target THEN
        RETURN format('已在 %s，无需切换', p_target);
    END IF;

    IF p_target = 'green' AND NOT p_force THEN
        -- 只要求历史数据回填完成；切换期间的新写入由双写覆盖，由下面的校验兜底
        SELECT p.last_id, p.completed_at INTO v_last, v_completed
        FROM meta.backfill_progress AS p
        WHERE p.table_name = 'orders';

        IF v_completed IS NULL THEN
            RAISE EXCEPTION '回填尚未完成（last_id=%），拒绝切换；确需强切请用 -Force', v_last;
        END IF;

        IF EXISTS (SELECT 1 FROM meta.verify_orders() WHERE NOT passed) THEN
            RAISE EXCEPTION '一致性校验未通过，拒绝切换；确需强切请用 -Force';
        END IF;
    END IF;

    IF p_target = 'green' THEN
        CREATE OR REPLACE VIEW api.orders AS
        SELECT id, customer_id, amount, status, created_at, currency, note, updated_at
        FROM app.orders_green;

        SELECT coalesce(max(id), 0) INTO v_max FROM app.orders_green;
        v_seq := pg_get_serial_sequence('app.orders_green', 'id');
    ELSE
        CREATE OR REPLACE VIEW api.orders AS
        SELECT id, customer_id, amount, status, created_at, currency, note, updated_at
        FROM app.orders_blue;

        SELECT coalesce(max(id), 0) INTO v_max FROM app.orders_blue;
        v_seq := pg_get_serial_sequence('app.orders_blue', 'id');
    END IF;

    -- 双写写入使用显式 id，不会推进对侧序列；切流前对齐，避免后续自增插入撞主键
    PERFORM setval(v_seq, GREATEST(v_max, 1), v_max > 0);

    UPDATE meta.bluegreen_state
    SET active_target = p_target, switched_at = now()
    WHERE name = 'orders';

    RETURN format('已切换到 %s', p_target);
END;
$$;
