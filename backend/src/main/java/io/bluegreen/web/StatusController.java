package io.bluegreen.web;

import io.bluegreen.domain.SyncStatus;
import io.bluegreen.sync.StatusService;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping("/api")
public class StatusController {

    private final StatusService statusService;

    public StatusController(StatusService statusService) {
        this.statusService = statusService;
    }

    @GetMapping("/status")
    public SyncStatus status() {
        return statusService.currentStatus();
    }
}
