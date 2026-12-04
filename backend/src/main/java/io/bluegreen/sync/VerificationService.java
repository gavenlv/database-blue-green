package io.bluegreen.sync;

import io.bluegreen.audit.AuditRepository;
import io.bluegreen.ch.ClickHouseBlueGreenRepository;
import io.bluegreen.domain.Engine;
import io.bluegreen.domain.EngineScope;
import io.bluegreen.domain.VerifyResult;
import io.bluegreen.pg.PostgresBlueGreenRepository;
import org.springframework.stereotype.Service;

import java.util.EnumMap;
import java.util.Map;

@Service
public class VerificationService {

    private final PostgresBlueGreenRepository postgres;
    private final ClickHouseBlueGreenRepository clickHouse;
    private final AuditRepository audit;

    public VerificationService(PostgresBlueGreenRepository postgres,
                               ClickHouseBlueGreenRepository clickHouse,
                               AuditRepository audit) {
        this.postgres = postgres;
        this.clickHouse = clickHouse;
        this.audit = audit;
    }

    public Map<Engine, VerifyResult> verify(EngineScope scope) {
        Map<Engine, VerifyResult> results = new EnumMap<>(Engine.class);
        if (scope.covers(Engine.PG)) {
            VerifyResult result = postgres.verify();
            audit.saveVerification(Engine.PG, result);
            results.put(Engine.PG, result);
        }
        if (scope.covers(Engine.CH)) {
            VerifyResult result = clickHouse.verify();
            audit.saveVerification(Engine.CH, result);
            results.put(Engine.CH, result);
        }
        return results;
    }
}
