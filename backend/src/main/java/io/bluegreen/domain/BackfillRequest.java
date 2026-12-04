package io.bluegreen.domain;

public record BackfillRequest(String engine, Integer batchSize, Integer chBatchSize) {

    public static final int DEFAULT_BATCH_SIZE = 500;
    public static final int DEFAULT_CH_BATCH_SIZE = 50_000;
    public static final int MAX_BATCH_SIZE = 100_000;

    public EngineScope scope() {
        return EngineScope.parse(engine);
    }

    public int resolvedBatchSize() {
        return validate(batchSize == null ? DEFAULT_BATCH_SIZE : batchSize, "batchSize");
    }

    public int resolvedChBatchSize() {
        return validate(chBatchSize == null ? DEFAULT_CH_BATCH_SIZE : chBatchSize, "chBatchSize");
    }

    private int validate(int value, String name) {
        if (value < 1 || value > MAX_BATCH_SIZE) {
            throw new IllegalArgumentException(name + " 必须在 1 到 " + MAX_BATCH_SIZE + " 之间");
        }
        return value;
    }
}
