package io.bluegreen.web;

import io.bluegreen.domain.BackfillRequest;
import io.bluegreen.domain.EngineRequest;
import io.bluegreen.domain.OperationRecord;
import io.bluegreen.domain.SwitchRequest;
import io.bluegreen.sync.OperationService;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import java.util.List;

@RestController
@RequestMapping("/api/operations")
public class OperationController {

    private final OperationService operationService;

    public OperationController(OperationService operationService) {
        this.operationService = operationService;
    }

    @PostMapping("/backfill")
    public OperationRecord backfill(@RequestBody(required = false) BackfillRequest body) {
        BackfillRequest request = body == null ? new BackfillRequest(null, null, null) : body;
        return operationService.backfill(request.scope(), request.resolvedBatchSize(), request.resolvedChBatchSize());
    }

    @PostMapping("/verify")
    public OperationRecord verify(@RequestBody(required = false) EngineRequest body) {
        EngineRequest request = body == null ? new EngineRequest(null) : body;
        return operationService.verify(request.scope());
    }

    @PostMapping("/switch")
    public OperationRecord switchTarget(@RequestBody SwitchRequest body) {
        return operationService.switchTarget(body.scope(), body.resolvedTarget(), body.forced());
    }

    @PostMapping("/rollback")
    public OperationRecord rollback(@RequestBody(required = false) EngineRequest body) {
        EngineRequest request = body == null ? new EngineRequest(null) : body;
        return operationService.rollback(request.scope());
    }

    @PostMapping("/pipeline")
    public OperationRecord pipeline(@RequestBody(required = false) BackfillRequest body) {
        BackfillRequest request = body == null ? new BackfillRequest(null, null, null) : body;
        return operationService.pipeline(request.scope(), request.resolvedBatchSize(), request.resolvedChBatchSize());
    }

    @GetMapping
    public List<OperationRecord> recent(@RequestParam(defaultValue = "20") int limit) {
        return operationService.recentOperations(Math.max(1, Math.min(limit, 100)));
    }
}
