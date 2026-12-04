package io.bluegreen.sync;

import io.bluegreen.audit.AuditRepository;
import io.bluegreen.ch.ClickHouseBlueGreenRepository;
import io.bluegreen.domain.BackfillProgress;
import io.bluegreen.domain.Engine;
import io.bluegreen.domain.EngineScope;
import io.bluegreen.domain.EngineSnapshot;
import io.bluegreen.domain.ObjectMetrics;
import io.bluegreen.domain.OperationRecord;
import io.bluegreen.domain.SupersetSnapshot;
import io.bluegreen.domain.TableMetrics;
import io.bluegreen.domain.Target;
import io.bluegreen.domain.VerifyCheck;
import io.bluegreen.domain.VerifyResult;
import io.bluegreen.error.SyncException;
import io.bluegreen.pg.BackfillBatch;
import io.bluegreen.pg.PostgresBlueGreenRepository;
import io.bluegreen.ss.SupersetBlueGreenRepository;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Nested;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.InOrder;
import org.mockito.Mock;
import org.mockito.junit.jupiter.MockitoExtension;
import org.springframework.http.HttpStatus;

import java.math.BigDecimal;
import java.time.Instant;
import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyBoolean;
import static org.mockito.Mockito.inOrder;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

@ExtendWith(MockitoExtension.class)
@DisplayName("蓝绿操作编排")
class OperationServiceTest {

    @Mock
    private PostgresBlueGreenRepository postgres;
    @Mock
    private ClickHouseBlueGreenRepository clickHouse;
    @Mock
    private SupersetBlueGreenRepository superset;
    @Mock
    private VerificationService verificationService;
    @Mock
    private AuditRepository audit;

    private OperationService operationService;

    @BeforeEach
    void setUp() {
        operationService = new OperationService(postgres, clickHouse, superset, verificationService, audit);
        when(audit.saveOperation(any())).thenAnswer(invocation -> invocation.getArgument(0));
    }

    @Nested
    @DisplayName("回填")
    class Backfill {

        @Test
        @DisplayName("PostgreSQL 应循环到 finished，ClickHouse 按更大批次执行一次，Superset 同步影子对象")
        void shouldLoopPostgresUntilFinished() {
            when(postgres.backfill(500)).thenReturn(
                    new BackfillBatch(500, 500, false),
                    new BackfillBatch(500, 1_000, true));
            when(clickHouse.backfill(50_000))
                    .thenReturn(BackfillProgress.of(200_000, 200_000, true, Instant.now()));
            when(superset.sync()).thenReturn(4);
            when(superset.snapshot()).thenReturn(supersetSnapshot(true));

            OperationRecord record = operationService.backfill(EngineScope.ALL, 500, 50_000);

            assertThat(record.status()).isEqualTo("SUCCEEDED");
            verify(postgres, times(2)).backfill(500);
            verify(clickHouse, times(1)).backfill(50_000);
            verify(superset, times(1)).sync();
            assertThat(detailMap(record, "pg").get("processed")).isEqualTo(1_000);
            assertThat(detailMap(record, "ch").get("completed")).isEqualTo(true);
            assertThat(detailMap(record, "ss").get("completed")).isEqualTo(true);
        }
    }

    @Nested
    @DisplayName("校验")
    class Verify {

        @Test
        @DisplayName("任一侧失败时操作状态为 FAILED，但接口仍返回结构化结果")
        void shouldReturnFailedStatusWithoutThrowing() {
            when(verificationService.verify(EngineScope.ALL)).thenReturn(Map.of(
                    Engine.PG, verifyResult(false),
                    Engine.CH, verifyResult(true)));

            OperationRecord record = operationService.verify(EngineScope.ALL);

            assertThat(record.status()).isEqualTo("FAILED");
            assertThat(record.message()).contains("未通过");
            assertThat(record.detail()).containsKey("verifications");
        }
    }

    @Nested
    @DisplayName("切换到 green")
    class SwitchGreen {

        @Test
        @DisplayName("回填未完成时拒绝切换，且不触碰任何一个引擎")
        void shouldRejectWhenBackfillIncomplete() {
            when(postgres.snapshot()).thenReturn(snapshot(false));

            assertThatThrownBy(() -> operationService.switchTarget(EngineScope.ALL, Target.GREEN, false))
                    .isInstanceOfSatisfying(SyncException.class,
                            e -> assertThat(e.status()).isEqualTo(HttpStatus.CONFLICT));

            verify(postgres, never()).switchTarget(any(), anyBoolean());
            verify(clickHouse, never()).switchTarget(any(), anyBoolean());
            verify(audit).saveOperation(any());
        }

        @Test
        @DisplayName("门禁通过后先校验，再依次切换 PostgreSQL、ClickHouse 与 Superset")
        void shouldVerifyBeforeSwitching() {
            when(postgres.snapshot()).thenReturn(snapshot(true));
            when(clickHouse.snapshot()).thenReturn(snapshot(true));
            when(superset.snapshot()).thenReturn(supersetSnapshot(true));
            when(verificationService.verify(EngineScope.ALL)).thenReturn(Map.of(
                    Engine.PG, verifyResult(true),
                    Engine.CH, verifyResult(true),
                    Engine.SS, verifyResult(true)));
            when(postgres.switchTarget(Target.GREEN, false)).thenReturn("pg switched");
            when(clickHouse.switchTarget(Target.GREEN, false)).thenReturn("ch switched");
            when(superset.switchTarget(Target.GREEN, false)).thenReturn("ss switched");

            OperationRecord record = operationService.switchTarget(EngineScope.ALL, Target.GREEN, false);

            assertThat(record.status()).isEqualTo("SUCCEEDED");
            InOrder order = inOrder(postgres, clickHouse, superset, verificationService);
            order.verify(postgres).snapshot();
            order.verify(clickHouse).snapshot();
            order.verify(superset).snapshot();
            order.verify(verificationService).verify(EngineScope.ALL);
            order.verify(postgres).switchTarget(Target.GREEN, false);
            order.verify(clickHouse).switchTarget(Target.GREEN, false);
            order.verify(superset).switchTarget(Target.GREEN, false);
        }

        @Test
        @DisplayName("Superset 影子对象未复制完成时拒绝切换")
        void shouldRejectWhenSupersetShadowIncomplete() {
            when(postgres.snapshot()).thenReturn(snapshot(true));
            when(clickHouse.snapshot()).thenReturn(snapshot(true));
            when(superset.snapshot()).thenReturn(supersetSnapshot(false));

            assertThatThrownBy(() -> operationService.switchTarget(EngineScope.ALL, Target.GREEN, false))
                    .isInstanceOfSatisfying(SyncException.class,
                            e -> assertThat(e.getMessage()).contains("Superset 影子对象尚未复制完成"));

            verify(superset, never()).switchTarget(any(), anyBoolean());
        }

        @Test
        @DisplayName("PG 已切换而 CH 失败时，操作应标记 PARTIAL")
        void shouldMarkPartialWhenSecondEngineFails() {
            when(postgres.snapshot()).thenReturn(snapshot(true));
            when(clickHouse.snapshot()).thenReturn(snapshot(true));
            when(superset.snapshot()).thenReturn(supersetSnapshot(true));
            when(verificationService.verify(EngineScope.ALL)).thenReturn(Map.of(
                    Engine.PG, verifyResult(true),
                    Engine.CH, verifyResult(true),
                    Engine.SS, verifyResult(true)));
            when(postgres.switchTarget(Target.GREEN, false)).thenReturn("pg switched");
            when(clickHouse.switchTarget(Target.GREEN, false))
                    .thenThrow(SyncException.database(Engine.CH, "切换", new IllegalStateException("boom")));

            assertThatThrownBy(() -> operationService.switchTarget(EngineScope.ALL, Target.GREEN, false))
                    .isInstanceOf(SyncException.class);

            verify(audit).saveOperation(org.mockito.ArgumentMatchers.argThat(
                    record -> "PARTIAL".equals(record.status())));
        }
    }

    @Nested
    @DisplayName("发布流水线")
    class Pipeline {

        @Test
        @DisplayName("应依次执行初始校验、回填、门禁校验、切绿、复验")
        void shouldRunAllSteps() {
            when(verificationService.verify(EngineScope.ALL)).thenReturn(Map.of(
                    Engine.PG, verifyResult(true),
                    Engine.CH, verifyResult(true),
                    Engine.SS, verifyResult(true)));
            when(postgres.backfill(500)).thenReturn(new BackfillBatch(5_000, 5_000, true));
            when(clickHouse.backfill(50_000))
                    .thenReturn(BackfillProgress.of(200_000, 200_000, true, Instant.now()));
            when(superset.sync()).thenReturn(5);
            when(postgres.snapshot()).thenReturn(snapshot(true));
            when(clickHouse.snapshot()).thenReturn(snapshot(true));
            when(superset.snapshot()).thenReturn(supersetSnapshot(true));
            when(postgres.switchTarget(Target.GREEN, false)).thenReturn("pg switched");
            when(clickHouse.switchTarget(Target.GREEN, false)).thenReturn("ch switched");
            when(superset.switchTarget(Target.GREEN, false)).thenReturn("ss switched");

            OperationRecord record = operationService.pipeline(EngineScope.ALL, 500, 50_000);

            assertThat(record.status()).isEqualTo("SUCCEEDED");
            @SuppressWarnings("unchecked")
            List<Map<String, Object>> steps = (List<Map<String, Object>>) record.detail().get("steps");
            assertThat(steps).extracting(step -> step.get("step"))
                    .containsExactly("initial-verify", "backfill", "gate-verify", "switch-green", "final-verify");
        }
    }

    @Nested
    @DisplayName("回滚")
    class Rollback {

        @Test
        @DisplayName("应直接切回 blue，不执行门禁校验")
        void shouldSwitchBackWithoutPreflight() {
            when(postgres.switchTarget(Target.BLUE, true)).thenReturn("pg rolled back");
            when(clickHouse.switchTarget(Target.BLUE, true)).thenReturn("ch rolled back");

            OperationRecord record = operationService.rollback(EngineScope.ALL);

            assertThat(record.status()).isEqualTo("SUCCEEDED");
            verify(verificationService, never()).verify(any());
        }
    }

    private SupersetSnapshot supersetSnapshot(boolean completed) {
        return new SupersetSnapshot(
                Target.BLUE,
                Instant.parse("2026-01-01T00:00:00Z"),
                new ObjectMetrics(2, 3, 1),
                new ObjectMetrics(2, 3, 1),
                BackfillProgress.of(completed ? 6 : 3, 6, completed, null));
    }

    private EngineSnapshot snapshot(boolean backfillCompleted) {
        return new EngineSnapshot(
                Target.BLUE,
                Instant.parse("2026-01-01T00:00:00Z"),
                new TableMetrics(5_000, new BigDecimal("100.00"), 5_000),
                new TableMetrics(5_000, new BigDecimal("100.00"), 5_000),
                BackfillProgress.of(backfillCompleted ? 5_000 : 0, 5_000, backfillCompleted, null));
    }

    private VerifyResult verifyResult(boolean passed) {
        return new VerifyResult(passed, Instant.now(), 3,
                List.of(new VerifyCheck("row_count", passed, "detail")));
    }

    @SuppressWarnings("unchecked")
    private Map<String, Object> detailMap(OperationRecord record, String key) {
        return (Map<String, Object>) record.detail().get(key);
    }
}
