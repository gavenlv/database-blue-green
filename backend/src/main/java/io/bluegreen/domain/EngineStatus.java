package io.bluegreen.domain;

import java.math.BigDecimal;
import java.time.Instant;
import java.util.List;

public record EngineStatus(
        Engine engine,
        String displayName,
        boolean reachable,
        Target activeTarget,
        Instant switchedAt,
        TableMetrics blue,
        TableMetrics green,
        long rowDiff,
        BigDecimal amountDiff,
        BackfillProgress backfill,
        VerifyResult lastVerification,
        boolean inSync,
        List<String> issues,
        String error,
        // Superset 语义层专用：blue / green 两侧 dataset、chart、dashboard 数量
        ObjectMetrics blueObjects,
        ObjectMetrics greenObjects
) {

    public EngineStatus {
        issues = issues == null ? List.of() : List.copyOf(issues);
    }
}
