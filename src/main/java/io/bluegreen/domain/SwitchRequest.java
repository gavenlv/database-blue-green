package io.bluegreen.domain;

public record SwitchRequest(String engine, String target, Boolean force) {

    public EngineScope scope() {
        return EngineScope.parse(engine);
    }

    public Target resolvedTarget() {
        return Target.parse(target);
    }

    public boolean forced() {
        return Boolean.TRUE.equals(force);
    }
}
