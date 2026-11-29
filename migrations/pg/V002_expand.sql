-- V002 扩展阶段（Expand）：只做向后兼容变更，旧代码无需改动
-- 1) 蓝表追加新列（PG 11+ 带默认值是元数据操作，不重写全表）
-- 2) 建绿色物理表（新结构）
-- 3) 视图补齐新列：原有列顺序不变，只追加，保证 CREATE OR REPLACE VIEW 永远兼容
-- 4) 建立双向双写触发器

ALTER TABLE app.orders_blue ADD COLUMN IF NOT EXISTS currency text NOT NULL DEFAULT 'CNY';
ALTER TABLE app.orders_blue ADD COLUMN IF NOT EXISTS note text;
ALTER TABLE app.orders_blue ADD COLUMN IF NOT EXISTS updated_at timestamptz NOT NULL DEFAULT now();

-- 绿色表与蓝表同构（含主键、默认值、自增序列）
CREATE TABLE app.orders_green (LIKE app.orders_blue INCLUDING ALL);

CREATE OR REPLACE VIEW api.orders AS
SELECT id, customer_id, amount, status, created_at, currency, note, updated_at
FROM app.orders_blue;

-- 双向双写：任一物理表发生变化，另一侧同步（会话变量防递归）
CREATE OR REPLACE FUNCTION app.orders_dual_write() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_peer text := TG_ARGV[0];
    v_prev text;
BEGIN
    v_prev := coalesce(current_setting('bluegreen.replicating', true), 'off');

    -- 本行是由对侧同步过来的写入，直接跳过，避免无限递归
    IF v_prev = 'on' THEN
        RETURN NULL;
    END IF;

    PERFORM set_config('bluegreen.replicating', 'on', true);

    IF TG_OP = 'DELETE' THEN
        EXECUTE format('DELETE FROM %s WHERE id = $1', v_peer) USING OLD.id;
    ELSE
        -- INSERT / UPDATE 统一走 upsert：
        -- 对侧可能还没有这一行（回填未覆盖），用 ON CONFLICT 补齐并覆盖旧值
        EXECUTE format(
            'INSERT INTO %1$s (id, customer_id, amount, status, created_at, currency, note, updated_at)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
             ON CONFLICT (id) DO UPDATE
             SET customer_id = EXCLUDED.customer_id,
                 amount      = EXCLUDED.amount,
                 status      = EXCLUDED.status,
                 created_at  = EXCLUDED.created_at,
                 currency    = EXCLUDED.currency,
                 note        = EXCLUDED.note,
                 updated_at  = EXCLUDED.updated_at',
            v_peer)
        USING NEW.id, NEW.customer_id, NEW.amount, NEW.status,
              NEW.created_at, NEW.currency, NEW.note, NEW.updated_at;
    END IF;

    -- 恢复标记：同一事务里的后续行仍然需要同步
    PERFORM set_config('bluegreen.replicating', v_prev, true);

    RETURN NULL;
END;
$$;

CREATE TRIGGER orders_blue_dual
    AFTER INSERT OR UPDATE OR DELETE ON app.orders_blue
    FOR EACH ROW EXECUTE FUNCTION app.orders_dual_write('app.orders_green');

CREATE TRIGGER orders_green_dual
    AFTER INSERT OR UPDATE OR DELETE ON app.orders_green
    FOR EACH ROW EXECUTE FUNCTION app.orders_dual_write('app.orders_blue');
