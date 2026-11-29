-- 切流到 green：视图重指向为原子元数据操作
CREATE OR REPLACE VIEW bluegreen.api_orders AS
SELECT id, customer_id, amount, status, created_at, currency, note
FROM bluegreen.orders_green FINAL;

INSERT INTO bluegreen.bluegreen_state VALUES ('orders', 'green', now64(3));
