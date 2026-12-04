package io.bluegreen.audit;

import com.fasterxml.jackson.core.type.TypeReference;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.bluegreen.domain.Engine;
import io.bluegreen.domain.OperationRecord;
import io.bluegreen.domain.VerifyCheck;
import io.bluegreen.domain.VerifyResult;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.sql.Timestamp;
import java.time.Instant;
import java.util.EnumMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

@Repository
public class AuditRepository {

    private static final Logger log = LoggerFactory.getLogger(AuditRepository.class);
    private static final TypeReference<List<VerifyCheck>> CHECK_LIST = new TypeReference<>() {
    };
    private static final TypeReference<Map<String, Object>> DETAIL_MAP = new TypeReference<>() {
    };

    private final JdbcTemplate jdbcTemplate;
    private final ObjectMapper objectMapper;

    public AuditRepository(@Qualifier("pgJdbc") JdbcTemplate jdbcTemplate, ObjectMapper objectMapper) {
        this.jdbcTemplate = jdbcTemplate;
        this.objectMapper = objectMapper;
    }

    public void saveVerification(Engine engine, VerifyResult result) {
        try {
            jdbcTemplate.update("""
                            INSERT INTO meta.sync_verifications
                                (engine, passed, checks, verified_at, duration_ms)
                            VALUES (?, ?, ?::jsonb, ?, ?)
                            """,
                    engine.name(),
                    result.passed(),
                    objectMapper.writeValueAsString(result.checks()),
                    Timestamp.from(result.verifiedAt()),
                    result.durationMs());
        } catch (Exception e) {
            log.warn("写入 {} 校验结果失败，状态页将缺少该次校验记录: {}", engine, e.getMessage());
        }
    }

    public Map<Engine, VerifyResult> latestVerifications() {
        try {
            List<Map.Entry<Engine, VerifyResult>> entries = jdbcTemplate.query("""
                            SELECT DISTINCT ON (engine) engine, passed, checks, verified_at, duration_ms
                            FROM meta.sync_verifications
                            ORDER BY engine, verified_at DESC, id DESC
                            """,
                    (rs, rowNum) -> Map.entry(
                            Engine.valueOf(rs.getString("engine")),
                            new VerifyResult(
                                    rs.getBoolean("passed"),
                                    rs.getTimestamp("verified_at").toInstant(),
                                    rs.getLong("duration_ms"),
                                    parseChecks(rs.getString("checks")))));
            Map<Engine, VerifyResult> result = new EnumMap<>(Engine.class);
            for (Map.Entry<Engine, VerifyResult> entry : entries) {
                result.put(entry.getKey(), entry.getValue());
            }
            return result;
        } catch (Exception e) {
            log.warn("读取最近校验结果失败: {}", e.getMessage());
            return Map.of();
        }
    }

    public OperationRecord saveOperation(OperationRecord record) {
        try {
            Long id = jdbcTemplate.queryForObject("""
                            INSERT INTO meta.sync_operations
                                (operation_type, status, engine_scope, message, detail,
                                 started_at, finished_at, duration_ms)
                            VALUES (?, ?, ?, ?, ?::jsonb, ?, ?, ?)
                            RETURNING id
                            """,
                    Long.class,
                    record.type(),
                    record.status(),
                    record.engineScope(),
                    record.message(),
                    objectMapper.writeValueAsString(record.detail()),
                    Timestamp.from(record.startedAt()),
                    Timestamp.from(record.finishedAt()),
                    record.durationMs());
            return new OperationRecord(
                    id == null ? 0 : id,
                    record.type(),
                    record.status(),
                    record.engineScope(),
                    record.message(),
                    record.detail(),
                    record.startedAt(),
                    record.finishedAt(),
                    record.durationMs());
        } catch (Exception e) {
            log.warn("写入操作历史失败: {}", e.getMessage());
            return record;
        }
    }

    public List<OperationRecord> recentOperations(int limit) {
        try {
            return jdbcTemplate.query("""
                            SELECT id, operation_type, status, engine_scope, message, detail,
                                   started_at, finished_at, duration_ms
                            FROM meta.sync_operations
                            ORDER BY started_at DESC, id DESC
                            LIMIT ?
                            """,
                    (rs, rowNum) -> new OperationRecord(
                            rs.getLong("id"),
                            rs.getString("operation_type"),
                            rs.getString("status"),
                            rs.getString("engine_scope"),
                            rs.getString("message"),
                            parseDetail(rs.getString("detail")),
                            rs.getTimestamp("started_at").toInstant(),
                            toInstant(rs.getTimestamp("finished_at")),
                            rs.getLong("duration_ms")),
                    limit);
        } catch (Exception e) {
            log.warn("读取操作历史失败: {}", e.getMessage());
            return List.of();
        }
    }

    private Map<String, Object> parseDetail(String json) {
        if (json == null || json.isBlank()) {
            return Map.of();
        }
        try {
            return new LinkedHashMap<>(objectMapper.readValue(json, DETAIL_MAP));
        } catch (Exception e) {
            return Map.of();
        }
    }

    private List<VerifyCheck> parseChecks(String json) {
        try {
            return objectMapper.readValue(json, CHECK_LIST);
        } catch (Exception e) {
            throw new IllegalStateException("无法解析校验结果 JSON", e);
        }
    }

    private Instant toInstant(Timestamp timestamp) {
        return timestamp == null ? null : timestamp.toInstant();
    }
}
