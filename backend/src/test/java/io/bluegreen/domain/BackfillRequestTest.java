package io.bluegreen.domain;

import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

@DisplayName("回填请求参数")
class BackfillRequestTest {

    @Test
    @DisplayName("缺省时使用 PG 500 / CH 50000，作用域为 ALL")
    void shouldUseDefaults() {
        BackfillRequest request = new BackfillRequest(null, null, null);

        assertThat(request.scope()).isEqualTo(EngineScope.ALL);
        assertThat(request.resolvedBatchSize()).isEqualTo(500);
        assertThat(request.resolvedChBatchSize()).isEqualTo(50_000);
    }

    @Test
    @DisplayName("引擎名大小写不敏感")
    void shouldParseEngineCaseInsensitively() {
        assertThat(new BackfillRequest("pg", null, null).scope()).isEqualTo(EngineScope.PG);
        assertThat(new BackfillRequest("ch", null, null).scope()).isEqualTo(EngineScope.CH);
    }

    @Test
    @DisplayName("批次大小必须在 1 到上限之间")
    void shouldRejectOutOfRangeBatchSize() {
        assertThatThrownBy(() -> new BackfillRequest(null, 0, null).resolvedBatchSize())
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("batchSize");
        assertThatThrownBy(() -> new BackfillRequest(null, 1, 100_001).resolvedChBatchSize())
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("chBatchSize");
    }

    @Test
    @DisplayName("非法引擎名应被拒绝")
    void shouldRejectUnknownEngine() {
        assertThatThrownBy(() -> new BackfillRequest("mysql", null, null).scope())
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("engine");
    }
}
