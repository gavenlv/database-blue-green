package io.bluegreen.domain;

import java.time.Instant;

public record BackfillProgress(
        long lastId,
        long maxId,
        double percent,
        boolean completed,
        Instant updatedAt
) {

    public static BackfillProgress of(long lastId, long maxId, boolean completed, Instant updatedAt) {
        double percent;
        if (completed) {
            percent = 100.0;
        } else {
            percent = maxId <= 0 ? 0.0 : Math.min(100.0, Math.round(lastId * 10000.0 / maxId) / 100.0);
        }
        return new BackfillProgress(lastId, maxId, percent, completed, updatedAt);
    }

    public static BackfillProgress empty() {
        return new BackfillProgress(0, 0, 0, false, null);
    }
}
