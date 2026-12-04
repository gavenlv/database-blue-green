# 运行手册（Runbook）

本文是 [README](../README.md) 的操作版：每一步做什么、看到什么算成功、失败怎么查。所有命令在仓库根目录执行。

---

## 0. 环境与变量

| 项 | 本地默认 | 说明 |
|---|---|---|
| PostgreSQL | `bg-postgres`，`bg/bg@localhost:55432/bluegreen` | 由 compose 启动，复用本地 `postgres:16` 镜像 |
| ClickHouse | `clickhouse-server-1`，`default` 无密码 | 复用已在运行的容器，不新建服务 |
| ClickHouse 库 | `bluegreen` | PoC 独占，`reset` 只删这个库 |
| Superset 元数据库 | `superset-6.0-postgres`，`superset` | 复用已在运行的 Superset 实例，语义层直接改元数据 |
| 脚本 | `scripts/bluegreen.ps1` | PowerShell 5.1+ / 7+ 均可 |

可覆盖的变量（环境变量优先于默认值）：

```powershell
$env:CH_CONTAINER = 'clickhouse-server-1'
$env:CH_USER      = 'default'
$env:CH_PASSWORD  = ''
$env:CH_DB        = 'bluegreen'
$env:PG_USER      = 'bg'
$env:PG_PASSWORD  = 'bg'
$env:PG_DB        = 'bluegreen'
$env:PG_PORT      = '55432'
$env:SS_CONTAINER = 'superset-6.0-postgres'
$env:SS_USER      = 'superset'
$env:SS_PASSWORD  = ''
$env:SS_DB        = 'superset'
$env:SS_REDIS_CONTAINER = 'superset-6.0-redis'
```

> CI 没有现成 ClickHouse / Superset：`docker compose --profile ci up -d --wait` 会拉起 `bg-clickhouse` 与 `bg-superset-meta`（空 Postgres，迁移会补齐最小表结构），再把 `CH_CONTAINER` / `SS_CONTAINER` 指过去。

---

## 1. 预检

```powershell
powershell -File scripts\bluegreen.ps1 check
```

预期输出（版本号会不同）：

```text
[check] Docker engine 27.x
[check] PostgreSQL 容器 bg-postgres running=False
[check] ClickHouse 25.12.1 user=default container=clickhouse-server-1 db_exists=0
[check] Superset 元数据库 15.x container=superset-6.0-postgres db=superset dbs=1 bluegreen_schema=0
[check] 预检通过
```

失败判定：

| 输出 | 原因 | 处理 |
|---|---|---|
| `Docker 未运行` | Docker Desktop 未启动 | 启动 Docker Desktop，等引擎绿点 |
| `找不到 ClickHouse 容器 clickhouse-server-1` | 容器名不对或未运行 | `docker ps` 确认，设置 `CH_CONTAINER` |
| `ClickHouse 不可用` | 容器在但客户端连不上 | `docker exec <容器> clickhouse-client --query 'SELECT 1'` 排查 |
| `Superset 不可用` | 元数据库容器未运行或库名不对 | `docker ps` 确认 `superset-6.0-postgres`，设置 `SS_CONTAINER` / `SS_DB` |

---

## 2. 启动与迁移

```powershell
powershell -File scripts\bluegreen.ps1 up
powershell -File scripts\bluegreen.ps1 migrate
powershell -File scripts\bluegreen.ps1 status
```

`migrate` 输出每个版本一次，重复执行会跳过：

```text
[pg] 应用 V001_init
[pg] 应用 V002_expand
...
[ch] 应用 V001_init
[ch] 应用 V002_expand
```

`status` 预期（干净基线）：

```text
[pg] 状态
 orders | blue | 2026-11-29 21:29:34+08
 blue_rows | green_rows | backfill_last_id | blue_max_id
      5000 |          0 |                  |        5000
[ch] 状态
orders	blue	2026-11-29 13:29:37.265
200000	0	0	200000
```

判读：

- `active_target=blue`：读入口指向旧结构，符合初始状态。
- `green_rows=0`：还没回填，正常。
- `migrate` 重跑报 `relation already exists`：说明迁移记录丢失，检查 `meta.schema_migrations`（PG）或 `bluegreen.schema_migrations`（CH），必要时 `reset`。

---

## 3. 校验（verify）

```powershell
powershell -File scripts\bluegreen.ps1 verify -ReportPath reports\verify.md
```

每次校验固定三项，任一 FAIL 命令以非 0 退出：

| 检查项 | 含义 | 不通过通常意味着 |
|---|---|---|
| `row_count` | 两侧行数一致 | 回填未完成、触发器/双写缺失 |
| `amount_sum` | 金额合计一致 | 回填值错误、更新丢失 |
| `content_diff` | 全字段双向对称差为 0 | 两侧内容出现分叉 |

手工复核（PG）：

```sql
-- 三元组明细
SELECT * FROM meta.verify_orders();
-- 当前指向
SELECT name, active_target, switched_at FROM meta.bluegreen_state;
-- 回填进度
SELECT last_id, completed_at, updated_at FROM meta.backfill_progress;
-- 应用视角
SELECT count(*) FROM api.orders;
```

手工复核（ClickHouse）：

```sql
SELECT active_target FROM bluegreen.bluegreen_state FINAL WHERE name = 'orders';
SELECT last_id, completed FROM bluegreen.backfill_progress FINAL WHERE table_name = 'orders';
SELECT count() FROM bluegreen.api_orders;
```

对称差的手工写法（两个方向都要查）：

```sql
-- PG
(SELECT id, customer_id, amount, status, created_at, currency, note FROM app.orders_blue
 EXCEPT
 SELECT id, customer_id, amount, status, created_at, currency, note FROM app.orders_green);

-- CH
SELECT id, customer_id, amount, status, created_at, currency, note, _version
FROM bluegreen.orders_blue FINAL
EXCEPT
SELECT id, customer_id, amount, status, created_at, currency, note, _version
FROM bluegreen.orders_green FINAL;
```

注意：PG 的 `content_diff` 不比较 `updated_at`，双写会让两侧出现微秒级差异；CH 必须比较 `_version`，它是去重依据。

Superset 侧固定五项：

| 检查项 | 含义 | 不通过通常意味着 |
|---|---|---|
| `physical_rows` | report schema 下 blue / green 物理表行数一致 | 数据镜像没跑或 `sync` 中断 |
| `dataset_mirror` | 影子 dataset 覆盖 blue 的全部列（含改名） | `expand` 未执行或列改名清单缺失 |
| `chart_mirror` | 影子 chart 的 `params` 等于改名后的 blue `params` | 用户改过图表但没执行 `sync` |
| `dashboard_bindings` | 看板里的 chart 引用都存在，被跟踪 chart 都有影子 | 用户新加的图表还没同步，或 chart 被删 |
| `orphan_objects` | 映射里的 green 对象都还在 | 影子对象被手工删除，重跑 `sync` |

手工复核（Superset 元数据库）：

```sql
\c superset
SELECT name, active_target, switched_at FROM bluegreen.ss_state;
SELECT blue_table, green_table, bluegreen.ss_target_mode(id) FROM bluegreen.ss_targets;
SELECT kind, mode, blue_id, green_id, name FROM bluegreen.ss_plan ORDER BY kind, blue_id NULLS LAST;
SELECT * FROM bluegreen.ss_progress ORDER BY target_id;
SELECT * FROM bluegreen.ss_verify();
```

直接查看看板是否已切到影子 chart：

```sql
SELECT dashboard_title, position_json::jsonb -> 'ROW-orders' -> 'children' AS charts
FROM public.dashboards WHERE slug = 'orders-overview';
```

---

## 4. 分批回填

```powershell
powershell -File scripts\bluegreen.ps1 backfill -BatchSize 500 -ChBatchSize 50000
```

PG 每批输出一行，`finished=t` 结束：

```text
[pg] 回填批次 processed=500 last_id=500 finished=f
...
[pg] 回填批次 processed=480 last_id=5000 finished=t
[ch] 回填进度 50000/200000
...
```

行为约定：

- 幂等：重复执行不会重复写入（PG `ON CONFLICT DO NOTHING`，CH 靠 `ReplacingMergeTree`）。
- 可中断：进度在 `backfill_progress`，中断后从 `last_id` 续跑。
- 不覆盖新值：回填期间双写已写入的更新不会被旧快照覆盖。
- 回填完成后 PG 会 `setval` 对齐绿表序列，CH 会写 `completed=1`。

回填很慢时：调大 `-ChBatchSize`；PG 侧按主键区间推进，调大 `-BatchSize` 减少往返。

### 4.1 Superset 语义层同步

```powershell
powershell -File scripts\bluegreen.ps1 sync -Engine superset
```

输出逐对象列出，包含数据镜像与影子对象刷新：

```text
[superset] data     report.orders_green              mirrored（写入或更新 400 行）
[superset] dataset  report.orders_blue               shadow（影子 dataset id=114）
[superset] chart    订单金额按状态                     shadow（影子 chart id=294）
[superset] dataset  report.customers_blue            repoint（切换时原地重指向 report.customers_green）
[superset] 已清理 Redis 缓存
```

行为约定：

- `repoint` 目标只登记映射，不复制 chart；`shadow` 目标复制 dataset 结构、指标与每个 chart。
- 发布窗口内用户新保存的 chart 会在下一次 `sync` 被自动发现（`ss_expand()` 按目标表扫描，没有硬编码 id）。
- 重复执行安全：影子 chart 按名称 + dataset 去重，`params` 有变化才更新。

---

## 5. 切换到 green

```powershell
powershell -File scripts\bluegreen.ps1 switch -Target green
```

门禁（不满足直接拒绝，不会半切换）：

1. PG：回填完成过（`completed_at` 非空）+ `verify_orders()` 全过。
2. CH：`completed=1` + 三项校验全过。
3. Superset：`ss_progress` 全部目标 `completed_at` 非空 + 五项校验全过。

成功输出：

```text
[pg] 已切换到 green
[ch] 已切换到 green
[superset] 已切换到 green
```

切换动作本身是原子的：

- PG：`CREATE OR REPLACE VIEW api.orders` 与状态更新在同一事务提交。
- CH：`CREATE OR REPLACE VIEW bluegreen.api_orders` 是元数据操作。
- Superset：`repoint` 目标改 dataset 的 `table_name`/`schema`，`shadow` 目标改看板的 `position_json`、`json_metadata`、`dashboard_slices`，同一事务提交；提交后清 Redis 缓存。

确需跳过门禁（只在实验环境）：

```powershell
powershell -File scripts\bluegreen.ps1 switch -Target green -Force
```

---

## 6. 观察、写入与回滚

切换后继续跑业务写入（脚本用视图模拟；真实应用无需改连接串）：

```powershell
powershell -File scripts\bluegreen.ps1 verify
powershell -File scripts\bluegreen.ps1 rollback
powershell -File scripts\bluegreen.ps1 verify
```

回滚安全的前提是双向双写仍在：

- PG：视图切回 `orders_blue`，green 上的触发器已把切换期间的写入同步回 blue。
- CH：写入方同时写两张表，回滚不依赖补数据。
- Superset：用 `bluegreen.ss_dashboard_layouts` 里的快照恢复看板布局，dataset 的 `table_name` 改回 blue 表。

验收标准：回滚后的 `verify` 仍全 PASS，且行数比切换前更多（包含切换期间的增量）。

---

## 7. 收尾 contract

```powershell
powershell -File scripts\bluegreen.ps1 contract
```

前置：`active_target=green`（否则拒绝，除非 `-Force`）。执行内容：

- PG：删双写触发器、双写函数、蓝表、回填进度。
- CH：删蓝表、回填进度。
- Superset：删 blue 侧 dataset / chart 与 `report.orders_blue`、`report.customers_blue`，清空布局快照。
- 读入口保留，仍可正常查询。

注意：此后不可回滚。生产上建议至少观察一个完整业务周期（覆盖对账/月结）再执行。

---

## 8. 自动化

### 8.1 一条命令跑发布

`pipeline` 面向真实数据：不注入测试流量，按 迁移 → 基线校验 → 回填 → 门禁校验 → 切换 → 切换后校验 执行。

```powershell
powershell -File scripts\bluegreen.ps1 pipeline -ReportPath reports\pipeline.md
```

### 8.2 一条命令跑演练

`drill` 额外注入读写流量，并验证回滚：

```powershell
powershell -File scripts\bluegreen.ps1 drill -ReportPath reports\drill.md
```

### 8.3 报告与退出码

- `-ReportPath` 把执行过程与校验结果写成 Markdown，可直接作为 CI artifact。
- 成功退出码 `0`，任何失败退出码 `1`，可直接用于流水线判定。

报告示例：

```markdown
# 蓝绿发布执行报告
- 命令：`drill`
- 时间：2026-11-29 21:40:12 +08:00
- 引擎：`all`
- PostgreSQL：`bg@bg-postgres/bluegreen`
- ClickHouse：`default@clickhouse-server-1/bluegreen`

```text
===== 蓝绿发布演练开始 =====
...
[pg] PASS  content_diff 差异行数=0
===== 演练完成：切换、回滚、数据一致性均通过 =====
```
```

### 8.4 CI

[.github/workflows/bluegreen-drill.yml](../.github/workflows/bluegreen-drill.yml) 在 GitHub Actions 上：

1. `docker compose --profile ci up -d --wait` 拉起 PostgreSQL + `bg-clickhouse` + `bg-superset-meta`；
2. `check` 预检；
3. `drill -ReportPath artifacts/drill.md`（含 Superset 对象切换与回滚）；
4. 归档 `artifacts/`，失败时打印容器日志并清理。

本地想模拟 CI 的 ClickHouse / Superset，而不是复用共享集群：

```powershell
docker compose --profile ci up -d --wait
$env:CH_CONTAINER='bg-clickhouse'; $env:CH_USER='default'; $env:CH_PASSWORD=''
$env:SS_CONTAINER='bg-superset-meta'; $env:SS_USER='superset'; $env:SS_PASSWORD='superset'
```

---

## 9. 复用到新表

以 `orders` 为例，新增一张 `payments` 需要改四处：

1. **PG 迁移**：复制 `V001~V005` 中与 `orders` 相关的表名、函数名（`meta.backfill_payments`、`meta.verify_payments`、`meta.switch_payments`）、视图名（`api.payments`），版本号顺延。
2. **CH 迁移**：在 `bluegreen` 库建 `payments_blue` / `payments_green`，读入口 `payments_api`，进度表增加一行 `('payments', 0, 0)`。
3. **脚本**：`bluegreen.ps1` 里目前表名是硬编码的（`orders_*`、`backfill_orders`、`switch_orders`）。复制一个同名参数化函数，或把表名抽成参数（推荐后续演进方向）。
4. **校验**：为新表补一条 `verify_*`，确保 `content_diff` 覆盖全部业务列。
5. **Superset**：在 `bluegreen.ss_targets` 增加一行（blue/green schema 与表名），有列改名时同步写 `bluegreen.ss_column_renames`；之后 `sync -Engine superset` 会自动发现该表上的 dataset / chart / dashboard，不需要改脚本。演示对象可直接删掉 `report` schema 只保留自己的表。

命名约定（保持可读性）：

| 对象 | PG | ClickHouse |
|---|---|---|
| 旧结构 | `app.<表>_blue` | `bluegreen.<表>_blue` |
| 新结构 | `app.<表>_green` | `bluegreen.<表>_green` |
| 读入口 | `api.<表>` | `bluegreen.<表>_api` |
| 回填进度 | `meta.backfill_progress` 一行 | `bluegreen.backfill_progress` 一行 |
| 切换函数 | `meta.switch_<表>` | 对应 `ops/switch_*.sql` |

---

## 10. 故障排查

| 现象 | 可能原因 | 处理 |
|---|---|---|
| `switch` 报“回填尚未完成” | `backfill_progress.completed_at` 为空 | 重跑 `backfill`，确认 `finished=t` |
| `switch` 报“一致性校验未通过” | 两侧有分叉 | 先 `verify` 看具体项；检查双写是否被禁用 |
| CH 两侧状态不一致 | `_version` 未严格递增，等值行保留不确定 | 更新批次使用更大的 `_version`（脚本已内置 `Next-ChVersion`） |
| PG 回滚后插入撞主键 | 目标表自增序列落后 | `switch_orders` 已内置 `setval` 对齐；手工修复：`SELECT setval(pg_get_serial_sequence('app.orders_blue','id'), (SELECT max(id) FROM app.orders_blue));` |
| `migrate` 重复执行报对象已存在 | 迁移记录丢失 | 检查 `schema_migrations`；PoC 可直接 `reset` |
| CH 报 `Cannot parse …` | SQL 文件编码/语法 | 确认文件为 UTF-8；用 `clickhouse-client --multiquery` 手工重放 |
| `reset` 后 CH 库还在 | `DROP DATABASE` 失败 | 手工 `DROP DATABASE bluegreen SYNC` |
| `switch` 报“Superset 影子对象尚未复制完成” | `ss_progress.completed_at` 为空 | 先跑 `sync -Engine superset` |
| 看板切换后仍显示旧布局 | Superset 的 Redis 缓存未清 | `docker exec superset-6.0-redis redis-cli FLUSHALL`，或重启 Superset |
| Superset 图表报“列不存在” | 改名清单与物理表不一致 | 核对 `bluegreen.ss_column_renames` 与 `report` schema 的实际列 |
| `sync` 后影子 chart 重复 | 历史映射残留 | 重跑 `sync`（`ss_expand` 会清理指向已删除对象的映射） |

常用定位命令：

```powershell
docker compose logs --tail 100 postgres
docker exec clickhouse-server-1 clickhouse-client --query "SELECT * FROM system.query_log ORDER BY event_time DESC LIMIT 5"
powershell -File scripts\bluegreen.ps1 status
```

---

## 11. 发布验收清单

- [ ] `check` 通过，Docker、PostgreSQL、ClickHouse、Superset 均可用
- [ ] `migrate` 无报错，`status` 显示 `active_target=blue`
- [ ] `backfill` 完成（PG `finished=t`，CH `completed=1`，Superset 影子对象 100%）
- [ ] 切换前 `verify` 全 PASS（PG/CH 三项，Superset 五项）
- [ ] `switch -Target green` 秒级完成，Superset 看板 URL 与 id 未变
- [ ] 切换后真实读写无报错，`verify` 仍全 PASS
- [ ] `rollback` 后 `verify` 仍全 PASS（验证回滚可用）
- [ ] 观察期内无数据分叉，再决定 `contract`
- [ ] 报告已归档（`-ReportPath` 或 CI artifact）
