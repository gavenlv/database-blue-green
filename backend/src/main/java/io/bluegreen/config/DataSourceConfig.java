package io.bluegreen.config;

import com.zaxxer.hikari.HikariConfig;
import com.zaxxer.hikari.HikariDataSource;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.context.annotation.Primary;
import org.springframework.jdbc.core.JdbcTemplate;

import javax.sql.DataSource;

@Configuration
public class DataSourceConfig {

    @Bean(name = "pgDataSource", destroyMethod = "close")
    @Primary
    public DataSource pgDataSource(BlueGreenProperties properties) {
        BlueGreenProperties.Pg pg = properties.getPg();
        HikariConfig config = new HikariConfig();
        config.setPoolName("pg-pool");
        config.setJdbcUrl(pg.getUrl());
        config.setUsername(pg.getUsername());
        config.setPassword(pg.getPassword());
        config.setMaximumPoolSize(pg.getPoolSize());
        config.setMinimumIdle(1);
        config.setConnectionTimeout(pg.getConnectionTimeout().toMillis());
        // 数据库暂时不可用时也允许应用启动，监控页会显示 DOWN 而不是整体启动失败
        config.setInitializationFailTimeout(-1);
        config.setConnectionTestQuery("SELECT 1");
        return new HikariDataSource(config);
    }

    @Bean(name = "chDataSource", destroyMethod = "close")
    public DataSource chDataSource(BlueGreenProperties properties) {
        BlueGreenProperties.Ch ch = properties.getCh();
        HikariConfig config = new HikariConfig();
        config.setPoolName("ch-pool");
        config.setDriverClassName("com.clickhouse.jdbc.ClickHouseDriver");
        config.setJdbcUrl(ch.getUrl());
        config.setUsername(ch.getUsername());
        config.setPassword(ch.getPassword());
        config.setMaximumPoolSize(ch.getPoolSize());
        config.setMinimumIdle(0);
        config.setConnectionTimeout(ch.getConnectionTimeout().toMillis());
        config.setInitializationFailTimeout(-1);
        config.setConnectionTestQuery("SELECT 1");
        config.setAutoCommit(true);
        return new HikariDataSource(config);
    }

    @Bean(name = "ssDataSource", destroyMethod = "close")
    public DataSource ssDataSource(BlueGreenProperties properties) {
        BlueGreenProperties.Superset superset = properties.getSuperset();
        HikariConfig config = new HikariConfig();
        config.setPoolName("ss-pool");
        config.setJdbcUrl(superset.getUrl());
        config.setUsername(superset.getUsername());
        config.setPassword(superset.getPassword());
        config.setMaximumPoolSize(superset.getPoolSize());
        config.setMinimumIdle(0);
        config.setConnectionTimeout(superset.getConnectionTimeout().toMillis());
        config.setInitializationFailTimeout(-1);
        config.setConnectionTestQuery("SELECT 1");
        return new HikariDataSource(config);
    }

    @Bean(name = "pgJdbc")
    public JdbcTemplate pgJdbc(@Qualifier("pgDataSource") DataSource dataSource) {
        JdbcTemplate jdbcTemplate = new JdbcTemplate(dataSource);
        jdbcTemplate.setQueryTimeout(60);
        return jdbcTemplate;
    }

    @Bean(name = "chJdbc")
    public JdbcTemplate chJdbc(@Qualifier("chDataSource") DataSource dataSource) {
        JdbcTemplate jdbcTemplate = new JdbcTemplate(dataSource);
        jdbcTemplate.setQueryTimeout(120);
        return jdbcTemplate;
    }

    @Bean(name = "ssJdbc")
    public JdbcTemplate ssJdbc(@Qualifier("ssDataSource") DataSource dataSource) {
        JdbcTemplate jdbcTemplate = new JdbcTemplate(dataSource);
        jdbcTemplate.setQueryTimeout(60);
        return jdbcTemplate;
    }
}
