package io.bluegreen.health;

import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.actuate.health.Health;
import org.springframework.boot.actuate.health.HealthIndicator;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;

@Component("superset")
public class SupersetHealthIndicator implements HealthIndicator {

    private final JdbcTemplate jdbcTemplate;

    public SupersetHealthIndicator(@Qualifier("ssJdbc") JdbcTemplate jdbcTemplate) {
        this.jdbcTemplate = jdbcTemplate;
    }

    @Override
    public Health health() {
        try {
            // 服务账号只被授予语义层相关表的权限，这里用发布状态表探活
            Integer targets = jdbcTemplate.queryForObject(
                    "SELECT count(*) FROM bluegreen.ss_state", Integer.class);
            return Health.up()
                    .withDetail("engine", "superset")
                    .withDetail("states", targets)
                    .build();
        } catch (Exception e) {
            return Health.down(e).withDetail("engine", "superset").build();
        }
    }
}
