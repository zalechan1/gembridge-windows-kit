#Requires -Version 5.1
<#
.SYNOPSIS
    GemBridge Windows Kit - 日常管理控制台

.DESCRIPTION
    对已安装的 GemBridge 网关做运维：查看状态、启停、配对、体检、看地址、装/卸服务。
    不带参数运行进入交互菜单。

.PARAMETER Action
    menu | status | start | stop | restart | pair | ui | doctor | urls |
    service-install | service-remove | funnel | logs | uninstall

.EXAMPLE
    .\manage.ps1
    .\manage.ps1 -Action status

.NOTES
    兼容 Windows PowerShell 5.1。
#>
[CmdletBinding()]
param(
    [ValidateSet('menu','status','start','stop','restart','pair','ui','doctor',
                 'urls','service-install','service-remove','funnel','logs','uninstall')]
    [string]$Action = 'menu',
    [int]$Port = 8787
)

$ErrorActionPreference = 'Continue'

$script:VenvDir = Join-Path $env:USERPROFILE '.gembridge\venv'
$script:VenvPy  = Join-Path $script:VenvDir 'Scripts\python.exe'
$script:GbExe   = Join-Path $script:VenvDir 'Scripts\gembridge.exe'
$script:TsExe   = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
$script:GwEnv   = Join-Path $env:USERPROFILE '.local-agent-gateway\gateway.env'
$script:Timeout = 120

function Test-Kit {
    if (-not (Test-Path -LiteralPath $script:GbExe)) {
        Write-Host "  [FAIL] 未找到 $script:GbExe" -ForegroundColor Red
        Write-Host '         请先运行 install.ps1 完成安装。'
        exit 2
    }
}

function Invoke-Gb {
    param([string[]]$Arguments)
    & $script:GbExe @Arguments
}

function Get-GatewayToken {
    if (-not (Test-Path -LiteralPath $script:GwEnv)) { return $null }
    $l = Select-String -LiteralPath $script:GwEnv -Pattern '^TASK_GATEWAY_TOKEN=' | Select-Object -First 1
    if ($null -eq $l) { return $null }
    return ($l.Line -split '=', 2)[1].Trim()
}

function Show-Urls {
    $pub = $null
    $ws  = $null
    if (Test-Path -LiteralPath $script:GwEnv) {
        $pl = Select-String -LiteralPath $script:GwEnv -Pattern '^TASK_GATEWAY_PUBLIC_URL=' | Select-Object -First 1
        if ($null -ne $pl) { $pub = ($pl.Line -split '=', 2)[1].Trim() }
        $wl = Select-String -LiteralPath $script:GwEnv -Pattern '^TASK_GATEWAY_WORKSPACE_ROOT=' | Select-Object -First 1
        if ($null -ne $wl) { $ws = ($wl.Line -split '=', 2)[1].Trim() }
    }
    Write-Host ''
    Write-Host '  ------------------------------------------------------------' -ForegroundColor DarkGray
    if ($pub) {
        Write-Host "  MCP Endpoint  : $pub/mcp" -ForegroundColor Green
    } else {
        Write-Host '  MCP Endpoint  : 未固定（未启用 Funnel，地址会在重启后变化）' -ForegroundColor Yellow
    }
    Write-Host "  Local Console : http://127.0.0.1:$Port/ui"
    if ($ws) { Write-Host "  Workspace     : $ws" }
    Write-Host '  ------------------------------------------------------------' -ForegroundColor DarkGray
    if (Test-Path -LiteralPath $script:TsExe) {
        Write-Host '  Funnel:'
        (& $script:TsExe funnel status 2>&1) | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkGray }
    }
    Write-Host ''
}

function Invoke-Doctor {
    Write-Host ''
    Write-Host '== 环境体检 (--live)' -ForegroundColor Cyan
    Invoke-Gb @('doctor', '--live')
}

function Invoke-Pair {
    Write-Host ''
    Write-Host '== 生成一次性配对码（2 分钟有效）' -ForegroundColor Cyan
    Invoke-Gb @('pair')
    Write-Host ''
    Write-Host '  把配对码填进 Gemini 连接时弹出的本地授权页。' -ForegroundColor DarkGray
}

function Invoke-Status {
    Write-Host ''
    Write-Host '== 运行状态' -ForegroundColor Cyan
    Invoke-Gb @('status')
    Show-Urls
}

function Invoke-Service-Status {
    Write-Host ''
    Write-Host '== 计划任务状态' -ForegroundColor Cyan
    $t = Get-ScheduledTask -TaskName 'LAGK-Task-Gateway' -ErrorAction SilentlyContinue
    if ($null -eq $t) {
        Write-Host '  未注册（仅前台运行模式）' -ForegroundColor Yellow
    } else {
        $i = Get-ScheduledTaskInfo -TaskName 'LAGK-Task-Gateway'
        Write-Host "  Name        : $($t.TaskName)"
        Write-Host "  State       : $($t.State)"
        Write-Host "  Trigger     : $($t.Triggers[0].CimClass.CimClassName)"
        Write-Host "  ExecLimit   : $($t.Settings.ExecutionTimeLimit)  (PT0S = 不超时)"
        Write-Host "  Restart     : $($t.Settings.RestartCount) 次 / $($t.Settings.RestartInterval)"
        Write-Host "  LastRun     : $($i.LastRunTime)"
        Write-Host "  LastResult  : $($i.LastTaskResult)  (267009=运行中, 0=正常结束)"
    }
    Write-Host ''
}

function Invoke-Dispatch([string]$Name) {
    switch ($Name) {
        'status'  { Invoke-Status }
        'start'   { Invoke-Gb @('restart'); Invoke-Status }
        'stop'    { Invoke-Gb @('stop') }
        'restart' { Invoke-Gb @('restart'); Invoke-Status }
        'pair'    { Invoke-Pair }
        'ui'      { Invoke-Gb @('ui') }
        'doctor'  { Invoke-Doctor }
        'urls'    { Show-Urls }
        'funnel'  {
            Write-Host ''
            Write-Host '== Funnel 状态' -ForegroundColor Cyan
            if (Test-Path -LiteralPath $script:TsExe) {
                & $script:TsExe funnel status 2>&1 | ForEach-Object { Write-Host "  $_" }
            } else {
                Write-Host '  未安装 Tailscale' -ForegroundColor Yellow
            }
            Write-Host ''
        }
        'logs'    {
            $log = Join-Path $env:USERPROFILE '.local-agent-gateway\logs\task_gateway.log'
            if (Test-Path -LiteralPath $log) {
                Get-Content -LiteralPath $log -Tail 40
            } else {
                Write-Host '  暂无日志文件' -ForegroundColor Yellow
            }
        }
        'service-install' {
            Invoke-Gb @('service', 'install')
            Invoke-Gb @('restart')
            Invoke-Service-Status
        }
        'service-remove'  { Invoke-Gb @('service', 'uninstall'); Invoke-Service-Status }
        'uninstall' {
            $u = Join-Path $PSScriptRoot 'uninstall.ps1'
            if (Test-Path -LiteralPath $u) {
                & $u
            } else {
                Write-Host '  未找到 uninstall.ps1' -ForegroundColor Red
            }
        }
        default { Show-Menu }
    }
}

function Show-Menu {
    while ($true) {
        Clear-Host
        Write-Host '  ============================================================' -ForegroundColor DarkGray
        Write-Host '   GemBridge Windows Kit - 管理控制台'
        Write-Host '  ============================================================' -ForegroundColor DarkGray
        $running = $false
        try {
            $r = Invoke-WebRequest -Uri "http://127.0.0.1:$Port/health" -UseBasicParsing -TimeoutSec 3
            if ($r.StatusCode -eq 200) { $running = $true }
        } catch { }
        if ($running) {
            Write-Host '   状态: 运行中' -ForegroundColor Green
        } else {
            Write-Host '   状态: 未运行' -ForegroundColor Red
        }
        Write-Host ''
        Write-Host '   [1] 查看状态 / 地址'
        Write-Host '   [2] 生成 2 分钟配对码'
        Write-Host '   [3] 打开本地控制台 /ui'
        Write-Host '   [4] 环境体检 (doctor --live)'
        Write-Host '   [5] 重启网关'
        Write-Host '   [6] 停止网关'
        Write-Host '   [7] 查看开机自启任务'
        Write-Host '   [8] Funnel 状态'
        Write-Host '   [9] 查看日志'
        Write-Host '   [U] 卸载'
        Write-Host '   [0] 退出'
        Write-Host ''
        $c = Read-Host ' 请输入数字后回车 [默认 1]'
        if ([string]::IsNullOrWhiteSpace($c)) { $c = '1' }
        switch ($c.Trim().ToUpper()) {
            '1' { Invoke-Status; Invoke-Service-Status; Read-Host '回车返回' }
            '2' { Invoke-Pair; Read-Host '回车返回' }
            '3' { Invoke-Gb @('ui') }
            '4' { Invoke-Doctor; Read-Host '回车返回' }
            '5' { Invoke-Gb @('restart'); Invoke-Status; Read-Host '回车返回' }
            '6' { Invoke-Gb @('stop'); Read-Host '回车返回' }
            '7' { Invoke-Service-Status; Read-Host '回车返回' }
            '8' { Invoke-Dispatch 'funnel'; Read-Host '回车返回' }
            '9' { Invoke-Dispatch 'logs'; Read-Host '回车返回' }
            'U' { Invoke-Dispatch 'uninstall' }
            '0' { return }
            default { }
        }
    }
}

Test-Kit
Invoke-Dispatch $Action
