package io.bluegreen.domain;

import jakarta.validation.constraints.DecimalMin;
import jakarta.validation.constraints.Digits;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Positive;
import jakarta.validation.constraints.Size;

import java.math.BigDecimal;

public record OrderRequest(
        @NotNull @Positive Long customerId,
        @NotNull @DecimalMin("0.01") @Digits(integer = 10, fraction = 2) BigDecimal amount,
        @Size(max = 32) String status,
        @Size(min = 3, max = 3) String currency,
        @Size(max = 500) String note
) {

    public OrderRequest {
        status = status == null || status.isBlank() ? "created" : status;
        currency = currency == null || currency.isBlank() ? "CNY" : currency;
        note = note == null ? "" : note;
    }
}
