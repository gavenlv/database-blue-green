package io.bluegreen.domain;

import java.time.Instant;

/**
 * Superset 语义层快照：blue / green 两侧对象数量与影子对象复制进度。
 */
public record SupersetSnapshot(
        Target activeTarget,
        Instant switchedAt,
        ObjectMetrics blue,
        ObjectMetrics green,
        BackfillProgress progress
) {
}
