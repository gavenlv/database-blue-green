package io.bluegreen.domain;

import java.time.Instant;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.Map;

public record OperationRecord(
        long id,
        String type,
        String status,
        String engineScope,
        String message,
        Map<String, Object> detail,
        Instant startedAt,
        Instant finishedAt,
        long durationMs
) {

    public OperationRecord {
        detail = detail == null
                ? Map.of()
                : Collections.unmodifiableMap(new LinkedHashMap<>(detail));
    }

    public OperationRecord running() {
        return new OperationRecord(id, type, "RUNNING", engineScope, message, detail, startedAt, null, 0);
    }

    public OperationRecord succeeded(Map<String, Object> resultDetail, Instant end) {
        return new OperationRecord(0, type, "SUCCEEDED", engineScope, message, resultDetail, startedAt, end,
                Math.max(0, java.time.Duration.between(startedAt, end).toMillis()));
    }

    public OperationRecord failed(String failureMessage, Map<String, Object> resultDetail, Instant end) {
        return new OperationRecord(0, type, "FAILED", engineScope, failureMessage, resultDetail, startedAt, end,
                Math.max(0, java.time.Duration.between(startedAt, end).toMillis()));
    }

    public OperationRecord partial(String partialMessage, Map<String, Object> resultDetail, Instant end) {
        return new OperationRecord(0, type, "PARTIAL", engineScope, partialMessage, resultDetail, startedAt, end,
                Math.max(0, java.time.Duration.between(startedAt, end).toMillis()));
    }
}
