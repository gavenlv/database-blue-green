package io.bluegreen.config;

import org.springframework.boot.context.properties.ConfigurationProperties;

import java.time.Duration;
import java.util.ArrayList;
import java.util.List;

@ConfigurationProperties(prefix = "bluegreen")
public class BlueGreenProperties {

    private String environment = "local";
    private final Pg pg = new Pg();
    private final Ch ch = new Ch();
    private final Superset superset = new Superset();
    private final Migrations migrations = new Migrations();
    private final Scheduler scheduler = new Scheduler();
    private final Cors cors = new Cors();

    public String getEnvironment() {
        return environment;
    }

    public void setEnvironment(String environment) {
        this.environment = environment;
    }

    public Pg getPg() {
        return pg;
    }

    public Ch getCh() {
        return ch;
    }

    public Superset getSuperset() {
        return superset;
    }

    public Migrations getMigrations() {
        return migrations;
    }

    public Scheduler getScheduler() {
        return scheduler;
    }

    public Cors getCors() {
        return cors;
    }

    public static class Pg {
        private String url = "jdbc:postgresql://localhost:55432/bluegreen";
        private String username = "bg";
        private String password = "bg";
        private int poolSize = 10;
        private Duration connectionTimeout = Duration.ofSeconds(5);

        public String getUrl() {
            return url;
        }

        public void setUrl(String url) {
            this.url = url;
        }

        public String getUsername() {
            return username;
        }

        public void setUsername(String username) {
            this.username = username;
        }

        public String getPassword() {
            return password;
        }

        public void setPassword(String password) {
            this.password = password;
        }

        public int getPoolSize() {
            return poolSize;
        }

        public void setPoolSize(int poolSize) {
            this.poolSize = poolSize;
        }

        public Duration getConnectionTimeout() {
            return connectionTimeout;
        }

        public void setConnectionTimeout(Duration connectionTimeout) {
            this.connectionTimeout = connectionTimeout;
        }
    }

    public static class Ch {
        private String url = "jdbc:clickhouse://localhost:8123/bluegreen";
        private String username = "default";
        private String password = "";
        private int poolSize = 5;
        private Duration connectionTimeout = Duration.ofSeconds(5);

        public String getUrl() {
            return url;
        }

        public void setUrl(String url) {
            this.url = url;
        }

        public String getUsername() {
            return username;
        }

        public void setUsername(String username) {
            this.username = username;
        }

        public String getPassword() {
            return password;
        }

        public void setPassword(String password) {
            this.password = password;
        }

        public int getPoolSize() {
            return poolSize;
        }

        public void setPoolSize(int poolSize) {
            this.poolSize = poolSize;
        }

        public Duration getConnectionTimeout() {
            return connectionTimeout;
        }

        public void setConnectionTimeout(Duration connectionTimeout) {
            this.connectionTimeout = connectionTimeout;
        }
    }

    /**
     * Superset 元数据库连接：语义层蓝绿直接读写 dashboard / chart / dataset 元数据。
     */
    public static class Superset {
        private String url = "jdbc:postgresql://localhost:15434/superset";
        private String username = "superset";
        private String password = "superset";
        private int poolSize = 3;
        private Duration connectionTimeout = Duration.ofSeconds(5);

        public String getUrl() {
            return url;
        }

        public void setUrl(String url) {
            this.url = url;
        }

        public String getUsername() {
            return username;
        }

        public void setUsername(String username) {
            this.username = username;
        }

        public String getPassword() {
            return password;
        }

        public void setPassword(String password) {
            this.password = password;
        }

        public int getPoolSize() {
            return poolSize;
        }

        public void setPoolSize(int poolSize) {
            this.poolSize = poolSize;
        }

        public Duration getConnectionTimeout() {
            return connectionTimeout;
        }

        public void setConnectionTimeout(Duration connectionTimeout) {
            this.connectionTimeout = connectionTimeout;
        }
    }

    public static class Migrations {
        private boolean run = false;
        private boolean exitAfter = false;

        public boolean isRun() {
            return run;
        }

        public void setRun(boolean run) {
            this.run = run;
        }

        public boolean isExitAfter() {
            return exitAfter;
        }

        public void setExitAfter(boolean exitAfter) {
            this.exitAfter = exitAfter;
        }
    }

    public static class Scheduler {
        private boolean enabled = true;
        private Duration verifyInterval = Duration.ofMinutes(5);
        private Duration initialDelay = Duration.ofSeconds(30);

        public boolean isEnabled() {
            return enabled;
        }

        public void setEnabled(boolean enabled) {
            this.enabled = enabled;
        }

        public Duration getVerifyInterval() {
            return verifyInterval;
        }

        public void setVerifyInterval(Duration verifyInterval) {
            this.verifyInterval = verifyInterval;
        }

        public Duration getInitialDelay() {
            return initialDelay;
        }

        public void setInitialDelay(Duration initialDelay) {
            this.initialDelay = initialDelay;
        }
    }

    public static class Cors {
        private List<String> allowedOrigins = new ArrayList<>(List.of(
                "http://localhost:5173", "http://127.0.0.1:5173"));

        public List<String> getAllowedOrigins() {
            return allowedOrigins;
        }

        public void setAllowedOrigins(List<String> allowedOrigins) {
            this.allowedOrigins = allowedOrigins;
        }
    }
}
