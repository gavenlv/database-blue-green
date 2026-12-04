package io.bluegreen.domain;

import java.time.Instant;
import java.util.List;

public record SyncStatus(
        Instant timestamp,
        String environment,
        String version,
        boolean healthy,
        boolean synchronizedState,
        boolean operationInProgress,
        OperationRecord currentOperation,
        List<EngineStatus> engines,
        List<OperationRecord> recentOperations
) {

    public SyncStatus {
        engines = engines == null ? List.of() : List.copyOf(engines);
        recentOperations = recentOperations == null ? List.of() : List.copyOf(recentOperations);
    }
}
