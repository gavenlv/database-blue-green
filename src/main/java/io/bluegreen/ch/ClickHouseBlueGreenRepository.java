package io.bluegreen.ch;

import io.bluegreen.domain.Engine;
import io.bluegreen.domain.EngineSnapshot;
import io.bluegreen.domain.OrderRequest;
import io.bluegreen.domain.Target;
import io.bluegreen.domain.TableMetrics;
import io.bluegreen.domain.BackfillProgress;
import io.bluegreen.domain.VerifyCheck;
import io.bluegreen.domain.VerifyResult;
import io.bluegreen.error.SyncException;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.math.BigDecimal;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.Instant;
import java.util.List;

@Repository
public class ClickHouseBlueGreenRepository {

    private static final int MAX_BACKFILL_BATCHES = 10_000;

    private static final String SNAPSHOT_SQL = """
            SELECT
                (SELECT active_target FROM bluegreen.bluegreen_state FINAL
                 WHERE name = 'orders' ORDER BY switched_at DESC LIMIT 1) AS active_target,
                (SELECT toUnixTimestamp64Milli(switched_at) FROM bluegreen.bluegreen_state FINAL
                 WHERE name = 'orders' ORDER BY switched_at DESC LIMIT 1) AS switched_at_ms,
                (SELECT count() FROM bluegreen.orders_blue FINAL) AS blue_rows,
                (SELECT sum(amount) FROM bluegreen.orders_blue FINAL) AS blue_sum,
                (SELECT ifNull(max(id), 0) FROM bluegreen.orders_blue FINAL) AS blue_max_id,
                (SELECT count() FROM bluegreen.orders_green FINAL) AS green_rows,
                (SELECT sum(amount) FROM bluegreen.orders_green FINAL) AS green_sum,
                (SELECT ifNull(max(id), 0) FROM bluegreen.orders_green FINAL) AS green_max_id,
                (SELECT last_id FROM bluegreen.backfill_progress FINAL
                 WHERE table_name = 'orders' ORDER BY updated_at DESC LIMIT 1) AS backfill_last_id,
                (SELECT completed FROM bluegreen.backfill_progress FINAL
                 WHERE table_name = 'orders' ORDER BY updated_at DESC LIMIT 1) AS backfill_completed,
                (SELECT toUnixTimestamp64Milli(updated_at) FROM bluegreen.backfill_progress FINAL
                 WHERE table_name = 'orders' ORDER BY updated_at DESC LIMIT 1) AS backfill_updated_ms
            """;

    private static final String VERIFY_TOTALS_SQL = """
            SELECT
                (SELECT count() FROM bluegreen.orders_blue FINAL) AS blue_rows,
                (SELECT count() FROM bluegreen.orders_green FINAL) AS green_rows,
                (SELECT sum(amount) FROM bluegreen.orders_blue FINAL) AS blue_sum,
                (SELECT sum(amount) FROM bluegreen.orders_green FINAL) AS green_sum
            """;

    private static final String CONTENT_DIFF_SQL = """
            SELECT
                (SELECT count() FROM (
                    SELECT id, customer_id, amount, status, created_at, currency, note, _version
                    FROM bluegreen.orders_blue FINAL
                    EXCEPT
                    SELECT id, customer_id, amount, status, created_at, currency, note, _version
                    FROM bluegreen.orders_green FINAL
                )) + (SELECT count() FROM (
                    SELECT id, customer_id, amount, status, created_at, currency, note, _version
                    FROM bluegreen.orders_green FINAL
                    EXCEPT
                    SELECT id, customer_id, amount, status, created_at, currency, note, _version
                    FROM bluegreen.orders_blue FINAL
                )) AS content_diff
            """;

    private final JdbcTemplate jdbcTemplate;

    public ClickHouseBlueGreenRepository(@Qualifier("chJdbc") JdbcTemplate jdbcTemplate) {
        this.jdbcTemplate = jdbcTemplate;
    }

    public EngineSnapshot snapshot() {
        try {
            return jdbcTemplate.queryForObject(SNAPSHOT_SQL, (rs, rowNum) -> mapSnapshot(rs));
        } catch (Exception e) {
            throw translate("读取状态", e);
        }
    }

    public BackfillProgress backfill(int batchSize) {
        try {
            long maxId = maxId();
            ChProgress current = progress();
            if (maxId <= 0) {
                saveProgress(0, true);
                return BackfillProgress.of(0, 0, true, Instant.now());
            }
            long lastId = Math.min(current.lastId(), maxId);
            int batches = 0;
            while (lastId < maxId) {
                if (++batches > MAX_BACKFILL_BATCHES) {
                    throw SyncException.badRequest("ClickHouse 回填批次超过上限，已中止");
                }
                long next = Math.min(lastId + batchSize, maxId);
                jdbcTemplate.update("""
                                INSERT INTO bluegreen.orders_green
                                    (id, customer_id, amount, status, created_at, currency, note, _version)
                                SELECT id, customer_id, amount, status, created_at, currency, note, _version
                                FROM bluegreen.orders_blue FINAL
                                WHERE id > ? AND id <= ?
                                """,
                        lastId, next);
                lastId = next;
                saveProgress(lastId, false);
            }
            saveProgress(maxId, true);
            return BackfillProgress.of(maxId, maxId, true, Instant.now());
        } catch (SyncException e) {
            throw e;
        } catch (Exception e) {
            throw translate("执行回填", e);
        }
    }

    public VerifyResult verify() {
        long started = System.nanoTime();
        try {
            VerifyTotals totals = jdbcTemplate.queryForObject(VERIFY_TOTALS_SQL,
                    (rs, rowNum) -> new VerifyTotals(
                            rs.getLong("blue_rows"),
                            rs.getLong("green_rows"),
                            safeDecimal(rs.getBigDecimal("blue_sum")),
                            safeDecimal(rs.getBigDecimal("green_sum"))));
            if (totals == null) {
                throw new IllegalStateException("ClickHouse 校验未返回结果");
            }
            long contentDiff = jdbcTemplate.queryForObject(CONTENT_DIFF_SQL, Long.class);
            long durationMs = (System.nanoTime() - started) / 1_000_000;

            List<VerifyCheck> checks = List.of(
                    new VerifyCheck("row_count", totals.blueRows == totals.greenRows,
                            "blue=%d green=%d".formatted(totals.blueRows, totals.greenRows)),
                    new VerifyCheck("amount_sum", totals.blueSum.compareTo(totals.greenSum) == 0,
                            "blue=%s green=%s".formatted(totals.blueSum.toPlainString(),
                                    totals.greenSum.toPlainString())),
                    new VerifyCheck("content_diff", contentDiff == 0,
                            "差异行数=%d".formatted(contentDiff)));
            return VerifyResult.fromChecks(checks, durationMs, Instant.now());
        } catch (Exception e) {
            throw translate("执行一致性校验", e);
        }
    }

    public String switchTarget(Target target, boolean force) {
        try {
            if (target == Target.GREEN && !force) {
                ChProgress progress = progress();
                if (!progress.completed()) {
                    throw SyncException.gate(
                            "ClickHouse 回填尚未完成（last_id=%d），拒绝切换；确需强切请开启 force"
                                    .formatted(progress.lastId()));
                }
                VerifyResult verification = verify();
                if (!verification.passed()) {
                    throw SyncException.gate("ClickHouse 一致性校验未通过，拒绝切换；确需强切请开启 force");
                }
            }
            String table = target == Target.GREEN ? "bluegreen.orders_green" : "bluegreen.orders_blue";
            jdbcTemplate.execute("""
                    CREATE OR REPLACE VIEW bluegreen.api_orders AS
                    SELECT id, customer_id, amount, status, created_at, currency, note
                    FROM %s FINAL
                    """.formatted(table));
            saveState(target);
            return "已切换到 %s".formatted(target.value());
        } catch (SyncException e) {
            throw e;
        } catch (Exception e) {
            throw translate("切换读入口", e);
        }
    }

    public ChWriteResult writeOrder(OrderRequest request) {
        try {
            long version = nextVersion();
            Long id = jdbcTemplate.queryForObject("SELECT generateSnowflakeID()", Long.class);
            if (id == null) {
                throw new IllegalStateException("ClickHouse 未返回雪花 id");
            }
            long createdAtMillis = System.currentTimeMillis();
            insertOrder("bluegreen.orders_blue", id, request, createdAtMillis, version);
            insertOrder("bluegreen.orders_green", id, request, createdAtMillis, version);
            return new ChWriteResult(id, version, Instant.ofEpochMilli(createdAtMillis));
        } catch (SyncException e) {
            throw e;
        } catch (Exception e) {
            throw translate("双写订单", e);
        }
    }

    private void insertOrder(String table, long id, OrderRequest request, long createdAtMillis, long version) {
        jdbcTemplate.update("""
                        INSERT INTO %s
                            (id, customer_id, amount, status, created_at, currency, note, _version)
                        VALUES (?, ?, ?, ?, fromUnixTimestamp64Milli(?, 'UTC'), ?, ?, ?)
                        """.formatted(table),
                id,
                request.customerId(),
                request.amount(),
                request.status(),
                createdAtMillis,
                request.currency(),
                request.note(),
                version);
    }

    private long maxId() {
        Long maxId = jdbcTemplate.queryForObject(
                "SELECT ifNull(max(id), 0) FROM bluegreen.orders_blue FINAL", Long.class);
        return maxId == null ? 0 : maxId;
    }

    private ChProgress progress() {
        return jdbcTemplate.query("""
                        SELECT last_id, completed, toUnixTimestamp64Milli(updated_at) AS updated_ms
                        FROM bluegreen.backfill_progress FINAL
                        WHERE table_name = 'orders'
                        ORDER BY updated_at DESC
                        LIMIT 1
                        """,
                (rs, rowNum) -> new ChProgress(
                        rs.getLong("last_id"),
                        rs.getInt("completed") == 1,
                        toInstant(rs, "updated_ms")))
                .stream()
                .findFirst()
                .orElse(new ChProgress(0, false, null));
    }

    private void saveProgress(long lastId, boolean completed) {
        long timestamp = nextTimestamp("bluegreen.backfill_progress", "updated_at");
        jdbcTemplate.update("""
                        INSERT INTO bluegreen.backfill_progress
                            (table_name, last_id, completed, updated_at)
                        VALUES ('orders', ?, ?, fromUnixTimestamp64Milli(?, 'UTC'))
                        """,
                lastId,
                completed ? 1 : 0,
                timestamp);
    }

    private void saveState(Target target) {
        long timestamp = nextTimestamp("bluegreen.bluegreen_state", "switched_at");
        jdbcTemplate.update("""
                        INSERT INTO bluegreen.bluegreen_state
                            (name, active_target, switched_at)
                        VALUES ('orders', ?, fromUnixTimestamp64Milli(?, 'UTC'))
                        """,
                target.value(),
                timestamp);
    }

    private long nextTimestamp(String table, String column) {
        Long timestamp = jdbcTemplate.queryForObject("""
                SELECT greatest(
                    toUnixTimestamp64Milli(now64(3)),
                    toUnixTimestamp64Milli(ifNull(max(%s), toDateTime64(0, 3, 'UTC'))) + 1
                ) AS ts_ms
                FROM %s
                """.formatted(column, table), Long.class);
        return timestamp == null ? System.currentTimeMillis() : timestamp;
    }

    private long nextVersion() {
        Long version = jdbcTemplate.queryForObject("""
                SELECT greatest(
                    toUInt64(toUnixTimestamp64Micro(now64(6))),
                    ifNull((SELECT max(_version) FROM bluegreen.orders_blue), 0) + 1
                ) AS version
                """, Long.class);
        return version == null ? System.currentTimeMillis() * 1000 : version;
    }

    private EngineSnapshot mapSnapshot(ResultSet rs) throws SQLException {
        String activeTarget = rs.getString("active_target");
        Long switchedAt = nullableLong(rs, "switched_at_ms");
        TableMetrics blue = new TableMetrics(
                rs.getLong("blue_rows"),
                safeDecimal(rs.getBigDecimal("blue_sum")),
                rs.getLong("blue_max_id"));
        TableMetrics green = new TableMetrics(
                rs.getLong("green_rows"),
                safeDecimal(rs.getBigDecimal("green_sum")),
                rs.getLong("green_max_id"));
        boolean completed = rs.getInt("backfill_completed") == 1;
        Long updatedMs = nullableLong(rs, "backfill_updated_ms");
        BackfillProgress progress = BackfillProgress.of(
                rs.getLong("backfill_last_id"),
                blue.maxId(),
                completed,
                updatedMs == null ? null : Instant.ofEpochMilli(updatedMs));
        return new EngineSnapshot(
                activeTarget == null ? Target.BLUE : Target.parse(activeTarget),
                switchedAt == null ? null : Instant.ofEpochMilli(switchedAt),
                blue,
                green,
                progress);
    }

    private Instant toInstant(ResultSet rs, String column) throws SQLException {
        Long millis = nullableLong(rs, column);
        return millis == null ? null : Instant.ofEpochMilli(millis);
    }

    private Long nullableLong(ResultSet rs, String column) throws SQLException {
        long value = rs.getLong(column);
        return rs.wasNull() ? null : value;
    }

    private BigDecimal safeDecimal(BigDecimal value) {
        return value == null ? BigDecimal.ZERO : value;
    }

    private SyncException translate(String action, Exception e) {
        return SyncException.database(Engine.CH, action, e);
    }

    private record VerifyTotals(long blueRows, long greenRows, BigDecimal blueSum, BigDecimal greenSum) {
    }

    private record ChProgress(long lastId, boolean completed, Instant updatedAt) {
    }

    public record ChWriteResult(long id, long version, Instant createdAt) {
    }
}
