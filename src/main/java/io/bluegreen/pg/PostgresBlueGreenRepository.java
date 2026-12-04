package io.bluegreen.pg;

import io.bluegreen.domain.BackfillProgress;
import io.bluegreen.domain.Engine;
import io.bluegreen.domain.EngineSnapshot;
import io.bluegreen.domain.OrderRequest;
import io.bluegreen.domain.TableMetrics;
import io.bluegreen.domain.Target;
import io.bluegreen.domain.VerifyCheck;
import io.bluegreen.domain.VerifyResult;
import io.bluegreen.error.SyncException;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.math.BigDecimal;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.List;

@Repository
public class PostgresBlueGreenRepository {

    private static final String SNAPSHOT_SQL = """
            SELECT
                (SELECT active_target FROM meta.bluegreen_state WHERE name = 'orders') AS active_target,
                (SELECT switched_at FROM meta.bluegreen_state WHERE name = 'orders') AS switched_at,
                (SELECT count(*) FROM app.orders_blue) AS blue_rows,
                (SELECT coalesce(sum(amount), 0) FROM app.orders_blue) AS blue_sum,
                (SELECT coalesce(max(id), 0) FROM app.orders_blue) AS blue_max_id,
                (SELECT count(*) FROM app.orders_green) AS green_rows,
                (SELECT coalesce(sum(amount), 0) FROM app.orders_green) AS green_sum,
                (SELECT coalesce(max(id), 0) FROM app.orders_green) AS green_max_id,
                (SELECT last_id FROM meta.backfill_progress WHERE table_name = 'orders') AS backfill_last_id,
                (SELECT completed_at FROM meta.backfill_progress WHERE table_name = 'orders') AS backfill_completed_at,
                (SELECT updated_at FROM meta.backfill_progress WHERE table_name = 'orders') AS backfill_updated_at
            """;

    private final JdbcTemplate jdbcTemplate;

    public PostgresBlueGreenRepository(@Qualifier("pgJdbc") JdbcTemplate jdbcTemplate) {
        this.jdbcTemplate = jdbcTemplate;
    }

    public EngineSnapshot snapshot() {
        try {
            return jdbcTemplate.queryForObject(SNAPSHOT_SQL, (rs, rowNum) -> mapSnapshot(rs));
        } catch (Exception e) {
            throw translate("读取状态", e);
        }
    }

    public BackfillBatch backfill(int batchSize) {
        try {
            return jdbcTemplate.queryForObject(
                    "SELECT processed, last_id, finished FROM meta.backfill_orders(?)",
                    (rs, rowNum) -> new BackfillBatch(
                            rs.getInt("processed"),
                            rs.getLong("last_id"),
                            rs.getBoolean("finished")),
                    batchSize);
        } catch (Exception e) {
            throw translate("执行回填", e);
        }
    }

    public VerifyResult verify() {
        long started = System.nanoTime();
        try {
            List<VerifyCheck> checks = jdbcTemplate.query(
                    "SELECT check_name, passed, detail FROM meta.verify_orders()",
                    (rs, rowNum) -> new VerifyCheck(
                            rs.getString("check_name"),
                            rs.getBoolean("passed"),
                            rs.getString("detail")));
            long durationMs = (System.nanoTime() - started) / 1_000_000;
            return VerifyResult.fromChecks(checks, durationMs, Instant.now());
        } catch (Exception e) {
            throw translate("执行一致性校验", e);
        }
    }

    public String switchTarget(Target target, boolean force) {
        try {
            return jdbcTemplate.queryForObject(
                    "SELECT meta.switch_orders(?, ?)",
                    String.class,
                    target.value(),
                    force);
        } catch (Exception e) {
            Throwable root = rootCause(e);
            if (root instanceof SQLException sqlException && "P0001".equals(sqlException.getSQLState())) {
                throw SyncException.gate(sqlException.getMessage());
            }
            throw translate("切换读入口", e);
        }
    }

    public long writeOrder(OrderRequest request) {
        try {
            Long id = jdbcTemplate.queryForObject("""
                            INSERT INTO api.orders (customer_id, amount, status, currency, note)
                            VALUES (?, ?, ?, ?, ?)
                            RETURNING id
                            """,
                    Long.class,
                    request.customerId(),
                    request.amount(),
                    request.status(),
                    request.currency(),
                    request.note());
            if (id == null) {
                throw new SyncException("PostgreSQL 写入未返回 id", org.springframework.http.HttpStatus.BAD_GATEWAY);
            }
            return id;
        } catch (SyncException e) {
            throw e;
        } catch (Exception e) {
            throw translate("写入订单", e);
        }
    }

    private EngineSnapshot mapSnapshot(ResultSet rs) throws SQLException {
        String activeTarget = rs.getString("active_target");
        Timestamp switchedAt = rs.getTimestamp("switched_at");
        TableMetrics blue = new TableMetrics(
                rs.getLong("blue_rows"),
                safeDecimal(rs.getBigDecimal("blue_sum")),
                rs.getLong("blue_max_id"));
        TableMetrics green = new TableMetrics(
                rs.getLong("green_rows"),
                safeDecimal(rs.getBigDecimal("green_sum")),
                rs.getLong("green_max_id"));
        Timestamp completedAt = rs.getTimestamp("backfill_completed_at");
        Timestamp updatedAt = rs.getTimestamp("backfill_updated_at");
        BackfillProgress progress = BackfillProgress.of(
                rs.getLong("backfill_last_id"),
                blue.maxId(),
                completedAt != null,
                updatedAt == null ? null : updatedAt.toInstant());
        return new EngineSnapshot(
                activeTarget == null ? Target.BLUE : Target.parse(activeTarget),
                switchedAt == null ? null : switchedAt.toInstant(),
                blue,
                green,
                progress);
    }

    private BigDecimal safeDecimal(BigDecimal value) {
        return value == null ? BigDecimal.ZERO : value;
    }

    private SyncException translate(String action, Exception e) {
        return SyncException.database(Engine.PG, action, e);
    }

    private Throwable rootCause(Throwable throwable) {
        Throwable current = throwable;
        while (current.getCause() != null && current.getCause() != current) {
            current = current.getCause();
        }
        return current;
    }
}
