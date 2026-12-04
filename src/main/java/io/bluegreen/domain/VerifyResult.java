package io.bluegreen.domain;

import java.time.Instant;
import java.util.List;

public record VerifyResult(
        boolean passed,
        Instant verifiedAt,
        long durationMs,
        List<VerifyCheck> checks
) {

    public VerifyResult {
        checks = checks == null ? List.of() : List.copyOf(checks);
    }

    public static VerifyResult fromChecks(List<VerifyCheck> checks, long durationMs, Instant verifiedAt) {
        boolean passed = checks != null && !checks.isEmpty() && checks.stream().allMatch(VerifyCheck::passed);
        return new VerifyResult(passed, verifiedAt, durationMs, checks);
    }
}
