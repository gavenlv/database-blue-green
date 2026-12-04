package io.bluegreen.domain;

import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

@DisplayName("EngineScope")
class EngineScopeTest {

    @Test
    @DisplayName("应大小写无关地解析 SS，且 SS 只覆盖 Superset 引擎")
    void shouldParseSupersetScope() {
        EngineScope scope = EngineScope.parse(" ss ");

        assertThat(scope).isEqualTo(EngineScope.SS);
        assertThat(scope.covers(Engine.SS)).isTrue();
        assertThat(scope.covers(Engine.PG)).isFalse();
        assertThat(scope.covers(Engine.CH)).isFalse();
    }

    @Test
    @DisplayName("ALL 覆盖三个引擎")
    void shouldCoverAllEngines() {
        EngineScope scope = EngineScope.parse(null);

        assertThat(scope).isEqualTo(EngineScope.ALL);
        assertThat(scope.covers(Engine.PG)).isTrue();
        assertThat(scope.covers(Engine.CH)).isTrue();
        assertThat(scope.covers(Engine.SS)).isTrue();
    }

    @Test
    @DisplayName("未知取值应给出可用集合")
    void shouldRejectUnknownScope() {
        assertThatThrownBy(() -> EngineScope.parse("mysql"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("SS");
    }
}
