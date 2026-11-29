# database-blue-green

PostgreSQL + ClickHouse 的 **schema 变更零停机发布（蓝绿）** 可运行 PoC。

核心不是"再买一套数据库"，而是让应用只依赖一个稳定入口，发布时把这个入口原子地指向新结构，旧结构保留一段时间随时可回切。

## 目标与范围

- 应用连接串、表名、列名在发布过程中不变，旧版本与新版本可以同时运行。
- 破坏性变更（删列、改类型、换排序键）拆成两次发布：先扩展，再收尾。
- 切流秒级完成，回滚是可重复执行的命令，不只是文档里的口头承诺。
- 本轮只做 **schema / 表结构级蓝绿**；整库双集群切换（逻辑复制 + 主备倒换）不在范围内。

## 核心机制

```mermaid
flowchart LR
    App["应用 v1 / v2"] --> View["api.orders 视图"]
    View -->|"切换后"| Green["orders_green"]
    View -.->|"回滚"| Blue["orders_blue"]
    Blue <-->|"双向双写"| Green
```

五个阶段：

| 阶段 | 动作 | 失败影响 |
|---|---|---|
| Expand | 建绿表、补新列、建双写 | 无，旧代码不受影响 |
| Dual-write | 新写入同时落到两侧 | 写入延迟略增 |
| Backfill | 分批回填历史数据，幂等可续跑 | 可中断，进度可查 |
| Verify | 行数、金额合计、对称差 | 不通过则拒绝切换 |
| Switch / Rollback | 视图原子重指向 | 秒级，双向可逆 |
| Contract | 删除旧结构与双写 | 不可逆，确认后再执行 |

**为什么回滚不会丢数据**：双写在切换前后始终存在。切到 green 之后的新写入会通过 green 上的触发器同步回 blue，所以回切 blue 时数据是完整的。

## 目录结构

```text
database-blue-green/
├─ docker-compose.yml            # 只启动 PostgreSQL（复用本地 postgres:16 镜像）
├─ .env.example
├─ migrations/
│  ├─ pg/
│  │  ├─ V001_init.sql           # 蓝表 + api.orders 视图 + 状态表
│  │  ├─ V002_expand.sql         # 加列、绿表、双向双写触发器、视图扩列
│  │  ├─ V003_backfill.sql       # 分批回填函数（幂等、可续跑）
│  │  ├─ V004_verify.sql         # 一致性校验函数
│  │  ├─ V005_switch.sql         # 带门禁的原子切流函数
│  │  └─ ops/contract.sql        # 收尾（手动执行）
│  └─ ch/
│     ├─ V001_init.sql           # 蓝表 + 视图 + 状态表
│     ├─ V002_expand.sql         # 新排序键绿表 + 回填进度表
│     └─ ops/switch_green.sql / switch_blue.sql / contract.sql
├─ scripts/bluegreen.ps1         # 唯一编排入口
├─ docs/runbook.md               # 分步操作、预期输出、排障与验收清单
└─ .github/workflows/bluegreen-drill.yml  # CI：拉起 bg-clickhouse 并跑 check + drill
```

## 快速开始

> 分步操作、每步预期输出、排障表与验收清单见 **[docs/runbook.md](docs/runbook.md)**。

前置：

- Docker Desktop 已启动；
- 机器上已有运行中的 ClickHouse 容器（默认 `clickhouse-server-1`，用户 `default` 无密码）。不新建 ClickHouse 服务，也不重复拉取镜像：PostgreSQL 使用本地已有的 `postgres:16`，`pull_policy: missing`。

可通过环境变量覆盖接入目标：

```powershell
$env:CH_CONTAINER = 'clickhouse-server-1'   # 已在运行的容器名
$env:CH_USER = 'default'
$env:CH_PASSWORD = ''
$env:CH_DB = 'bluegreen'                    # 本 PoC 独占的库
```

ClickHouse 侧所有对象收拢在 `bluegreen` 库（`orders_blue` / `orders_green` / `api_orders` / 状态与进度表），不会在其他库里建表。

```powershell
# 0. 预检：Docker、PostgreSQL、ClickHouse 连通性
powershell -File scripts\bluegreen.ps1 check

# 1. 启动 PostgreSQL（ClickHouse 复用已有容器，只做连通性检查）
powershell -File scripts\bluegreen.ps1 up

# 2. 应用迁移（幂等，重复执行会跳过已应用版本）
powershell -File scripts\bluegreen.ps1 migrate

# 3. 一条命令跑完整演练：流量 -> 回填 -> 校验 -> 切换 -> 回滚 -> 再切换
powershell -File scripts\bluegreen.ps1 drill -ReportPath reports\drill.md
```

真实发布（不注入测试流量）：

```powershell
powershell -File scripts\bluegreen.ps1 pipeline -ReportPath reports\pipeline.md
```

也可以分步执行：

```powershell
powershell -File scripts\bluegreen.ps1 status
powershell -File scripts\bluegreen.ps1 backfill -BatchSize 500
powershell -File scripts\bluegreen.ps1 verify
powershell -File scripts\bluegreen.ps1 switch -Target green
powershell -File scripts\bluegreen.ps1 rollback
powershell -File scripts\bluegreen.ps1 contract      # 不可逆，确认后再执行
powershell -File scripts\bluegreen.ps1 reset         # 删 PG 卷 + DROP bluegreen 库后重建
```

| 命令 | 说明 |
|---|---|
| `check` | 预检 Docker、PostgreSQL、ClickHouse 与目标库 |
| `up` / `down` / `reset` | 启停 PostgreSQL；`reset` 删 PG 数据卷并删除 ClickHouse 的 `bluegreen` 库，不影响共享集群其他库 |
| `migrate` | 按 `V*.sql` 顺序应用，记录在各自的 `schema_migrations` |
| `backfill` | PG 调函数分批推进；CH 按 id 区间分批 |
| `verify` | 行数、金额合计、全字段对称差 |
| `switch -Target green\|blue` | 带门禁的切流，`-Force` 可跳过校验 |
| `rollback` | 等价于 `switch -Target blue` |
| `contract` | 删除旧结构与双写，之后不可回滚 |
| `pipeline` | 迁移 → 校验 → 回填 → 门禁校验 → 切换 → 切换后校验（面向真实数据） |
| `drill` | 注入读写流量并验证回滚的端到端演练 |
| `-Engine pg\|ch\|all` | 只操作某一个引擎（默认 all） |
| `-ReportPath <文件>` | 把执行过程与校验结果写成 Markdown 报告 |

自动化：脚本成功退出码 `0`、失败 `1`，报告可直接作为 CI artifact；[.github/workflows/bluegreen-drill.yml](.github/workflows/bluegreen-drill.yml) 在 CI 中用 compose 的 `ci` profile 拉起 `bg-clickhouse` 后跑 `check` + `drill`。

## PostgreSQL 实现要点

- **视图即发布开关**：`api.orders` 是简单视图，在 PG 中自动可读写。应用只写视图，不关心当前指向哪张表。
- **`CREATE OR REPLACE VIEW` 的兼容约束**：只能在末尾追加列，不能改名、改序、改类型。所以 `V002` 先把视图补齐到 8 列，切蓝切绿共用同一份列定义。
- **双向双写用触发器**：会话变量 `bluegreen.replicating` 防止两侧触发器互相递归；`INSERT ... ON CONFLICT DO UPDATE` 兼容"对侧还没有这一行"的回填竞态。
- **回填只补缺**：`ON CONFLICT (id) DO NOTHING`，不会用旧快照覆盖双写写入的新值；回填期间临时打开递归保护，避免反向覆盖蓝表。
- **回填结束对齐自增序列**：`setval` 到 `max(id)`，保证切换后不带 id 的插入不会撞主键。
- **切换门禁**：历史回填必须完成过一次（`backfill_progress.completed_at` 非空），且 `verify_orders()` 全部通过，否则函数直接 `RAISE EXCEPTION`。不能用 `last_id >= max(id)` 判断，切换期间的新增写入会让它永远不成立。
- **防锁**：容器启动带 `lock_timeout=3s`；生产上的大表索引应使用 `CREATE INDEX CONCURRENTLY`，约束先 `NOT VALID` 再 `VALIDATE CONSTRAINT`。

## ClickHouse 实现要点

- **复用已有服务**：不新建 ClickHouse 容器，脚本通过 `docker exec` 进入 `clickhouse-server-1` 执行；SQL 文件从 stdin 送入，依赖容器内已有的 `clickhouse-client`。
- **单库隔离**：所有对象放在 `bluegreen` 库，`reset` 只 `DROP DATABASE bluegreen`，不触碰共享集群的其他库。
- **蓝绿动因不同**：ClickHouse 换 `ORDER BY` / `PARTITION BY` / 引擎必须新建表重建，所以绿表用 `(currency, created_at, id)` 排序键。
- **没有触发器**：双写必须由写入方完成（应用、CDC 或 Flink）。本 PoC 用脚本对两张表写同一批数据，并保证 `_version`、`created_at` 完全一致。
- **`_version` 必须严格递增**：更新批次要和新增批次用不同的版本号，否则 `ReplacingMergeTree` 等值时保留哪行不确定，两侧会出现状态不一致（演练中实际踩到过）。
- **不要用互指的物化视图做双向双写**：插入会级联触发，形成死循环。单向 MV 又会让回滚丢数据。
- **去重靠 `ReplacingMergeTree(_version)`**，读入口 `bluegreen.api_orders` 视图带 `FINAL`。
- **写入入口不能是普通 VIEW**：ClickHouse 视图不可写。生产上用 `Distributed` 表或写入服务按 `active_target` 路由；读入口仍可用视图原子切换。
- **回填按 id 区间**，避免一次性大事务（ClickHouse 是大批量导入模型，区间可调大）。

## 演练结果

本机实测（Windows + Docker Desktop；PostgreSQL 16 独立容器，ClickHouse 复用现有 `clickhouse-server-1` 25.12），`drill` 全流程通过：

| 阶段 | PostgreSQL | ClickHouse |
|---|---|---|
| 基线数据 | 5,000 行 | 200,000 行 |
| 增量（每轮） | +200 新增 / 100 更新 / 20 删除 | +1,000 新增 / 500 更新 |
| 切换前校验 | 5,180 行，金额合计 2,874,220.64，对称差 0 | 201,000 行，金额合计 110,339,500，对称差 0 |
| 切换 green | PASS | PASS |
| 切换后写入再校验 | 5,360 行，对称差 0 | 202,000 行，对称差 0 |
| 回滚 blue + 写入再校验 | 5,540 行，对称差 0 | 203,000 行，对称差 0 |
| 切换耗时 | 1.39 s（含门禁全量校验） | 同批执行 |
| 回滚耗时 | 0.35 s | 同批执行 |
| contract 后入口仍可读 | 5,540 行 | 203,000 行 |

关键结论：

- 切换阶段全部校验 PASS，`content_diff = 0` 表示两侧逐行一致（不含 `updated_at` 的微秒差）。
- 切换后继续写入、再回滚，蓝表能拿到切换期间的增量，证明双向双写让回滚真正可用。
- `contract` 删除蓝表后 `api.orders` / `bluegreen.api_orders` 仍可正常读取，说明收尾不依赖旧结构。
- ClickHouse 侧第一次演练出现 500 行状态不一致，根因是更新批次与新增批次复用了同一个 `_version`；改为严格递增后归零。

> 数值每次演练会随机生成，以上为本机一次实际运行的输出。

## 生产化建议

1. **迁移工具**：把 `V*.sql` 交给 Flyway / Liquibase / Atlas 管理，本脚本的 `meta.schema_migrations` 只是 PoC 替代品。
2. **双写位置**：PG 触发器适合中小写入量；高写入量场景改为应用层双写或 CDC（Debezium），避免触发器放大写延迟。
3. **连接入口**：GKE 上保持应用连接串不变，切换落在视图、PgBouncer 配置或服务发现层；不要要求应用重启。
4. **观测**：对双写延迟、回填速率、两侧行数差、`_version` 落后量建监控，门禁自动读取这些指标。
5. **收尾节奏**：切换后至少保留一个完整业务周期（覆盖对账、月结）再执行 `contract`。
6. **权限**：生产账号不应有 `DROP TABLE` 权限，`contract` 用独立高权限任务执行并留审计记录。
