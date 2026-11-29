-- 收尾（Contraction）：删除蓝表，此后不可回滚
DROP TABLE IF EXISTS bluegreen.orders_blue;
DROP TABLE IF EXISTS bluegreen.backfill_progress;
