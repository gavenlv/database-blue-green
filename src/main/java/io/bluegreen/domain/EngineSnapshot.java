package io.bluegreen.domain;

import java.time.Instant;

public record EngineSnapshot(
        Target activeTarget,
        Instant switchedAt,
        TableMetrics blue,
        TableMetrics green,
        BackfillProgress backfill
) {
}
