package io.bluegreen.sync;

import io.bluegreen.audit.AuditRepository;
import io.bluegreen.ch.ClickHouseBlueGreenRepository;
import io.bluegreen.config.BlueGreenProperties;
import io.bluegreen.domain.BackfillProgress;
import io.bluegreen.domain.Engine;
import io.bluegreen.domain.EngineSnapshot;
import io.bluegreen.domain.ObjectMetrics;
import io.bluegreen.domain.SupersetSnapshot;
import io.bluegreen.domain.SyncStatus;
import io.bluegreen.domain.TableMetrics;
import io.bluegreen.domain.Target;
import io.bluegreen.domain.VerifyCheck;
import io.bluegreen.domain.VerifyResult;
import io.bluegreen.pg.PostgresBlueGreenRepository;
import io.bluegreen.ss.SupersetBlueGreenRepository;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Nested;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.Mock;
import org.mockito.junit.jupiter.MockitoExtension;
import org.springframework.beans.factory.ObjectProvider;
import org.springframework.boot.info.BuildProperties;

import java.math.BigDecimal;
import java.time.Instant;
import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.Mockito.when;

@ExtendWith(MockitoExtension.class)
@DisplayName("同步状态聚合")
class StatusServiceTest {

    @Mock
    private PostgresBlueGreenRepository postgres;
    @Mock
    private ClickHouseBlueGreenRepository clickHouse;
    @Mock
    private SupersetBlueGreenRepository superset;
    @Mock
    private AuditRepository audit;
    @Mock
    private OperationService operationService;
    @Mock
    private ObjectProvider<BuildProperties> buildProperties;

    private StatusService statusService;

    @BeforeEach
    void setUp() {
        BlueGreenProperties properties = new BlueGreenProperties();
        properties.setEnvironment("test");
        statusService = new StatusService(
                postgres, clickHouse, superset, audit, operationService, properties, buildProperties);
    }

    @Nested
    @DisplayName("给定两侧数据完全一致且校验通过")
    class InSync {

        @Test
        @DisplayName("应返回健康且已同步")
        void shouldReportHealthyAndSynchronized() {
            when(audit.latestVerifications()).thenReturn(Map.of(
                    Engine.PG, verifyResult(true),
                    Engine.CH, verifyResult(true)));
            when(audit.recentOperations(20)).thenReturn(List.of());
            when(operationService.isRunning()).thenReturn(false);
            when(operationService.currentOperation()).thenReturn(null);
            when(postgres.snapshot()).thenReturn(snapshot(5_000, "2766959.71", 5_000, "2766959.71", true));
            when(clickHouse.snapshot()).thenReturn(snapshot(200_000, "109830000.00", 200_000, "109830000.00", true));
            when(superset.snapshot()).thenReturn(supersetSnapshot(true, ObjectMetrics.empty(), ObjectMetrics.empty()));

            SyncStatus status = statusService.currentStatus();

            assertThat(status.environment()).isEqualTo("test");
            assertThat(status.healthy()).isTrue();
            assertThat(status.synchronizedState()).isTrue();
            assertThat(status.engines()).hasSize(3);
            assertThat(status.engines()).allMatch(engine -> engine.inSync());
            assertThat(status.engines().get(0).issues()).isEmpty();
        }
    }

    @Nested
    @DisplayName("给定 PostgreSQL 不可用")
    class PostgresDown {

        @Test
        @DisplayName("应降级展示，不阻断 ClickHouse 状态")
        void shouldDegradeGracefully() {
            when(audit.latestVerifications()).thenReturn(Map.of(Engine.CH, verifyResult(true)));
            when(audit.recentOperations(20)).thenReturn(List.of());
            when(operationService.isRunning()).thenReturn(false);
            when(operationService.currentOperation()).thenReturn(null);
            when(postgres.snapshot()).thenThrow(new IllegalStateException("connection refused"));
            when(clickHouse.snapshot()).thenReturn(snapshot(200_000, "109830000.00", 200_000, "109830000.00", true));
            when(superset.snapshot()).thenReturn(supersetSnapshot(true, ObjectMetrics.empty(), ObjectMetrics.empty()));

            SyncStatus status = statusService.currentStatus();

            assertThat(status.healthy()).isFalse();
            assertThat(status.synchronizedState()).isFalse();
            assertThat(status.engines().get(0).reachable()).isFalse();
            assertThat(status.engines().get(0).error()).contains("connection refused");
            assertThat(status.engines().get(1).reachable()).isTrue();
        }
    }

    @Nested
    @DisplayName("给定蓝绿行数不一致")
    class RowMismatch {

        @Test
        @DisplayName("应标记未同步并给出差异说明")
        void shouldReportRowMismatch() {
            when(audit.latestVerifications()).thenReturn(Map.of());
            when(audit.recentOperations(20)).thenReturn(List.of());
            when(operationService.isRunning()).thenReturn(false);
            when(operationService.currentOperation()).thenReturn(null);
            when(postgres.snapshot()).thenReturn(snapshot(5_000, "100.00", 4_999, "100.00", false));
            when(clickHouse.snapshot()).thenReturn(snapshot(200_000, "100.00", 200_000, "100.00", true));
            when(superset.snapshot()).thenReturn(supersetSnapshot(true, ObjectMetrics.empty(), ObjectMetrics.empty()));

            SyncStatus status = statusService.currentStatus();

            assertThat(status.engines().get(0).inSync()).isFalse();
            assertThat(status.engines().get(0).issues())
                    .anyMatch(issue -> issue.contains("蓝绿行数相差 1"))
                    .anyMatch(issue -> issue.contains("历史回填未完成"));
        }
    }

    @Nested
    @DisplayName("给定最近校验未通过")
    class VerificationFailed {

        @Test
        @DisplayName("应把校验失败纳入未同步判断")
        void shouldIncludeFailedVerification() {
            when(audit.latestVerifications()).thenReturn(Map.of(
                    Engine.PG, verifyResult(false),
                    Engine.CH, verifyResult(true)));
            when(audit.recentOperations(20)).thenReturn(List.of());
            when(operationService.isRunning()).thenReturn(false);
            when(operationService.currentOperation()).thenReturn(null);
            when(postgres.snapshot()).thenReturn(snapshot(5_000, "100.00", 5_000, "100.00", true));
            when(clickHouse.snapshot()).thenReturn(snapshot(200_000, "100.00", 200_000, "100.00", true));
            when(superset.snapshot()).thenReturn(supersetSnapshot(true, ObjectMetrics.empty(), ObjectMetrics.empty()));

            SyncStatus status = statusService.currentStatus();

            assertThat(status.engines().get(0).inSync()).isFalse();
            assertThat(status.engines().get(0).issues())
                    .anyMatch(issue -> issue.contains("最近一次一致性校验未通过"));
        }
    }

    @Nested
    @DisplayName("给定 Superset 影子对象尚未复制完成")
    class SupersetNotReady {

        @Test
        @DisplayName("应把对象差异与复制进度纳入未同步判断")
        void shouldReportSupersetShadowGap() {
            when(audit.latestVerifications()).thenReturn(Map.of());
            when(audit.recentOperations(20)).thenReturn(List.of());
            when(operationService.isRunning()).thenReturn(false);
            when(operationService.currentOperation()).thenReturn(null);
            when(postgres.snapshot()).thenReturn(snapshot(5_000, "100.00", 5_000, "100.00", true));
            when(clickHouse.snapshot()).thenReturn(snapshot(200_000, "100.00", 200_000, "100.00", true));
            when(superset.snapshot()).thenReturn(new SupersetSnapshot(
                    Target.BLUE,
                    Instant.parse("2026-01-01T00:00:00Z"),
                    new ObjectMetrics(2, 3, 2),
                    new ObjectMetrics(2, 1, 2),
                    BackfillProgress.of(3, 5, false, null)));

            SyncStatus status = statusService.currentStatus();

            var supersetStatus = status.engines().get(2);
            assertThat(supersetStatus.engine()).isEqualTo(Engine.SS);
            assertThat(supersetStatus.rowDiff()).isEqualTo(2);
            assertThat(supersetStatus.blueObjects()).isEqualTo(new ObjectMetrics(2, 3, 2));
            assertThat(supersetStatus.greenObjects()).isEqualTo(new ObjectMetrics(2, 1, 2));
            assertThat(supersetStatus.inSync()).isFalse();
            assertThat(supersetStatus.issues())
                    .anyMatch(issue -> issue.contains("仍有 2 个 blue 对象没有影子对象"))
                    .anyMatch(issue -> issue.contains("影子对象未复制完成"));
        }
    }

    private SupersetSnapshot supersetSnapshot(boolean completed, ObjectMetrics blue, ObjectMetrics green) {
        return new SupersetSnapshot(
                Target.BLUE,
                Instant.parse("2026-01-01T00:00:00Z"),
                blue,
                green,
                BackfillProgress.of(blue.total(), blue.total(), completed, null));
    }

    private EngineSnapshot snapshot(long blueRows, String blueSum, long greenRows, String greenSum, boolean completed) {
        return new EngineSnapshot(
                Target.BLUE,
                Instant.parse("2026-01-01T00:00:00Z"),
                new TableMetrics(blueRows, new BigDecimal(blueSum), blueRows),
                new TableMetrics(greenRows, new BigDecimal(greenSum), greenRows),
                BackfillProgress.of(completed ? blueRows : 0, blueRows, completed, null));
    }

    private VerifyResult verifyResult(boolean passed) {
        return new VerifyResult(passed, Instant.now(), 5,
                List.of(new VerifyCheck("row_count", passed, "detail")));
    }
}
