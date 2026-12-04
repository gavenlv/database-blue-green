package io.bluegreen.domain;

public record EngineRequest(String engine) {

    public EngineScope scope() {
        return EngineScope.parse(engine);
    }
}
