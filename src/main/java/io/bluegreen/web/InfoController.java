package io.bluegreen.web;

import io.bluegreen.config.BlueGreenProperties;
import org.springframework.beans.factory.ObjectProvider;
import org.springframework.boot.info.BuildProperties;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.time.Instant;

@RestController
@RequestMapping("/api")
public class InfoController {

    private final BlueGreenProperties properties;
    private final String version;

    public InfoController(BlueGreenProperties properties, ObjectProvider<BuildProperties> buildProperties) {
        this.properties = properties;
        BuildProperties build = buildProperties.getIfAvailable();
        this.version = build == null ? "dev" : build.getVersion();
    }

    @GetMapping("/info")
    public ServiceInfo info() {
        return new ServiceInfo(
                "bluegreen-sync-service",
                version,
                properties.getEnvironment(),
                Instant.now(),
                System.getProperty("java.version"));
    }

    public record ServiceInfo(
            String name,
            String version,
            String environment,
            Instant timestamp,
            String javaVersion
    ) {
    }
}
