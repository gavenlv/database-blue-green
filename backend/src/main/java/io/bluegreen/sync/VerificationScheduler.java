package io.bluegreen.sync;

import io.bluegreen.domain.Engine;
import io.bluegreen.domain.EngineScope;
import io.bluegreen.domain.VerifyResult;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

import java.util.Map;

@Component
@ConditionalOnProperty(prefix = "bluegreen.scheduler", name = "enabled", havingValue = "true", matchIfMissing = true)
public class VerificationScheduler {

    private static final Logger log = LoggerFactory.getLogger(VerificationScheduler.class);

    private final VerificationService verificationService;
    private final OperationService operationService;

    public VerificationScheduler(VerificationService verificationService, OperationService operationService) {
        this.verificationService = verificationService;
        this.operationService = operationService;
    }

    @Scheduled(
            fixedDelayString = "${bluegreen.scheduler.verify-interval:PT5M}",
            initialDelayString = "${bluegreen.scheduler.initial-delay:PT30S}")
    public void refreshVerification() {
        if (operationService.isRunning()) {
            log.info("有操作正在执行，跳过本轮定时校验");
            return;
        }
        try {
            Map<Engine, VerifyResult> results = verificationService.verify(EngineScope.ALL);
            results.forEach((engine, result) ->
                    log.info("定时校验 {} passed={} duration={}ms", engine, result.passed(), result.durationMs()));
        } catch (Exception e) {
            log.warn("定时校验失败: {}", e.getMessage());
        }
    }
}
