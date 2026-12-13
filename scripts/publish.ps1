#Requires -Version 5.1
<#
.SYNOPSIS
    发布助手：把本仓库推到 GitHub（需要先 gh auth login）

.DESCRIPTION
    1. 校验 gh 已登录
    2. 用登录账号替换 README / docs 里的 <YOURNAME> 占位符
    3. 提交改动
    4. 创建远端仓库并推送

.PARAMETER RepoName
    远端仓库名，默认 gembridge-windows-kit。

.PARAMETER Private
    建私有仓库（默认公开）。

.PARAMETER Yes
    必须显式传入才会真的创建远端仓库并推送。

.EXAMPLE
    gh auth login
    .\scripts\publish.ps1 -Yes

.NOTES
    兼容 Windows PowerShell 5.1。
#>
[CmdletBinding()]
param(
    [string]$RepoName = 'gembridge-windows-kit',
    [string]$Description = 'One-click, reboot-proof Windows installer for the GemBridge MCP gateway (isolated venv + Tailscale Funnel + task-scheduler autostart)',
    [switch]$Private,
    [switch]$Yes
)

# 同 install.ps1：PS 5.1 下原生命令写 stderr 会在 Stop 模式变成终止性错误
$ErrorActionPreference = 'Continue'
$Root = Split-Path -Parent $PSScriptRoot
Push-Location $Root

function Write-Ok([string]$t)   { Write-Host "   [OK]   $t" -ForegroundColor Green }
function Write-Note([string]$t) { Write-Host "   [..]   $t" -ForegroundColor Gray }
function Write-Fail([string]$t) { Write-Host "   [FAIL] $t" -ForegroundColor Red }

try {
    Write-Host ''
    Write-Host '  GemBridge Windows Kit - publish' -ForegroundColor White
    Write-Host '  ------------------------------------------------------------' -ForegroundColor DarkGray

    # 1. 环境
    $ghPath = $null
    $ghCmd = Get-Command gh -ErrorAction SilentlyContinue
    if ($null -ne $ghCmd) {
        $ghPath = $ghCmd.Source
    } else {
        # 刚装完的会话 PATH 可能还没刷新，直接探测常见安装位置
        foreach ($cand in @(
            (Join-Path $env:ProgramFiles 'GitHub CLI\gh.exe'),
            (Join-Path ${env:ProgramFiles(x86)} 'GitHub CLI\gh.exe'),
            (Join-Path $env:LOCALAPPDATA 'GitHubCLI\gh.exe')
        )) {
            if ($cand -and (Test-Path -LiteralPath $cand)) { $ghPath = $cand; break }
        }
    }
    if ($null -eq $ghPath) {
        Write-Fail '未安装 GitHub CLI。先执行: winget install --id GitHub.cli -e'
        exit 2
    }
    Write-Note "gh: $ghPath"

    & $ghPath auth status *>$null
    if ($LASTEXITCODE -ne 0) {
        Write-Fail 'gh 未登录。先执行: gh auth login'
        exit 2
    }
    $login = (& $ghPath api user -q .login 2>$null).Trim()
    Write-Ok "GitHub 账号: $login"

    if (-not (Test-Path -LiteralPath (Join-Path $Root '.git'))) {
        Write-Fail "当前目录不是 git 仓库: $Root"
        exit 2
    }

    # 2. 替换占位符
    $targets = @('README.md') + @(Get-ChildItem -Path (Join-Path $Root 'docs') -Filter *.md | ForEach-Object { "docs\$($_.Name)" })
    $touched = 0
    foreach ($rel in $targets) {
        $full = Join-Path $Root $rel
        if (-not (Test-Path -LiteralPath $full)) { continue }
        $raw = Get-Content -LiteralPath $full -Raw -Encoding UTF8
        if ($raw -match '<YOURNAME>') {
            $new = $raw -replace '<YOURNAME>', $login
            [System.IO.File]::WriteAllText($full, $new, (New-Object System.Text.UTF8Encoding($false)))
            Write-Ok "已替换占位符: $rel"
            $touched++
        }
    }
    if ($touched -eq 0) { Write-Note '没有残留占位符' }

    # 3. 提交
    & git add -A
    $status = (& git status --porcelain) -join "`n"
    if ($status.Trim().Length -gt 0) {
        & git -c core.safecrlf=false commit -q -m 'docs: fill in repository owner placeholder'
        Write-Ok '已提交改动'
    } else {
        Write-Note '工作区干净，无需提交'
    }

    # 4. 远端
    $remotes = (& git remote) -join "`n"
    if ($remotes -match 'origin') {
        Write-Note '已存在 origin，跳过创建'
        if ($Yes) {
            & git push -u origin main
            Write-Ok '已推送'
        } else {
            Write-Note '（预演）将执行: git push -u origin main'
        }
    } else {
        $vis = '--public'
        if ($Private) { $vis = '--private' }
        $cmdLine = "gh repo create $RepoName $vis --source=. --push --description `"$Description`""
        if ($Yes) {
            Invoke-Expression $cmdLine
            if ($LASTEXITCODE -ne 0) { Write-Fail 'gh repo create 失败'; exit 3 }
            Write-Ok '远端仓库已创建并推送'
        } else {
            Write-Note "（预演）将执行: $cmdLine"
        }
    }

    Write-Host ''
    if ($Yes) {
        Write-Host "  仓库地址: https://github.com/$login/$RepoName" -ForegroundColor Green
        Write-Host '  下一步: 到仓库设置里补 Topics，并在 Releases 打 v1.0.0（正文见 docs/PUBLISH.md）' -ForegroundColor DarkGray
    } else {
        Write-Host '  预演结束。确认无误后加 -Yes 执行。' -ForegroundColor Yellow
    }
    Write-Host ''
}
finally {
    Pop-Location
}
