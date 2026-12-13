#Requires -Version 5.1
<#
.SYNOPSIS
    GemBridge Windows Kit - 卸载器

.DESCRIPTION
    清理顺序：停网关 -> 注销自启任务 -> 关 Funnel(可选) -> 摘 PATH -> 删隔离环境。
    默认只删套件自建的隔离环境（venv + bin），保留 ~/.local-agent-gateway 里的配置与会话数据；
    加 -PurgeConfig 才会连配置一起删。

.PARAMETER Yes
    必须显式传入，否则只做预演（防误触）。

.PARAMETER PurgeConfig
    同时删除 %USERPROFILE%\.local-agent-gateway（配置、token、历史会话）。

.PARAMETER KeepFunnel
    不关闭 Tailscale Funnel。

.EXAMPLE
    .\uninstall.ps1              # 预演，列出会删什么
    .\uninstall.ps1 -Yes         # 真删隔离环境，保留配置
    .\uninstall.ps1 -Yes -PurgeConfig

.NOTES
    兼容 Windows PowerShell 5.1。
#>
[CmdletBinding()]
param(
    [switch]$Yes,
    [switch]$PurgeConfig,
    [switch]$KeepFunnel
)

$ErrorActionPreference = 'Continue'

$script:KitHome  = Join-Path $env:USERPROFILE '.gembridge'
$script:VenvDir  = Join-Path $script:KitHome 'venv'
$script:BinDir   = Join-Path $script:KitHome 'bin'
$script:GbExe    = Join-Path $script:VenvDir 'Scripts\gembridge.exe'
$script:TsExe    = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
$script:ConfigDir = Join-Path $env:USERPROFILE '.local-agent-gateway'

function Write-Item([string]$Text, [string]$Kind) {
    if ($Kind -eq 'keep') {
        Write-Host "   [KEEP] $Text" -ForegroundColor DarkGray
    } elseif ($Kind -eq 'skip') {
        Write-Host "   [SKIP] $Text" -ForegroundColor DarkGray
    } else {
        Write-Host "   [DEL ] $Text" -ForegroundColor Yellow
    }
}

Write-Host ''
Write-Host '  GemBridge Windows Kit - uninstall' -ForegroundColor White
Write-Host '  ------------------------------------------------------------' -ForegroundColor DarkGray
if (-not $Yes) {
    Write-Host '  预演模式（未做任何改动）。确认无误后加 -Yes 执行。' -ForegroundColor Yellow
}

# 1. 停网关
Write-Host ''
Write-Host '== 1/6 停止网关' -ForegroundColor Cyan
if (Test-Path -LiteralPath $script:GbExe) {
    if ($Yes) { & $script:GbExe stop 1>$null 2>$null }
    Write-Item 'gembridge stop' 'ok'
} else {
    Write-Item 'gembridge 未安装，跳过' 'skip'
}

# 2. 注销计划任务
Write-Host ''
Write-Host '== 2/6 注销开机自启任务' -ForegroundColor Cyan
$t = Get-ScheduledTask -TaskName 'LAGK-Task-Gateway' -ErrorAction SilentlyContinue
if ($null -ne $t) {
    if ($Yes) { & $script:GbExe service uninstall 1>$null 2>$null }
    Write-Item 'LAGK-Task-Gateway' 'ok'
} else {
    Write-Item 'LAGK-Task-Gateway 不存在' 'skip'
}

# 3. 关 Funnel
Write-Host ''
Write-Host '== 3/6 关闭 Funnel' -ForegroundColor Cyan
if ($KeepFunnel) {
    Write-Item 'Funnel（按参数保留）' 'keep'
} elseif (Test-Path -LiteralPath $script:TsExe) {
    if ($Yes) { & $script:TsExe funnel --https=443 off 1>$null 2>$null }
    Write-Item 'tailscale funnel --https=443 off' 'ok'
} else {
    Write-Item '未安装 Tailscale' 'skip'
}
Write-Host '   Tailscale 本身不会卸载（可能还有其它用途）。' -ForegroundColor DarkGray

# 4. 摘 PATH
Write-Host ''
Write-Host '== 4/6 清理用户 PATH' -ForegroundColor Cyan
$raw = [Environment]::GetEnvironmentVariable('Path', 'User')
if (-not [string]::IsNullOrWhiteSpace($raw)) {
    $items = @($raw -split ';' | Where-Object { $_ -ne '' })
    $strip = @()
    foreach ($dir in @((Join-Path $script:VenvDir 'Scripts'), $script:BinDir)) {
        $norm = $dir.TrimEnd('\')
        $matched = $items | Where-Object { $_.TrimEnd('\') -ieq $norm }
        if ($matched) { $strip += $dir; Write-Item $dir 'ok' } else { Write-Item "$dir（不在 PATH）" 'skip' }
    }
    if ($strip.Count -gt 0) {
        $keep = @()
        foreach ($i in $items) {
            $hit = $false
            foreach ($s in $strip) { if ($i.TrimEnd('\') -ieq $s.TrimEnd('\')) { $hit = $true } }
            if (-not $hit) { $keep += $i }
        }
        if ($Yes) { [Environment]::SetEnvironmentVariable('Path', ($keep -join ';'), 'User') }
    }
} else {
    Write-Item '用户 PATH 为空' 'skip'
}

# 5. 删隔离环境
Write-Host ''
Write-Host '== 5/6 删除隔离环境' -ForegroundColor Cyan
foreach ($dir in @($script:VenvDir, $script:BinDir)) {
    if (Test-Path -LiteralPath $dir) {
        $size = 0
        try { $size = (Get-ChildItem -LiteralPath $dir -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum } catch { }
        if ($null -eq $size) { $size = 0 }
        Write-Item ("{0}  ({1:N1} MB)" -f $dir, ($size / 1MB)) 'ok'
        if ($Yes) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    } else {
        Write-Item "$dir 不存在" 'skip'
    }
}

# 6. 配置目录（可选）
Write-Host ''
Write-Host '== 6/6 配置与会话数据' -ForegroundColor Cyan
if (Test-Path -LiteralPath $script:ConfigDir) {
    if ($PurgeConfig) {
        Write-Item "$script:ConfigDir（含 token 与 sessions.db）" 'ok'
        if ($Yes) { Remove-Item -LiteralPath $script:ConfigDir -Recurse -Force -ErrorAction SilentlyContinue }
    } else {
        Write-Item "$script:ConfigDir（保留，加 -PurgeConfig 才删）" 'keep'
    }
} else {
    Write-Item '无配置目录' 'skip'
}

Write-Host ''
if (-not $Yes) {
    Write-Host '  预演结束。真正执行请再次运行并加 -Yes。' -ForegroundColor Yellow
} else {
    Write-Host '  卸载完成。' -ForegroundColor Green
    Write-Host '  注意：新开的终端才会读到更新后的 PATH。' -ForegroundColor DarkGray
}
Write-Host ''
