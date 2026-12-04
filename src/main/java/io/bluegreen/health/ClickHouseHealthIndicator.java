package io.bluegreen.health;

import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.actuate.health.Health;
import org.springframework.boot.actuate.health.HealthIndicator;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;

@Component("clickhouse")
public class ClickHouseHealthIndicator implements HealthIndicator {

    private final JdbcTemplate jdbcTemplate;

    public ClickHouseHealthIndicator(@Qualifier("chJdbc") JdbcTemplate jdbcTemplate) {
        this.jdbcTemplate = jdbcTemplate;
    }

    @Override
    public Health health() {
        try {
            jdbcTemplate.queryForObject("SELECT 1", Integer.class);
            return Health.up().withDetail("engine", "clickhouse").build();
        } catch (Exception e) {
            return Health.down(e).withDetail("engine", "clickhouse").build();
        }
    }
}
