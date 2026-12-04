package io.bluegreen.domain;

public enum Engine {
    PG("PostgreSQL"),
    CH("ClickHouse"),
    SS("Superset");

    private final String displayName;

    Engine(String displayName) {
        this.displayName = displayName;
    }

    public String displayName() {
        return displayName;
    }
}
