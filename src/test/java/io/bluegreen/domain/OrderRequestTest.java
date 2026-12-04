package io.bluegreen.domain;

import jakarta.validation.ConstraintViolation;
import jakarta.validation.Validation;
import jakarta.validation.Validator;
import jakarta.validation.ValidatorFactory;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import java.math.BigDecimal;
import java.util.Set;

import static org.assertj.core.api.Assertions.assertThat;

@DisplayName("订单写入请求校验")
class OrderRequestTest {

    private static ValidatorFactory validatorFactory;
    private static Validator validator;

    @BeforeAll
    static void setUp() {
        validatorFactory = Validation.buildDefaultValidatorFactory();
        validator = validatorFactory.getValidator();
    }

    @AfterAll
    static void tearDown() {
        validatorFactory.close();
    }

    @Test
    @DisplayName("合法请求应通过校验，并为可选字段补默认值")
    void shouldApplyDefaults() {
        OrderRequest request = new OrderRequest(1L, new BigDecimal("12.34"), null, null, null);

        Set<ConstraintViolation<OrderRequest>> violations = validator.validate(request);

        assertThat(violations).isEmpty();
        assertThat(request.status()).isEqualTo("created");
        assertThat(request.currency()).isEqualTo("CNY");
        assertThat(request.note()).isEmpty();
    }

    @Test
    @DisplayName("金额必须大于 0 且最多两位小数")
    void shouldRejectInvalidAmount() {
        OrderRequest zero = new OrderRequest(1L, BigDecimal.ZERO, "created", "CNY", "");
        OrderRequest tooManyDecimals = new OrderRequest(1L, new BigDecimal("1.234"), "created", "CNY", "");

        assertThat(validator.validate(zero)).isNotEmpty();
        assertThat(validator.validate(tooManyDecimals)).isNotEmpty();
    }

    @Test
    @DisplayName("客户 id 不能为空")
    void shouldRejectMissingCustomer() {
        OrderRequest request = new OrderRequest(null, new BigDecimal("1.00"), "created", "CNY", "");

        assertThat(validator.validate(request)).isNotEmpty();
    }
}
