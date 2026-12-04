package io.bluegreen.migration;

import io.bluegreen.config.BlueGreenProperties;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.boot.SpringApplication;
import org.springframework.context.ConfigurableApplicationContext;
import org.springframework.core.io.Resource;
import org.springframework.core.io.support.PathMatchingResourcePatternResolver;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;

import javax.sql.DataSource;
import java.nio.charset.StandardCharsets;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

@Component
public class SchemaMigrationRunner implements ApplicationRunner {

    private static final Logger log = LoggerFactory.getLogger(SchemaMigrationRunner.class);
    private static final long ADVISORY_LOCK_KEY = 727_274L;

    private final BlueGreenProperties properties;
    private final DataSource pgDataSource;
    private final JdbcTemplate chJdbc;
    private final SqlScriptSplitter splitter;
    private final ConfigurableApplicationContext applicationContext;

    public SchemaMigrationRunner(BlueGreenProperties properties,
                                 @Qualifier("pgDataSource") DataSource pgDataSource,
                                 @Qualifier("chJdbc") JdbcTemplate chJdbc,
                                 SqlScriptSplitter splitter,
                                 ConfigurableApplicationContext applicationContext) {
        this.properties = properties;
        this.pgDataSource = pgDataSource;
        this.chJdbc = chJdbc;
        this.splitter = splitter;
        this.applicationContext = applicationContext;
    }

    @Override
    public void run(ApplicationArguments args) {
        if (!properties.getMigrations().isRun()) {
            return;
        }
        log.info("开始执行数据库迁移");
        try {
            migratePostgres();
            migrateClickHouse();
            log.info("数据库迁移完成");
            if (properties.getMigrations().isExitAfter()) {
                log.info("迁移任务模式：退出应用");
                int code = SpringApplication.exit(applicationContext, () -> 0);
                System.exit(code);
            }
        } catch (Exception e) {
            log.error("数据库迁移失败", e);
            if (properties.getMigrations().isExitAfter()) {
                int code = SpringApplication.exit(applicationContext, () -> 1);
                System.exit(code);
            }
            throw new IllegalStateException("数据库迁移失败: " + e.getMessage(), e);
        }
    }

    private void migratePostgres() throws Exception {
        List<Resource> resources = resources("classpath*:migrations/pg/V*.sql");
        try (Connection connection = pgDataSource.getConnection()) {
            connection.setAutoCommit(false);
            try (Statement statement = connection.createStatement()) {
                statement.execute("SELECT pg_advisory_lock(" + ADVISORY_LOCK_KEY + ")");
            }
            try {
                try (Statement statement = connection.createStatement()) {
                    statement.execute("""
                            CREATE SCHEMA IF NOT EXISTS meta;
                            CREATE TABLE IF NOT EXISTS meta.schema_migrations (
                                version    text PRIMARY KEY,
                                applied_at timestamptz NOT NULL DEFAULT now()
                            )
                            """);
                }
                connection.commit();

                Set<String> applied = appliedVersionsPostgres(connection);
                for (Resource resource : resources) {
                    String version = versionOf(resource);
                    if (applied.contains(version)) {
                        log.info("[pg] 跳过 {}", version);
                        continue;
                    }
                    log.info("[pg] 应用 {}", version);
                    String sql = resource.getContentAsString(StandardCharsets.UTF_8);
                    try (Statement statement = connection.createStatement()) {
                        statement.execute(sql);
                    }
                    try (PreparedStatement insert = connection.prepareStatement(
                            "INSERT INTO meta.schema_migrations (version) VALUES (?)")) {
                        insert.setString(1, version);
                        insert.executeUpdate();
                    }
                    connection.commit();
                }
            } catch (Exception e) {
                connection.rollback();
                throw e;
            } finally {
                try (Statement statement = connection.createStatement()) {
                    statement.execute("SELECT pg_advisory_unlock(" + ADVISORY_LOCK_KEY + ")");
                }
                connection.commit();
            }
        }
    }

    private Set<String> appliedVersionsPostgres(Connection connection) throws Exception {
        Set<String> versions = new HashSet<>();
        try (Statement statement = connection.createStatement();
             ResultSet resultSet = statement.executeQuery("SELECT version FROM meta.schema_migrations")) {
            while (resultSet.next()) {
                versions.add(resultSet.getString(1));
            }
        }
        return versions;
    }

    private void migrateClickHouse() throws Exception {
        List<Resource> resources = resources("classpath*:migrations/ch/V*.sql");
        chJdbc.execute("CREATE DATABASE IF NOT EXISTS bluegreen");
        chJdbc.execute("""
                CREATE TABLE IF NOT EXISTS bluegreen.schema_migrations (
                    engine     String,
                    version    String,
                    applied_at DateTime64(3) DEFAULT now64(3)
                )
                ENGINE = ReplacingMergeTree(applied_at)
                ORDER BY (engine, version)
                """);
        Set<String> applied = new HashSet<>(chJdbc.queryForList(
                "SELECT version FROM bluegreen.schema_migrations FINAL WHERE engine = 'ch'", String.class));

        for (Resource resource : resources) {
            String version = versionOf(resource);
            if (applied.contains(version)) {
                log.info("[ch] 跳过 {}", version);
                continue;
            }
            log.info("[ch] 应用 {}", version);
            String sql = resource.getContentAsString(StandardCharsets.UTF_8);
            for (String statement : splitter.split(sql)) {
                chJdbc.execute(statement);
            }
            chJdbc.update(
                    "INSERT INTO bluegreen.schema_migrations (engine, version, applied_at) VALUES ('ch', ?, now64(3))",
                    version);
        }
    }

    private List<Resource> resources(String pattern) throws Exception {
        PathMatchingResourcePatternResolver resolver = new PathMatchingResourcePatternResolver();
        List<Resource> resources = new ArrayList<>(Arrays.asList(resolver.getResources(pattern)));
        resources.sort(Comparator.comparing(Resource::getFilename));
        return resources;
    }

    private String versionOf(Resource resource) {
        String filename = resource.getFilename();
        if (filename == null) {
            throw new IllegalStateException("迁移脚本缺少文件名: " + resource);
        }
        return filename.endsWith(".sql") ? filename.substring(0, filename.length() - 4) : filename;
    }
}
