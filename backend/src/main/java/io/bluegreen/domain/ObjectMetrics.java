package io.bluegreen.domain;

/**
 * Superset 语义层对象统计：数据集 / 图表 / 看板。
 * 与 PG、CH 的 TableMetrics 不同，语义层不按行数衡量，而是按对象数量。
 */
public record ObjectMetrics(long datasets, long charts, long dashboards) {

    public static ObjectMetrics empty() {
        return new ObjectMetrics(0, 0, 0);
    }

    public long total() {
        return datasets + charts + dashboards;
    }
}
