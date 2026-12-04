package io.bluegreen.sync;

import io.bluegreen.audit.AuditRepository;
import io.bluegreen.ch.ClickHouseBlueGreenRepository;
import io.bluegreen.domain.BackfillProgress;
import io.bluegreen.domain.Engine;
import io.bluegreen.domain.EngineScope;
import io.bluegreen.domain.EngineSnapshot;
import io.bluegreen.domain.OperationRecord;
import io.bluegreen.domain.Target;
import io.bluegreen.domain.VerifyResult;
import io.bluegreen.error.SyncException;
import io.bluegreen.pg.BackfillBatch;
import io.bluegreen.pg.PostgresBlueGreenRepository;
import io.bluegreen.ss.SupersetBlueGreenRepository;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;

import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import java.util.concurrent.locks.ReentrantLock;

@Service
public class OperationService {

    private static final int MAX_PG_BATCHES = 10_000;

    private final PostgresBlueGreenRepository postgres;
    private final ClickHouseBlueGreenRepository clickHouse;
    private final SupersetBlueGreenRepository superset;
    private final VerificationService verificationService;
    private final AuditRepository audit;

    private final ReentrantLock operationLock = new ReentrantLock();
    private final AtomicReference<OperationRecord> currentOperation = new AtomicReference<>();

    public OperationService(PostgresBlueGreenRepository postgres,
                            ClickHouseBlueGreenRepository clickHouse,
                            SupersetBlueGreenRepository superset,
                            VerificationService verificationService,
                            AuditRepository audit) {
        this.postgres = postgres;
        this.clickHouse = clickHouse;
        this.superset = superset;
        this.verificationService = verificationService;
        this.audit = audit;
    }

    public boolean isRunning() {
        return operationLock.isLocked();
    }

    public OperationRecord currentOperation() {
        return currentOperation.get();
    }

    public List<OperationRecord> recentOperations(int limit) {
        return audit.recentOperations(limit);
    }

    public OperationRecord backfill(EngineScope scope, int batchSize, int chBatchSize) {
        return run("BACKFILL", scope, "开始回填历史数据", detail -> {
            doBackfill(scope, batchSize, chBatchSize, detail);
            return OperationOutcome.succeeded("回填完成");
        });
    }

    public OperationRecord verify(EngineScope scope) {
        return run("VERIFY", scope, "开始一致性校验", detail -> {
            boolean passed = doVerify(scope, detail);
            return passed
                    ? OperationOutcome.succeeded("一致性校验通过")
                    : new OperationOutcome("FAILED", "一致性校验未通过");
        });
    }

    public OperationRecord switchTarget(EngineScope scope, Target target, boolean force) {
        return run("SWITCH", scope, "切换读入口到 " + target.value(), detail -> {
            doSwitch(scope, target, force, detail);
            return OperationOutcome.succeeded("已切换读入口到 " + target.value());
        });
    }

    public OperationRecord rollback(EngineScope scope) {
        return run("ROLLBACK", scope, "回滚读入口到 blue", detail -> {
            doSwitch(scope, Target.BLUE, true, detail);
            return OperationOutcome.succeeded("已回滚读入口到 blue");
        });
    }

    public OperationRecord pipeline(EngineScope scope, int batchSize, int chBatchSize) {
        return run("PIPELINE", scope, "执行回填、校验、切换、复验流水线",
                detail -> doPipeline(scope, batchSize, chBatchSize, detail));
    }

    private OperationRecord run(String type, EngineScope scope, String startMessage, OperationBody body) {
        if (!operationLock.tryLock()) {
            throw SyncException.conflict("已有操作正在执行，请等待完成后再试");
        }
        Instant startedAt = Instant.now();
        OperationRecord running = new OperationRecord(
                0, type, "RUNNING", scope.name(), startMessage, Map.of(), startedAt, null, 0);
        currentOperation.set(running);
        Map<String, Object> detail = new LinkedHashMap<>();
        try {
            OperationOutcome outcome = body.execute(detail);
            Instant finishedAt = Instant.now();
            OperationRecord finished = new OperationRecord(
                    0,
                    type,
                    outcome.status(),
                    scope.name(),
                    outcome.message(),
                    detail,
                    startedAt,
                    finishedAt,
                    Duration.between(startedAt, finishedAt).toMillis());
            return audit.saveOperation(finished);
        } catch (SyncException e) {
            recordFailure(type, scope, startedAt, detail, e.getMessage());
            throw e;
        } catch (Exception e) {
            SyncException wrapped = new SyncException(
                    "操作失败：" + (e.getMessage() == null ? e.getClass().getSimpleName() : e.getMessage()),
                    HttpStatus.INTERNAL_SERVER_ERROR,
                    null,
                    e);
            recordFailure(type, scope, startedAt, detail, wrapped.getMessage());
            throw wrapped;
        } finally {
            currentOperation.compareAndSet(running, null);
            operationLock.unlock();
        }
    }

    private void recordFailure(String type, EngineScope scope, Instant startedAt,
                               Map<String, Object> detail, String message) {
        Instant finishedAt = Instant.now();
        String status = Boolean.TRUE.equals(detail.remove("partial")) ? "PARTIAL" : "FAILED";
        detail.put("error", message);
        audit.saveOperation(new OperationRecord(
                0,
                type,
                status,
                scope.name(),
                message,
                detail,
                startedAt,
                finishedAt,
                Duration.between(startedAt, finishedAt).toMillis()));
    }

    private void doBackfill(EngineScope scope, int batchSize, int chBatchSize, Map<String, Object> detail) {
        if (batchSize < 1 || chBatchSize < 1) {
            throw SyncException.badRequest("batchSize 与 chBatchSize 必须大于 0");
        }
        if (scope.covers(Engine.PG)) {
            int processed = 0;
            int batches = 0;
            boolean finished = false;
            long lastId = 0;
            while (!finished) {
                BackfillBatch batch = postgres.backfill(batchSize);
                processed += batch.processed();
                lastId = batch.lastId();
                finished = batch.finished();
                batches++;
                if (batches >= MAX_PG_BATCHES && !finished) {
                    throw SyncException.badRequest("PostgreSQL 回填批次达到上限，已中止");
                }
            }
            Map<String, Object> pg = new LinkedHashMap<>();
            pg.put("processed", processed);
            pg.put("lastId", lastId);
            pg.put("batches", batches);
            pg.put("finished", true);
            detail.put("pg", pg);
        }
        if (scope.covers(Engine.CH)) {
            BackfillProgress progress = clickHouse.backfill(chBatchSize);
            Map<String, Object> ch = new LinkedHashMap<>();
            ch.put("lastId", progress.lastId());
            ch.put("maxId", progress.maxId());
            ch.put("percent", progress.percent());
            ch.put("completed", progress.completed());
            detail.put("ch", ch);
        }
        if (scope.covers(Engine.SS)) {
            int objects = superset.sync();
            BackfillProgress progress = superset.snapshot().progress();
            Map<String, Object> ss = new LinkedHashMap<>();
            ss.put("objects", objects);
            ss.put("replicated", progress.lastId());
            ss.put("total", progress.maxId());
            ss.put("completed", progress.completed());
            detail.put("ss", ss);
        }
    }

    private boolean doVerify(EngineScope scope, Map<String, Object> detail) {
        Map<Engine, VerifyResult> results = verificationService.verify(scope);
        detail.put("verifications", results);
        return !results.isEmpty() && results.values().stream().allMatch(VerifyResult::passed);
    }

    private void doSwitch(EngineScope scope, Target target, boolean force, Map<String, Object> detail) {
        if (target == Target.GREEN && !force) {
            preflight(scope, detail);
        }

        Map<String, Object> engines = new LinkedHashMap<>();
        if (scope.covers(Engine.PG)) {
            try {
                engines.put("PG", switchResult(postgres.switchTarget(target, force)));
            } catch (SyncException e) {
                engines.put("PG", failedResult(e.getMessage()));
                detail.put("engines", engines);
                throw e;
            }
        }
        if (scope.covers(Engine.CH)) {
            try {
                engines.put("CH", switchResult(clickHouse.switchTarget(target, force)));
            } catch (SyncException e) {
                engines.put("CH", failedResult(e.getMessage()));
                detail.put("engines", engines);
                if (engines.containsKey("PG")) {
                    detail.put("partial", true);
                }
                throw e;
            }
        }
        if (scope.covers(Engine.SS)) {
            try {
                engines.put("SS", switchResult(superset.switchTarget(target, force)));
            } catch (SyncException e) {
                engines.put("SS", failedResult(e.getMessage()));
                detail.put("engines", engines);
                if (engines.containsKey("PG") || engines.containsKey("CH")) {
                    detail.put("partial", true);
                }
                throw e;
            }
        }
        detail.put("engines", engines);
    }

    private void preflight(EngineScope scope, Map<String, Object> detail) {
        if (scope.covers(Engine.PG)) {
            EngineSnapshot snapshot = postgres.snapshot();
            if (!snapshot.backfill().completed()) {
                throw SyncException.gate(
                        "PostgreSQL 回填尚未完成（last_id=%d），拒绝切换；确需强切请开启 force"
                                .formatted(snapshot.backfill().lastId()));
            }
        }
        if (scope.covers(Engine.CH)) {
            EngineSnapshot snapshot = clickHouse.snapshot();
            if (!snapshot.backfill().completed()) {
                throw SyncException.gate(
                        "ClickHouse 回填尚未完成（last_id=%d），拒绝切换；确需强切请开启 force"
                                .formatted(snapshot.backfill().lastId()));
            }
        }
        if (scope.covers(Engine.SS)) {
            BackfillProgress progress = superset.snapshot().progress();
            if (!progress.completed()) {
                throw SyncException.gate(
                        "Superset 影子对象尚未复制完成（%d/%d），拒绝切换；确需强切请开启 force"
                                .formatted(progress.lastId(), progress.maxId()));
            }
        }
        if (!doVerify(scope, detail)) {
            throw SyncException.gate("切换前一致性校验未通过，拒绝切换；确需强切请开启 force");
        }
    }

    private OperationOutcome doPipeline(EngineScope scope, int batchSize, int chBatchSize,
                                        Map<String, Object> detail) {
        List<Map<String, Object>> steps = new ArrayList<>();

        Map<String, Object> initialDetail = new LinkedHashMap<>();
        boolean initialPassed = doVerify(scope, initialDetail);
        steps.add(step("initial-verify", initialPassed, initialDetail));

        Map<String, Object> backfillDetail = new LinkedHashMap<>();
        doBackfill(scope, batchSize, chBatchSize, backfillDetail);
        steps.add(step("backfill", true, backfillDetail));

        Map<String, Object> gateDetail = new LinkedHashMap<>();
        boolean gatePassed = doVerify(scope, gateDetail);
        steps.add(step("gate-verify", gatePassed, gateDetail));
        if (!gatePassed) {
            detail.put("steps", steps);
            throw SyncException.gate("回填后一致性校验未通过，发布已终止");
        }

        Map<String, Object> switchDetail = new LinkedHashMap<>();
        doSwitch(scope, Target.GREEN, false, switchDetail);
        steps.add(step("switch-green", true, switchDetail));

        Map<String, Object> finalDetail = new LinkedHashMap<>();
        boolean finalPassed = doVerify(scope, finalDetail);
        steps.add(step("final-verify", finalPassed, finalDetail));
        detail.put("steps", steps);
        if (!finalPassed) {
            throw SyncException.gate("切换后一致性校验未通过，请立即检查并回滚");
        }
        return OperationOutcome.succeeded("发布流水线完成：回填、校验、切换、复验均通过");
    }

    private Map<String, Object> step(String name, boolean passed, Map<String, Object> detail) {
        Map<String, Object> step = new LinkedHashMap<>();
        step.put("step", name);
        step.put("passed", passed);
        step.put("detail", detail);
        return step;
    }

    private Map<String, Object> switchResult(String message) {
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("ok", true);
        result.put("message", message);
        return result;
    }

    private Map<String, Object> failedResult(String message) {
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("ok", false);
        result.put("message", message);
        return result;
    }

    @FunctionalInterface
    private interface OperationBody {
        OperationOutcome execute(Map<String, Object> detail);
    }

    private record OperationOutcome(String status, String message) {
        static OperationOutcome succeeded(String message) {
            return new OperationOutcome("SUCCEEDED", message);
        }
    }
}
