package io.bluegreen.migration;

import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;

@DisplayName("ClickHouse 迁移脚本切分")
class SqlScriptSplitterTest {

    private final SqlScriptSplitter splitter = new SqlScriptSplitter();

    @Test
    @DisplayName("应按分号切分语句，忽略注释且保留字符串中的分号")
    void shouldSplitStatementsSafely() {
        String script = """
                -- 建表
                CREATE TABLE t (name String DEFAULT 'a;b');
                /* 块注释 ; 不应切分 */
                INSERT INTO t VALUES ('x');
                SELECT 1;
                """;

        List<String> statements = splitter.split(script);

        assertThat(statements).hasSize(3);
        assertThat(statements.get(0)).contains("'a;b'").doesNotContain("--");
        assertThat(statements.get(1)).isEqualTo("INSERT INTO t VALUES ('x')");
        assertThat(statements.get(2)).isEqualTo("SELECT 1");
    }

    @Test
    @DisplayName("空脚本应返回空列表")
    void shouldReturnEmptyForBlankScript() {
        assertThat(splitter.split(null)).isEmpty();
        assertThat(splitter.split("   \n  ")).isEmpty();
    }

    @Test
    @DisplayName("应支持反引号标识符与转义单引号")
    void shouldHandleQuotedIdentifiersAndEscapedQuotes() {
        String script = "SELECT `a;b` FROM t WHERE name = 'it''s;ok';";

        List<String> statements = splitter.split(script);

        assertThat(statements).hasSize(1);
        assertThat(statements.getFirst()).contains("`a;b`").contains("'it''s;ok'");
    }
}
