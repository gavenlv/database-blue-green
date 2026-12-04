package io.bluegreen.domain;

import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Nested;
import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

@DisplayName("回填进度计算")
class BackfillProgressTest {

    @Nested
    @DisplayName("给定已回填一部分数据")
    class PartiallyBackfilled {

        @Test
        @DisplayName("应按 lastId / maxId 计算百分比")
        void shouldCalculatePercent() {
            BackfillProgress progress = BackfillProgress.of(500, 5_000, false, null);

            assertThat(progress.percent()).isEqualTo(10.0);
            assertThat(progress.completed()).isFalse();
        }
    }

    @Nested
    @DisplayName("给定空表且回填完成")
    class EmptyAndCompleted {

        @Test
        @DisplayName("完成状态应显示 100%")
        void shouldShowFullPercentWhenCompleted() {
            BackfillProgress progress = BackfillProgress.of(0, 0, true, null);

            assertThat(progress.percent()).isEqualTo(100.0);
        }

        @Test
        @DisplayName("未完成状态应显示 0%")
        void shouldShowZeroPercentWhenNotCompleted() {
            BackfillProgress progress = BackfillProgress.of(0, 0, false, null);

            assertThat(progress.percent()).isEqualTo(0.0);
        }
    }

    @Nested
    @DisplayName("给定 lastId 超过 maxId 的异常数据")
    class Overflow {

        @Test
        @DisplayName("百分比应封顶 100")
        void shouldClampToHundred() {
            BackfillProgress progress = BackfillProgress.of(6_000, 5_000, false, null);

            assertThat(progress.percent()).isEqualTo(100.0);
        }
    }
}
