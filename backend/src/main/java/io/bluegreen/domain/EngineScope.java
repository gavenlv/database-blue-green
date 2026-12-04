package io.bluegreen.domain;

import java.util.Locale;

public enum EngineScope {
    ALL,
    PG,
    CH,
    SS;

    public static EngineScope parse(String value) {
        if (value == null || value.isBlank()) {
            return ALL;
        }
        try {
            return valueOf(value.trim().toUpperCase(Locale.ROOT));
        } catch (IllegalArgumentException e) {
            throw new IllegalArgumentException("engine 只能是 ALL、PG、CH 或 SS，实际为: " + value);
        }
    }

    public boolean covers(Engine engine) {
        return this == ALL || name().equals(engine.name());
    }
}
