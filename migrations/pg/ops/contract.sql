-- 收尾（Contraction）：删除旧结构与双写触发器，此后不可回滚到蓝表
-- 只能由 scripts/bluegreen.ps1 contract 在确认当前流量已在 green 后执行

DROP TRIGGER IF EXISTS orders_blue_dual ON app.orders_blue;
DROP TRIGGER IF EXISTS orders_green_dual ON app.orders_green;
DROP FUNCTION IF EXISTS app.orders_dual_write();

DROP TABLE IF EXISTS app.orders_blue;
DROP TABLE IF EXISTS meta.backfill_progress;
