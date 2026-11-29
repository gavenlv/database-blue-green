-- V004 校验：切换前的门禁。任何一项不通过都不应切流

CREATE OR REPLACE FUNCTION meta.verify_orders()
RETURNS TABLE (check_name text, passed boolean, detail text)
LANGUAGE plpgsql AS $$
DECLARE
    v_blue_count  bigint;
    v_green_count bigint;
    v_blue_sum    numeric;
    v_green_sum   numeric;
    v_diff        bigint;
BEGIN
    SELECT count(*), coalesce(sum(amount), 0)
    INTO v_blue_count, v_blue_sum
    FROM app.orders_blue;

    SELECT count(*), coalesce(sum(amount), 0)
    INTO v_green_count, v_green_sum
    FROM app.orders_green;

    RETURN QUERY
    SELECT 'row_count'::text, v_blue_count = v_green_count,
           format('blue=%s green=%s', v_blue_count, v_green_count);

    RETURN QUERY
    SELECT 'amount_sum'::text, v_blue_sum = v_green_sum,
           format('blue=%s green=%s', v_blue_sum, v_green_sum);

    -- 双向 EXCEPT 求对称差，updated_at 不参与比较（双写会带来微秒级差异）
    SELECT count(*) INTO v_diff
    FROM (
        (SELECT id, customer_id, amount, status, created_at, currency, note
         FROM app.orders_blue
         EXCEPT
         SELECT id, customer_id, amount, status, created_at, currency, note
         FROM app.orders_green)
        UNION ALL
        (SELECT id, customer_id, amount, status, created_at, currency, note
         FROM app.orders_green
         EXCEPT
         SELECT id, customer_id, amount, status, created_at, currency, note
         FROM app.orders_blue)
    ) AS d;

    RETURN QUERY
    SELECT 'content_diff'::text, v_diff = 0, format('差异行数=%s', v_diff);
END;
$$;
