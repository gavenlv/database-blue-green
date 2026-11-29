#requires -Version 5.1
<#
数据库蓝绿发布编排脚本（Windows PowerShell 5.1+ / PowerShell 7+）

用法：
  powershell -File scripts\bluegreen.ps1 check                 # 预检环境
  powershell -File scripts\bluegreen.ps1 up                    # 启动 PostgreSQL
  powershell -File scripts\bluegreen.ps1 migrate               # 应用迁移
  powershell -File scripts\bluegreen.ps1 pipeline -ReportPath reports\pipeline.md
  powershell -File scripts\bluegreen.ps1 backfill -BatchSize 500
  powershell -File scripts\bluegreen.ps1 verify -ReportPath reports\verify.md
  powershell -File scripts\bluegreen.ps1 switch -Target green
  powershell -File scripts\bluegreen.ps1 rollback
  powershell -File scripts\bluegreen.ps1 status
  powershell -File scripts\bluegreen.ps1 contract
  powershell -File scripts\bluegreen.ps1 drill -ReportPath reports\drill.md
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('check', 'up', 'down', 'reset', 'migrate', 'backfill', 'verify',
                 'switch', 'rollback', 'contract', 'status', 'pipeline', 'drill')]
    [string]$Command,

    [ValidateSet('pg', 'ch', 'all')]
    [string]$Engine = 'all',

    [ValidateSet('blue', 'green')]
    [string]$Target = 'green',

    [int]$BatchSize = 500,

    [int]$ChBatchSize = 50000,

    # 可选：把本次执行的校验与耗时写成 Markdown 报告（便于 CI 归档）
    [string]$ReportPath,

    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$script:repoRoot = Split-Path -Parent $PSScriptRoot
$script:prevOutEncoding = [Console]::OutputEncoding
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$script:pgUser = if ($env:PG_USER) { $env:PG_USER } else { 'bg' }
$script:pgPass = if ($env:PG_PASSWORD) { $env:PG_PASSWORD } else { 'bg' }
$script:pgDb = if ($env:PG_DB) { $env:PG_DB } else { 'bluegreen' }
# ClickHouse 复用已在运行的容器，不新建服务
$script:chContainer = if ($env:CH_CONTAINER) { $env:CH_CONTAINER } else { 'clickhouse-server-1' }
$script:chUser = if ($env:CH_USER) { $env:CH_USER } else { 'default' }
$script:chPass = if ($env:CH_PASSWORD) { $env:CH_PASSWORD } else { '' }
$script:chDb = if ($env:CH_DB) { $env:CH_DB } else { 'bluegreen' }
$script:chLastVersion = 0

$script:reportLines = New-Object System.Collections.ArrayList

function Write-ReportLine {
    param([string]$Text)
    $null = $script:reportLines.Add($Text)
    Write-Host $Text
}

function Save-Report {
    if (-not $ReportPath) { return }
    $full = $ReportPath
    if (-not [IO.Path]::IsPathRooted($full)) { $full = Join-Path $script:repoRoot $full }
    $dir = Split-Path -Parent $full
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $meta = @(
        '# 蓝绿发布执行报告',
        '',
        "- 命令：``$Command``",
        "- 时间：$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')",
        "- 引擎：``$Engine``",
        "- PostgreSQL：``$script:pgUser@bg-postgres/$script:pgDb``",
        "- ClickHouse：``$script:chUser@$script:chContainer/$script:chDb``",
        '',
        '```text'
    )
    $meta += $script:reportLines.ToArray()
    $meta += '```'
    [IO.File]::WriteAllLines($full, [string[]]$meta, (New-Object Text.UTF8Encoding($false)))
    Write-Host "[report] 已写入 $full"
}


function Assert-Docker {
    try {
        Invoke-Native -Exe 'docker' -Arguments @('info') -FailMessage 'Docker 未运行' | Out-Null
    }
    catch {
        throw 'Docker 未运行，请先启动 Docker Desktop'
    }
}

function Invoke-Native {
    param(
        [string]$Exe,
        [string[]]$Arguments,
        [string]$FailMessage
    )
    # PowerShell 5.1 会把原生命令的 stderr 当成终止错误，这里改为按退出码判断
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $Exe @Arguments 2>&1
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prev
    }
    if ($code -ne 0) {
        throw "$FailMessage`n$($out | Out-String)"
    }
    return ((($out | Out-String) -replace "`r`n", "`n").Trim())
}

function Invoke-NativeInput {
    param(
        [string]$Exe,
        [string[]]$Arguments,
        [string]$InputText,
        [string]$FailMessage
    )
    # 已有容器没有挂载 migrations 目录，通过 stdin 把 SQL 送进 clickhouse-client
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = $InputText | & $Exe @Arguments 2>&1
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prev
    }
    if ($code -ne 0) {
        throw "$FailMessage`n$($out | Out-String)"
    }
    return ((($out | Out-String) -replace "`r`n", "`n").Trim())
}

function Assert-ClickHouse {
    try {
        $state = Invoke-Native -Exe 'docker' -Arguments @('inspect', '-f', '{{.State.Running}}', $script:chContainer) -FailMessage "找不到 ClickHouse 容器 $script:chContainer"
    }
    catch {
        throw "找不到 ClickHouse 容器 $script:chContainer，请确认已在运行或设置 CH_CONTAINER"
    }
    if ($state -ne 'true') {
        throw "ClickHouse 容器 $script:chContainer 未运行"
    }
    $null = Invoke-Native -Exe 'docker' -Arguments @('exec', $script:chContainer, 'clickhouse-client', '--query', 'SELECT 1') -FailMessage 'ClickHouse 不可用'
}

function Start-Stack {
    Assert-Docker
    Write-Host '[stack] 启动 PostgreSQL（ClickHouse 复用已有容器）...'
    Invoke-Native -Exe 'docker' -Arguments @('compose', 'up', '-d', '--wait') -FailMessage '容器启动失败' | Out-Null
    Assert-ClickHouse
    Write-Host "[stack] 已就绪：bg-postgres + $script:chContainer"
}

function Stop-Stack {
    Assert-Docker
    Invoke-Native -Exe 'docker' -Arguments @('compose', 'down', '--remove-orphans') -FailMessage '容器停止失败' | Out-Null
    Write-Host '[stack] PostgreSQL 已停止（数据卷保留）；ClickHouse 为外部容器，未受影响'
}

function Reset-Stack {
    Assert-Docker
    Invoke-Native -Exe 'docker' -Arguments @('compose', 'down', '-v', '--remove-orphans') -FailMessage '清理失败' | Out-Null
    Write-Host '[stack] 已删除 PostgreSQL 容器与数据卷'
    # ClickHouse 是共享集群，只删本 PoC 的数据库
    Invoke-Ch -Sql "DROP DATABASE IF EXISTS $($script:chDb) SYNC" | Out-Null
    Write-Host "[stack] 已删除 ClickHouse 库 $($script:chDb)"
    Start-Stack
}

function Invoke-Pg {
    param(
        [string]$Sql,
        [string]$File,
        [switch]$Tuples
    )
    $cmd = @('compose', 'exec', '-T', 'postgres', 'psql',
             '-U', $script:pgUser, '-d', $script:pgDb, '-v', 'ON_ERROR_STOP=1')
    if ($Tuples) { $cmd += '-tA' }
    if ($File) { $cmd += @('-f', "/migrations/$File") }
    else { $cmd += @('-c', $Sql) }

    return (Invoke-Native -Exe 'docker' -Arguments $cmd -FailMessage 'PostgreSQL 执行失败')
}

function Invoke-Ch {
    param(
        [string]$Sql,
        [string]$File
    )
    $client = @('clickhouse-client')
    if ($script:chUser) { $client += @('--user', $script:chUser) }
    if ($script:chPass) { $client += @('--password', $script:chPass) }

    if ($File) {
        $path = Join-Path (Join-Path $script:repoRoot 'migrations') $File
        $text = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
        $arguments = @('exec', '-i', $script:chContainer) + $client + @('--multiquery')
        return (Invoke-NativeInput -Exe 'docker' -Arguments $arguments -InputText $text -FailMessage "ClickHouse 执行失败($File)")
    }

    $arguments = @('exec', $script:chContainer) + $client + @('--format', 'TabSeparated', '--query', $Sql)
    return (Invoke-Native -Exe 'docker' -Arguments $arguments -FailMessage 'ClickHouse 执行失败')
}

function Initialize-PgMeta {
    Invoke-Pg -Sql 'CREATE SCHEMA IF NOT EXISTS meta; CREATE TABLE IF NOT EXISTS meta.schema_migrations (version text PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now())' | Out-Null
}

function Initialize-ChMeta {
    Invoke-Ch -Sql "CREATE DATABASE IF NOT EXISTS $($script:chDb)" | Out-Null
    Invoke-Ch -Sql "CREATE TABLE IF NOT EXISTS $($script:chDb).schema_migrations (engine String, version String, applied_at DateTime64(3) DEFAULT now64(3)) ENGINE = ReplacingMergeTree(applied_at) ORDER BY (engine, version)" | Out-Null
}

function Invoke-PgMigrations {
    Initialize-PgMeta
    $applied = (Invoke-Pg -Sql 'SELECT version FROM meta.schema_migrations' -Tuples) -split "`n"
    $files = Get-ChildItem -Path (Join-Path $script:repoRoot 'migrations/pg') -Filter 'V*.sql' | Sort-Object Name
    foreach ($file in $files) {
        if ($applied -contains $file.BaseName) {
            Write-Host "[pg] 跳过 $($file.BaseName)"
            continue
        }
        Write-Host "[pg] 应用 $($file.BaseName)"
        Invoke-Pg -File "pg/$($file.Name)" | Out-Null
        Invoke-Pg -Sql "INSERT INTO meta.schema_migrations (version) VALUES ('$($file.BaseName)')" | Out-Null
    }
}

function Invoke-ChMigrations {
    Initialize-ChMeta
    $applied = (Invoke-Ch -Sql "SELECT version FROM $($script:chDb).schema_migrations FINAL WHERE engine = 'ch'") -split "`n"
    $files = Get-ChildItem -Path (Join-Path $script:repoRoot 'migrations/ch') -Filter 'V*.sql' | Sort-Object Name
    foreach ($file in $files) {
        if ($applied -contains $file.BaseName) {
            Write-Host "[ch] 跳过 $($file.BaseName)"
            continue
        }
        Write-Host "[ch] 应用 $($file.BaseName)"
        Invoke-Ch -File "ch/$($file.Name)" | Out-Null
        Invoke-Ch -Sql "INSERT INTO $($script:chDb).schema_migrations VALUES ('ch', '$($file.BaseName)', now64(3))" | Out-Null
    }
}

function Invoke-Migrate {
    if ($Engine -eq 'pg' -or $Engine -eq 'all') { Invoke-PgMigrations }
    if ($Engine -eq 'ch' -or $Engine -eq 'all') { Invoke-ChMigrations }
}

function Invoke-PgBackfill {
    $guard = 0
    while ($true) {
        $line = Invoke-Pg -Sql "SELECT processed, last_id, finished FROM meta.backfill_orders($BatchSize)" -Tuples
        # psql -tA 的字段分隔符是 |
        $parts = $line -split '\|'
        Write-Host ("[pg] 回填批次 processed={0} last_id={1} finished={2}" -f $parts[0], $parts[1], $parts[2])
        if ($parts[2] -eq 't') { break }
        $guard++
        if ($guard -gt 100000) { throw '回填迭代次数异常，已中止' }
    }
}

function Invoke-ChBackfill {
    $db = $script:chDb
    $max = [int64](Invoke-Ch -Sql "SELECT max(id) FROM $db.orders_blue")
    $last = [int64](Invoke-Ch -Sql "SELECT last_id FROM $db.backfill_progress FINAL WHERE table_name = 'orders'")
    if ($max -le 0) {
        Invoke-Ch -Sql "INSERT INTO $db.backfill_progress VALUES ('orders', 0, 1, now64(3))" | Out-Null
        Write-Host '[ch] 无数据需要回填'
        return
    }
    while ($last -lt $max) {
        $next = [Math]::Min($last + $ChBatchSize, $max)
        $sql = "INSERT INTO $db.orders_green (id, customer_id, amount, status, created_at, currency, note, _version) SELECT id, customer_id, amount, status, created_at, currency, note, _version FROM $db.orders_blue WHERE id > $last AND id <= $next"
        Invoke-Ch -Sql $sql | Out-Null
        Invoke-Ch -Sql "INSERT INTO $db.backfill_progress VALUES ('orders', $next, 0, now64(3))" | Out-Null
        $last = $next
        Write-Host ("[ch] 回填进度 {0}/{1}" -f $last, $max)
    }
    Invoke-Ch -Sql "INSERT INTO $db.backfill_progress VALUES ('orders', $max, 1, now64(3))" | Out-Null
}

function Invoke-Backfill {
    if ($Engine -eq 'pg' -or $Engine -eq 'all') { Invoke-PgBackfill }
    if ($Engine -eq 'ch' -or $Engine -eq 'all') { Invoke-ChBackfill }
}

function Invoke-PgVerify {
    $rows = Invoke-Pg -Sql 'SELECT check_name, passed, detail FROM meta.verify_orders()' -Tuples
    $ok = $true
    foreach ($row in ($rows -split "`n")) {
        if (-not $row.Trim()) { continue }
        $parts = $row -split '\|'
        if ($parts[1] -eq 't') {
            Write-ReportLine ("[pg] PASS  {0,-12} {1}" -f $parts[0], $parts[2])
        }
        else {
            Write-ReportLine ("[pg] FAIL  {0,-12} {1}" -f $parts[0], $parts[2])
            $ok = $false
        }
    }
    return $ok
}

function Invoke-ChVerify {
    $db = $script:chDb
    $blueCount = [int64](Invoke-Ch -Sql "SELECT count() FROM $db.orders_blue FINAL")
    $greenCount = [int64](Invoke-Ch -Sql "SELECT count() FROM $db.orders_green FINAL")
    $blueSum = (Invoke-Ch -Sql "SELECT toString(sum(amount)) FROM $db.orders_blue FINAL")
    $greenSum = (Invoke-Ch -Sql "SELECT toString(sum(amount)) FROM $db.orders_green FINAL")
    $diffSql = "SELECT (SELECT count() FROM (SELECT id, customer_id, amount, status, created_at, currency, note, _version FROM $db.orders_blue FINAL EXCEPT SELECT id, customer_id, amount, status, created_at, currency, note, _version FROM $db.orders_green FINAL)) + (SELECT count() FROM (SELECT id, customer_id, amount, status, created_at, currency, note, _version FROM $db.orders_green FINAL EXCEPT SELECT id, customer_id, amount, status, created_at, currency, note, _version FROM $db.orders_blue FINAL))"
    $diff = [int64](Invoke-Ch -Sql $diffSql)

    $ok = $true
    if ($blueCount -eq $greenCount) {
        Write-ReportLine ("[ch] PASS  row_count    blue={0} green={1}" -f $blueCount, $greenCount)
    }
    else {
        Write-ReportLine ("[ch] FAIL  row_count    blue={0} green={1}" -f $blueCount, $greenCount)
        $ok = $false
    }
    if ($blueSum -eq $greenSum) {
        Write-ReportLine ("[ch] PASS  amount_sum   blue={0} green={1}" -f $blueSum, $greenSum)
    }
    else {
        Write-ReportLine ("[ch] FAIL  amount_sum   blue={0} green={1}" -f $blueSum, $greenSum)
        $ok = $false
    }
    if ($diff -eq 0) {
        Write-ReportLine '[ch] PASS  content_diff 差异行数=0'
    }
    else {
        Write-ReportLine ("[ch] FAIL  content_diff 差异行数={0}" -f $diff)
        $ok = $false
    }
    return $ok
}

function Invoke-Verify {
    Write-ReportLine '--- 一致性校验 ---'
    $ok = $true
    if ($Engine -eq 'pg' -or $Engine -eq 'all') {
        if (-not (Invoke-PgVerify)) { $ok = $false }
    }
    if ($Engine -eq 'ch' -or $Engine -eq 'all') {
        if (-not (Invoke-ChVerify)) { $ok = $false }
    }
    return $ok
}

function Invoke-PgSwitch {
    param([string]$SwitchTarget)
    $forceSql = if ($Force) { 'true' } else { 'false' }
    $message = Invoke-Pg -Sql "SELECT meta.switch_orders('$SwitchTarget', $forceSql)" -Tuples
    Write-Host "[pg] $message"
}

function Invoke-ChSwitch {
    param([string]$SwitchTarget)
    if ($SwitchTarget -eq 'green' -and -not $Force) {
        $progress = Invoke-Ch -Sql "SELECT last_id, completed FROM $($script:chDb).backfill_progress FINAL WHERE table_name = 'orders'"
        $parts = $progress -split "`t"
        if ($parts.Count -lt 2 -or $parts[1] -ne '1') {
            throw "回填尚未完成（last_id=$($parts[0])），拒绝切换；确需强切请加 -Force"
        }
        if (-not (Invoke-ChVerify)) {
            throw '一致性校验未通过，拒绝切换；确需强切请加 -Force'
        }
        Invoke-Ch -File 'ch/ops/switch_green.sql' | Out-Null
    }
    else {
        Invoke-Ch -File 'ch/ops/switch_blue.sql' | Out-Null
    }
    Write-Host "[ch] 已切换到 $SwitchTarget"
}

function Invoke-Switch {
    param([string]$SwitchTarget)
    if ($Engine -eq 'pg' -or $Engine -eq 'all') { Invoke-PgSwitch -SwitchTarget $SwitchTarget }
    if ($Engine -eq 'ch' -or $Engine -eq 'all') { Invoke-ChSwitch -SwitchTarget $SwitchTarget }
}

function Invoke-Contract {
    if ($Engine -eq 'pg' -or $Engine -eq 'all') {
        $state = Invoke-Pg -Sql "SELECT active_target FROM meta.bluegreen_state WHERE name = 'orders'" -Tuples
        if ($state -ne 'green' -and -not $Force) {
            throw "当前 active_target=$state，请先切到 green 再 contract（或加 -Force）"
        }
        Invoke-Pg -File 'pg/ops/contract.sql' | Out-Null
        Write-Host '[pg] 已删除蓝表与双写触发器'
    }
    if ($Engine -eq 'ch' -or $Engine -eq 'all') {
        $state = Invoke-Ch -Sql "SELECT active_target FROM $($script:chDb).bluegreen_state FINAL WHERE name = 'orders'"
        if ($state -ne 'green' -and -not $Force) {
            throw "当前 active_target=$state，请先切到 green 再 contract（或加 -Force）"
        }
        Invoke-Ch -File 'ch/ops/contract.sql' | Out-Null
        Write-Host '[ch] 已删除蓝表'
    }
}

function Show-Status {
    if ($Engine -eq 'pg' -or $Engine -eq 'all') {
        Write-Host '[pg] 状态'
        Invoke-Pg -Sql "SELECT name, active_target, switched_at FROM meta.bluegreen_state" | Write-Host
        Invoke-Pg -Sql "SELECT (SELECT count(*) FROM app.orders_blue) AS blue_rows, (SELECT count(*) FROM app.orders_green) AS green_rows, (SELECT last_id FROM meta.backfill_progress WHERE table_name = 'orders') AS backfill_last_id, (SELECT max(id) FROM app.orders_blue) AS blue_max_id" | Write-Host
    }
    if ($Engine -eq 'ch' -or $Engine -eq 'all') {
        Write-Host '[ch] 状态'
        $db = $script:chDb
        Invoke-Ch -Sql "SELECT name, active_target, switched_at FROM $db.bluegreen_state FINAL WHERE name = 'orders'" | Write-Host
        Invoke-Ch -Sql "SELECT (SELECT count() FROM $db.orders_blue FINAL) AS blue_rows, (SELECT count() FROM $db.orders_green FINAL) AS green_rows, (SELECT last_id FROM $db.backfill_progress FINAL WHERE table_name = 'orders') AS backfill_last_id, (SELECT max(id) FROM $db.orders_blue) AS blue_max_id" | Write-Host
    }
}

function Invoke-PgTraffic {
    param([int]$Rounds = 1)
    for ($i = 0; $i -lt $Rounds; $i++) {
        # 通过 api.orders 视图写入：无论视图指向蓝表还是绿表，双写触发器保证两侧一致
        Invoke-Pg -Sql "INSERT INTO api.orders (customer_id, amount, status) SELECT (g % 500) + 1, round((random() * 900 + 100)::numeric, 2), 'created' FROM generate_series(1, 200) AS g" | Out-Null
        Invoke-Pg -Sql "UPDATE api.orders SET status = 'paid', updated_at = now() WHERE id IN (SELECT id FROM api.orders ORDER BY id DESC LIMIT 100)" | Out-Null
        Invoke-Pg -Sql "DELETE FROM api.orders WHERE id IN (SELECT id FROM api.orders WHERE status = 'shipped' ORDER BY id DESC LIMIT 20)" | Out-Null
    }
    Write-Host "[pg] 已通过 api.orders 视图写入 $Rounds 轮增量（insert/update/delete）"
}

function Next-ChVersion {
    # ReplacingMergeTree 靠 _version 决胜，必须严格递增：更新批次要高于刚写入的新增批次
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    if ($now -le $script:chLastVersion) { $now = $script:chLastVersion + 1 }
    $script:chLastVersion = $now
    return $now
}

function Invoke-ChTraffic {
    # ClickHouse 无触发器：写入方必须同时写蓝表与绿表，且 _version/created_at 保持一致
    $db = $script:chDb
    $insertVersion = Next-ChVersion
    $ts = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ss.fff')
    $maxId = [int64](Invoke-Ch -Sql "SELECT max(id) FROM $db.orders_blue")

    $insertSql = "INSERT INTO {0} (id, customer_id, amount, status, created_at, currency, note, _version) SELECT $maxId + number + 1, (number % 500) + 1, toDecimal64(100 + (number % 900), 2), 'created', toDateTime64('$ts', 3, 'UTC') - toIntervalSecond(number), 'CNY', '', $insertVersion FROM numbers(1000)"
    Invoke-Ch -Sql ($insertSql -f "$db.orders_blue") | Out-Null
    Invoke-Ch -Sql ($insertSql -f "$db.orders_green") | Out-Null

    $updateVersion = Next-ChVersion
    $updateSql = "INSERT INTO {0} (id, customer_id, amount, status, created_at, currency, note, _version) SELECT id, customer_id, amount, 'paid', created_at, currency, note, $updateVersion FROM (SELECT id, customer_id, amount, created_at, currency, note FROM {0} FINAL ORDER BY id DESC LIMIT 500)"
    Invoke-Ch -Sql ($updateSql -f "$db.orders_blue") | Out-Null
    Invoke-Ch -Sql ($updateSql -f "$db.orders_green") | Out-Null

    Write-Host '[ch] 已双写 1000 新增 + 500 更新'
}

function Invoke-Traffic {
    if ($Engine -eq 'pg' -or $Engine -eq 'all') { Invoke-PgTraffic }
    if ($Engine -eq 'ch' -or $Engine -eq 'all') { Invoke-ChTraffic }
}

function Invoke-Check {
    Assert-Docker
    $dockerVersion = Invoke-Native -Exe 'docker' -Arguments @('info', '--format', '{{.ServerVersion}}') -FailMessage 'Docker 不可用'
    Write-ReportLine "[check] Docker engine $dockerVersion"

    try {
        $pgState = Invoke-Native -Exe 'docker' -Arguments @('inspect', '-f', '{{.State.Running}}', 'bg-postgres') -FailMessage 'PostgreSQL 容器检查失败'
        Write-ReportLine "[check] PostgreSQL 容器 bg-postgres running=$pgState"
        if ($pgState -eq 'true') {
            $pgVersion = Invoke-Pg -Sql 'SHOW server_version' -Tuples
            Write-ReportLine "[check] PostgreSQL $pgVersion / db=$($script:pgDb)"
        }
    }
    catch {
        Write-ReportLine '[check] PostgreSQL 容器尚未创建（执行 up 启动）'
    }

    Assert-ClickHouse
    $chVersion = Invoke-Ch -Sql 'SELECT version()'
    $chUser = Invoke-Ch -Sql 'SELECT currentUser()'
    $dbExists = Invoke-Ch -Sql "EXISTS DATABASE $($script:chDb)"
    Write-ReportLine "[check] ClickHouse $chVersion user=$chUser container=$($script:chContainer) db_exists=$dbExists"
    Write-ReportLine '[check] 预检通过'
}

function Invoke-Pipeline {
    Write-ReportLine '===== 蓝绿发布流水线开始 ====='
    Invoke-Migrate
    Show-Status

    Write-ReportLine '--- 阶段 1：分批回填 ---'
    Invoke-Backfill

    Write-ReportLine '--- 阶段 2：切换前门禁校验 ---'
    if (-not (Invoke-Verify)) { throw '回填后校验未通过，流水线中止' }

    if ($Target -eq 'green') {
        Write-ReportLine '--- 阶段 3：切换读入口到 green ---'
        $sw = [Diagnostics.Stopwatch]::StartNew()
        Invoke-Switch -SwitchTarget 'green'
        $sw.Stop()
        Write-ReportLine ("切换耗时 {0} ms（含门禁校验）" -f $sw.ElapsedMilliseconds)

        Write-ReportLine '--- 阶段 4：切换后校验 ---'
        if (-not (Invoke-Verify)) { throw '切换后校验未通过，流水线中止' }
    }
    else {
        Write-ReportLine '--- 目标为 blue，跳过切换 ---'
    }

    Show-Status
    Write-ReportLine '===== 流水线执行完成 ====='
}

function Invoke-Drill {
    Write-ReportLine '===== 蓝绿发布演练开始 ====='
    Invoke-Migrate

    Write-ReportLine '--- 阶段 1：基线流量 ---'
    Invoke-Traffic
    Show-Status

    Write-ReportLine '--- 阶段 2：分批回填 ---'
    Invoke-Backfill

    Write-ReportLine '--- 阶段 3：切换前门禁校验 ---'
    if (-not (Invoke-Verify)) { throw '切换前校验未通过，演练中止' }

    Write-ReportLine '--- 阶段 4：切换读入口到 green ---'
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Invoke-Switch -SwitchTarget 'green'
    $sw.Stop()
    Write-ReportLine ("切换耗时 {0} ms（含门禁校验）" -f $sw.ElapsedMilliseconds)

    Write-ReportLine '--- 阶段 5：切换后继续写入并校验 ---'
    Invoke-Traffic
    if (-not (Invoke-Verify)) { throw '切换后校验未通过，演练中止' }

    Write-ReportLine '--- 阶段 6：回滚到 blue（验证回滚不丢数据）---'
    $sw.Restart()
    Invoke-Switch -SwitchTarget 'blue'
    $sw.Stop()
    Write-ReportLine ("回滚耗时 {0} ms" -f $sw.ElapsedMilliseconds)
    Invoke-Traffic
    if (-not (Invoke-Verify)) { throw '回滚后校验未通过，演练中止' }

    Write-ReportLine '--- 阶段 7：再次切换到 green，保持最终状态 ---'
    Invoke-Switch -SwitchTarget 'green'
    Show-Status
    Write-ReportLine '===== 演练完成：切换、回滚、数据一致性均通过 ====='
}

Push-Location $script:repoRoot
$exitCode = 0
try {
    switch ($Command) {
        'check' { Invoke-Check }
        'up' { Start-Stack }
        'down' { Stop-Stack }
        'reset' { Reset-Stack }
        'migrate' { Invoke-Migrate }
        'backfill' { Invoke-Backfill }
        'verify' {
            if (-not (Invoke-Verify)) { throw '校验未通过' }
        }
        'switch' { Invoke-Switch -SwitchTarget $Target }
        'rollback' { Invoke-Switch -SwitchTarget 'blue' }
        'contract' { Invoke-Contract }
        'status' { Show-Status }
        'pipeline' { Invoke-Pipeline }
        'drill' { Invoke-Drill }
    }
}
catch {
    Write-Host "执行失败：$($_.Exception.Message)" -ForegroundColor Red
    $exitCode = 1
}
finally {
    Save-Report
    [Console]::OutputEncoding = $script:prevOutEncoding
    Pop-Location
}
exit $exitCode
