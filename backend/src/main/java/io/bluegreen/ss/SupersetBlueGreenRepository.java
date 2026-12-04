package io.bluegreen.ss;

import io.bluegreen.domain.BackfillProgress;
import io.bluegreen.domain.Engine;
import io.bluegreen.domain.ObjectMetrics;
import io.bluegreen.domain.SupersetSnapshot;
import io.bluegreen.domain.Target;
import io.bluegreen.domain.VerifyCheck;
import io.bluegreen.domain.VerifyResult;
import io.bluegreen.error.SyncException;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.List;

/**
 * Superset 语义层蓝绿：直接读写运行中实例的元数据库。
 * 对象：dataset（public.tables）、chart（public.slices）、dashboard（public.dashboards / dashboard_slices）。
 */
@Repository
public class SupersetBlueGreenRepository {

    private static final String SNAPSHOT_SQL = """
            SELECT
                (SELECT active_target FROM bluegreen.ss_state WHERE name = 'semantic') AS active_target,
                (SELECT switched_at FROM bluegreen.ss_state WHERE name = 'semantic') AS switched_at,
                (SELECT count(*) FROM bluegreen.ss_plan WHERE kind = 'dataset' AND blue_id IS NOT NULL) AS blue_datasets,
                (SELECT count(*) FROM bluegreen.ss_plan WHERE kind = 'chart' AND blue_id IS NOT NULL) AS blue_charts,
                (SELECT count(DISTINCT ds.dashboard_id)
                   FROM public.dashboard_slices AS ds
                   JOIN bluegreen.ss_plan AS p
                     ON p.kind = 'chart' AND (p.blue_id = ds.slice_id OR p.green_id = ds.slice_id)) AS blue_dashboards,
                (SELECT count(*) FROM bluegreen.ss_plan
                  WHERE kind = 'dataset' AND (green_id IS NOT NULL OR mode = 'repoint')) AS green_datasets,
                (SELECT count(*) FROM bluegreen.ss_plan WHERE kind = 'chart' AND green_id IS NOT NULL) AS green_charts,
                (SELECT count(DISTINCT ds.dashboard_id)
                   FROM public.dashboard_slices AS ds
                   JOIN bluegreen.ss_plan AS p
                     ON p.kind = 'chart' AND (p.blue_id = ds.slice_id OR p.green_id = ds.slice_id)) AS green_dashboards,
                (SELECT coalesce(sum(total_objects), 0) FROM bluegreen.ss_progress) AS total_objects,
                (SELECT coalesce(sum(replicated_objects), 0) FROM bluegreen.ss_progress) AS replicated_objects,
                (SELECT count(*) FROM bluegreen.ss_progress WHERE completed_at IS NULL) AS pending_targets,
                (SELECT max(updated_at) FROM bluegreen.ss_progress) AS updated_at
            """;

    private final JdbcTemplate jdbcTemplate;

    public SupersetBlueGreenRepository(@Qualifier("ssJdbc") JdbcTemplate jdbcTemplate) {
        this.jdbcTemplate = jdbcTemplate;
    }

    public SupersetSnapshot snapshot() {
        try {
            return jdbcTemplate.queryForObject(SNAPSHOT_SQL, (rs, rowNum) -> mapSnapshot(rs));
        } catch (Exception e) {
            throw translate("读取语义层状态", e);
        }
    }

    /**
     * 同步：把 blue 物理表变化镜像到 green，并重新发现 / 刷新用户保存的对象。
     */
    public int sync() {
        try {
            Integer count = jdbcTemplate.queryForObject(
                    "SELECT count(*) FROM bluegreen.ss_sync()", Integer.class);
            return count == null ? 0 : count;
        } catch (Exception e) {
            throw translate("同步影子对象", e);
        }
    }

    public VerifyResult verify() {
        long started = System.nanoTime();
        try {
            List<VerifyCheck> checks = jdbcTemplate.query(
                    "SELECT check_name, passed, detail FROM bluegreen.ss_verify()",
                    (rs, rowNum) -> new VerifyCheck(
                            rs.getString("check_name"),
                            rs.getBoolean("passed"),
                            rs.getString("detail")));
            long durationMs = (System.nanoTime() - started) / 1_000_000;
            return VerifyResult.fromChecks(checks, durationMs, Instant.now());
        } catch (Exception e) {
            throw translate("执行语义层校验", e);
        }
    }

    public String switchTarget(Target target, boolean force) {
        try {
            return jdbcTemplate.queryForObject(
                    "SELECT bluegreen.ss_switch(?, ?)",
                    String.class,
                    target.value(),
                    force);
        } catch (Exception e) {
            Throwable root = rootCause(e);
            if (root.getMessage() != null && root.getMessage().contains("拒绝切换")) {
                throw SyncException.gate(root.getMessage());
            }
            throw translate("切换语义层读入口", e);
        }
    }

    private SupersetSnapshot mapSnapshot(ResultSet rs) throws SQLException {
        String activeTarget = rs.getString("active_target");
        Timestamp switchedAt = rs.getTimestamp("switched_at");
        Timestamp updatedAt = rs.getTimestamp("updated_at");
        ObjectMetrics blue = new ObjectMetrics(
                rs.getLong("blue_datasets"),
                rs.getLong("blue_charts"),
                rs.getLong("blue_dashboards"));
        ObjectMetrics green = new ObjectMetrics(
                rs.getLong("green_datasets"),
                rs.getLong("green_charts"),
                rs.getLong("green_dashboards"));
        long total = rs.getLong("total_objects");
        long replicated = rs.getLong("replicated_objects");
        boolean completed = rs.getInt("pending_targets") == 0 && total > 0;
        BackfillProgress progress = BackfillProgress.of(
                replicated,
                total,
                completed,
                updatedAt == null ? null : updatedAt.toInstant());
        return new SupersetSnapshot(
                activeTarget == null ? Target.BLUE : Target.parse(activeTarget),
                switchedAt == null ? null : switchedAt.toInstant(),
                blue,
                green,
                progress);
    }

    private SyncException translate(String action, Exception e) {
        return SyncException.database(Engine.SS, action, e);
    }

    private Throwable rootCause(Throwable throwable) {
        Throwable current = throwable;
        while (current.getCause() != null && current.getCause() != current) {
            current = current.getCause();
        }
        return current;
    }
}
