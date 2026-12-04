-- 回滚到 blue：视图切回蓝表，双写仍在，数据不丢
CREATE OR REPLACE VIEW bluegreen.api_orders AS
SELECT id, customer_id, amount, status, created_at, currency, note
FROM bluegreen.orders_blue FINAL;

INSERT INTO bluegreen.bluegreen_state VALUES ('orders', 'blue', now64(3));
