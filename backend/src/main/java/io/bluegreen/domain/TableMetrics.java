package io.bluegreen.domain;

import java.math.BigDecimal;

public record TableMetrics(long rows, BigDecimal amountSum, long maxId) {

    public static TableMetrics empty() {
        return new TableMetrics(0, BigDecimal.ZERO, 0);
    }
}
