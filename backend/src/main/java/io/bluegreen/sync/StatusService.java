package io.bluegreen.sync;

import io.bluegreen.audit.AuditRepository;
import io.bluegreen.ch.ClickHouseBlueGreenRepository;
import io.bluegreen.config.BlueGreenProperties;
import io.bluegreen.domain.BackfillProgress;
import io.bluegreen.domain.Engine;
import io.bluegreen.domain.EngineSnapshot;
import io.bluegreen.domain.EngineStatus;
import io.bluegreen.domain.OperationRecord;
import io.bluegreen.domain.SyncStatus;
import io.bluegreen.domain.TableMetrics;
import io.bluegreen.domain.VerifyResult;
import io.bluegreen.pg.PostgresBlueGreenRepository;
import org.springframework.beans.factory.ObjectProvider;
import org.springframework.boot.info.BuildProperties;
import org.springframework.stereotype.Service;

import java.math.BigDecimal;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

@Service
public class StatusService {

    private static final int RECENT_OPERATION_LIMIT = 20;

    private final PostgresBlueGreenRepository postgres;
    private final ClickHouseBlueGreenRepository clickHouse;
    private final AuditRepository audit;
    private final OperationService operationService;
    private final BlueGreenProperties properties;
    private final String version;

    public StatusService(PostgresBlueGreenRepository postgres,
                         ClickHouseBlueGreenRepository clickHouse,
                         AuditRepository audit,
                         OperationService operationService,
                         BlueGreenProperties properties,
                         ObjectProvider<BuildProperties> buildProperties) {
        this.postgres = postgres;
        this.clickHouse = clickHouse;
        this.audit = audit;
        this.operationService = operationService;
        this.properties = properties;
        BuildProperties build = buildProperties.getIfAvailable();
        this.version = build == null ? "dev" : build.getVersion();
    }

    public SyncStatus currentStatus() {
        Map<Engine, VerifyResult> verifications = audit.latestVerifications();
        List<EngineStatus> engines = new ArrayList<>(2);
        engines.add(readPostgres(verifications.get(Engine.PG)));
        engines.add(readClickHouse(verifications.get(Engine.CH)));

        boolean healthy = engines.stream().allMatch(EngineStatus::reachable);
        boolean synchronizedState = engines.stream().allMatch(EngineStatus::inSync);
        return new SyncStatus(
                Instant.now(),
                properties.getEnvironment(),
                version,
                healthy,
                synchronizedState,
                operationService.isRunning(),
                operationService.currentOperation(),
                engines,
                audit.recentOperations(RECENT_OPERATION_LIMIT));
    }

    private EngineStatus readPostgres(VerifyResult verification) {
        try {
            return toStatus(Engine.PG, postgres.snapshot(), verification);
        } catch (Exception e) {
            return unreachable(Engine.PG, e);
        }
    }

    private EngineStatus readClickHouse(VerifyResult verification) {
        try {
            return toStatus(Engine.CH, clickHouse.snapshot(), verification);
        } catch (Exception e) {
            return unreachable(Engine.CH, e);
        }
    }

    private EngineStatus toStatus(Engine engine, EngineSnapshot snapshot, VerifyResult verification) {
        TableMetrics blue = snapshot.blue();
        TableMetrics green = snapshot.green();
        long rowDiff = blue.rows() - green.rows();
        BigDecimal amountDiff = blue.amountSum().subtract(green.amountSum());
        BackfillProgress backfill = snapshot.backfill();
        // 回填进度优先按行数计算：ClickHouse 新写入使用雪花 id，不能再用 last_id / max_id 表示进度
        double rowPercent = backfill.completed()
                ? 100.0
                : (blue.rows() <= 0 ? 0.0 : Math.min(100.0, Math.round(green.rows() * 10000.0 / blue.rows()) / 100.0));
        backfill = new BackfillProgress(
                backfill.lastId(), backfill.maxId(), rowPercent, backfill.completed(), backfill.updatedAt());

        List<String> issues = new ArrayList<>();
        if (rowDiff != 0) {
            issues.add("蓝绿行数相差 %d".formatted(rowDiff));
        }
        if (amountDiff.signum() != 0) {
            issues.add("金额合计相差 %s".formatted(amountDiff.toPlainString()));
        }
        if (!backfill.completed()) {
            issues.add("历史回填未完成（%d/%d）".formatted(backfill.lastId(), backfill.maxId()));
        }
        if (verification != null && !verification.passed()) {
            issues.add("最近一次一致性校验未通过");
        }

        boolean inSync = rowDiff == 0
                && amountDiff.signum() == 0
                && (verification == null || verification.passed());

        return new EngineStatus(
                engine,
                engine.displayName(),
                true,
                snapshot.activeTarget(),
                snapshot.switchedAt(),
                blue,
                green,
                rowDiff,
                amountDiff,
                backfill,
                verification,
                inSync,
                issues,
                null);
    }

    private EngineStatus unreachable(Engine engine, Exception exception) {
        String message = exception.getMessage() == null ? exception.getClass().getSimpleName() : exception.getMessage();
        return new EngineStatus(
                engine,
                engine.displayName(),
                false,
                null,
                null,
                TableMetrics.empty(),
                TableMetrics.empty(),
                0,
                BigDecimal.ZERO,
                BackfillProgress.empty(),
                null,
                false,
                List.of(engine.displayName() + " 不可用"),
                message);
    }
}
