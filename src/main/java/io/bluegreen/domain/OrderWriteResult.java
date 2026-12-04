package io.bluegreen.domain;

import java.time.Instant;

public record OrderWriteResult(long pgId, long chId, long chVersion, Instant createdAt) {
}
