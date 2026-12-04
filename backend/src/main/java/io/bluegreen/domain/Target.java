package io.bluegreen.domain;

import java.util.Locale;

public enum Target {
    BLUE("blue"),
    GREEN("green");

    private final String value;

    Target(String value) {
        this.value = value;
    }

    public String value() {
        return value;
    }

    public static Target parse(String value) {
        if (value == null || value.isBlank()) {
            throw new IllegalArgumentException("target 不能为空，只能是 blue 或 green");
        }
        try {
            return valueOf(value.trim().toUpperCase(Locale.ROOT));
        } catch (IllegalArgumentException e) {
            throw new IllegalArgumentException("target 只能是 blue 或 green，实际为: " + value);
        }
    }

    public Target opposite() {
        return this == BLUE ? GREEN : BLUE;
    }
}
