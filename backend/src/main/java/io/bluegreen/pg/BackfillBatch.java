package io.bluegreen.pg;

public record BackfillBatch(int processed, long lastId, boolean finished) {
}
