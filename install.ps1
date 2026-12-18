#Requires -Version 5.1
<#
.SYNOPSIS
    GemBridge Windows Kit - 一键安装器（幂等，可重复执行）

.DESCRIPTION
    把 GemBridge（PyPI 包 gembridge）在 Windows 上装成一个「装得干净、开机自起、
    固定域名、断了能自愈」的常驻 MCP 网关。

    它只做编排，不复制上游代码。安装动作全落在用户目录，不需要管理员权限
    （只有 Tailscale 的 MSI 安装会请求一次提权）。

.PARAMETER Workspace
    暴露给 MCP 的工作目录，默认桌面。

.PARAMETER KitHome
    套件自有的隔离目录（venv + cloudflared），默认 %USERPROFILE%\.gembridge。

.PARAMETER Port
    网关本地端口，默认 8787。

.PARAMETER SecurityProfile
    权限档位：power（默认，读写+终端）、standard（白名单工具，无自由终端）、read-only（只读审计）。

.PARAMETER ExtraRoots
    额外挂载目录（透传给 --extra-roots），如 'docs:ro=D:\docs;libs=D:\libs'。

.PARAMETER PublicUrl
    自定义公网 HTTPS 地址（如自有反代或 Cloudflare Named Tunnel：https://mcp.example.com）。
    指定后将自动跳过 Tailscale Funnel。

.PARAMETER TunnelProtocol
    cloudflared 隧道传输协议：http2（默认，适合国内/亚洲网络）、quic、auto。

.PARAMETER PinVersion
    锁定安装指定版本的 gembridge（如 0.12.4），留空则安装最新版。

.PARAMETER SkipTailscale
    跳过 Tailscale / Funnel 步骤，只用 cloudflared 临时隧道（域名每次重启会变）。

.PARAMETER SkipService
    不注册开机自启计划任务，仅前台启动。

.PARAMETER NoOpen
    结束后不自动打开本地控制台。

.PARAMETER DryRun
    只打印将要执行的动作，不做任何改动。

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\install.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\install.ps1 -Workspace D:\code -SecurityProfile standard -DryRun

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\install.ps1 -Workspace D:\code -ExtraRoots "docs:ro=D:\docs" -PublicUrl https://mcp.example.com

.NOTES
    兼容 Windows PowerShell 5.1（不使用三元运算符 / ?? / ?.）。
#>
[CmdletBinding()]
param(
    [string]$Workspace = (Join-Path $env:USERPROFILE 'Desktop'),
    [string]$KitHome   = (Join-Path $env:USERPROFILE '.gembridge'),
    [int]$Port         = 8787,
    [ValidateSet('power', 'standard', 'read-only')]
    [string]$SecurityProfile = 'power',
    [string]$ExtraRoots      = '',
    [string]$PublicUrl       = '',
    [ValidateSet('http2', 'quic', 'auto')]
    [string]$TunnelProtocol  = 'http2',
    [string]$PinVersion      = '',
    [switch]$SkipTailscale,
    [switch]$SkipService,
    [switch]$NoOpen,
    [switch]$DryRun
)

# 注意：这里不能用 'Stop'。Windows PowerShell 5.1 下，原生命令（python/pip/gembridge/
# tailscale）只要往 stderr 写东西，在 ErrorActionPreference=Stop 时会被包装成
# NativeCommandError 并直接终止脚本——`2>$null` 也拦不住。pip 的普通 warning
# 就足以让安装中途崩掉。所以统一用 'Continue'，靠显式检查 $LASTEXITCODE 判断成败。
$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

$script:VenvDir   = Join-Path $KitHome 'venv'
$script:VenvPy    = Join-Path $script:VenvDir 'Scripts\python.exe'
$script:BinDir    = Join-Path $KitHome 'bin'
$script:GbExe     = Join-Path $script:VenvDir 'Scripts\gembridge.exe'
$script:GwEnv     = Join-Path $env:USERPROFILE '.local-agent-gateway\gateway.env'
$script:TsExe     = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
$script:ResolvedPublicUrl = ''
if (-not [string]::IsNullOrWhiteSpace($PublicUrl)) {
    $script:ResolvedPublicUrl = $PublicUrl.Trim().TrimEnd('/')
}

function Write-Step([string]$Text) {
    Write-Host ''
    Write-Host "== $Text" -ForegroundColor Cyan
}
function Write-Ok([string]$Text)   { Write-Host "   [OK]   $Text" -ForegroundColor Green }
function Write-Note([string]$Text) { Write-Host "   [..]   $Text" -ForegroundColor Gray }
function Write-Warn2([string]$Text){ Write-Host "   [WARN] $Text" -ForegroundColor Yellow }
function Write-Fail([string]$Text) { Write-Host "   [FAIL] $Text" -ForegroundColor Red }

function Invoke-Dry {
    param([string]$Description, [scriptblock]$Action)
    if ($DryRun) {
        Write-Host "   [DRY]  $Description" -ForegroundColor DarkGray
        return $null
    }
    & $Action
}

function Get-UserPathList {
    $raw = [Environment]::GetEnvironmentVariable('Path', 'User')
    if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
    return @($raw -split ';' | Where-Object { $_ -ne '' })
}

function Add-UserPath([string]$Dir) {
    if (-not (Test-Path -LiteralPath $Dir)) { return $false }
    $list = Get-UserPathList
    $norm = $Dir.TrimEnd('\')
    foreach ($item in $list) {
        if ($item.TrimEnd('\') -ieq $norm) { return $false }
    }
    $new = (@($list) + $Dir) -join ';'
    if ($DryRun) {
        Write-Host "   [DRY]  追加用户 PATH: $Dir" -ForegroundColor DarkGray
        return $true
    }
    [Environment]::SetEnvironmentVariable('Path', $new, 'User')
    return $true
}

function Resolve-PythonExe {
    # 返回一个真实可执行的 interpreter 全路径，找不到返回 $null
    $candidates = New-Object System.Collections.ArrayList

    if (Test-Path -LiteralPath $script:VenvPy) {
        [void]$candidates.Add($script:VenvPy)
    }
    $cmdPython = Get-Command python -ErrorAction SilentlyContinue
    if ($null -ne $cmdPython) { [void]$candidates.Add($cmdPython.Source) }
    $cmdPy = Get-Command py -ErrorAction SilentlyContinue
    if ($null -ne $cmdPy) {
        try {
            $p = & $cmdPy.Source -3 -c "import sys;print(sys.executable)" 2>$null
            if ($LASTEXITCODE -eq 0 -and $p) { [void]$candidates.Add($p.Trim()) }
        } catch { }
    }
    $localSearchRoots = @(
        (Join-Path $env:LOCALAPPDATA 'Python'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Python')
    )
    foreach ($root in $localSearchRoots) {
        if (Test-Path -LiteralPath $root) {
            Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
                Sort-Object Name -Descending | ForEach-Object {
                    $exe = Join-Path $_.FullName 'python.exe'
                    if (Test-Path -LiteralPath $exe) { [void]$candidates.Add($exe) }
                }
        }
    }

    foreach ($cand in $candidates) {
        if (-not (Test-Path -LiteralPath $cand)) { continue }
        try {
            $ver = & $cand -c "import sys;print('%d.%d' % sys.version_info[:2])" 2>$null
            if ($LASTEXITCODE -ne 0) { continue }
            $best = [version]$ver.Trim()
            if ($best -ge [version]'3.11') {
                Write-Note "Python 候选: $cand (v$best)"
                return $cand
            }
        } catch { }
    }
    return $null
}

function Get-GatewayToken {
    if (-not (Test-Path -LiteralPath $script:GwEnv)) { return $null }
    $line = Select-String -LiteralPath $script:GwEnv -Pattern '^TASK_GATEWAY_TOKEN=' -ErrorAction SilentlyContinue |
            Select-Object -First 1
    if ($null -eq $line) { return $null }
    return ($line.Line -split '=', 2)[1].Trim()
}

function Wait-HttpOk([string]$Url, [int]$TimeoutSec = 60) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        try {
            $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 5
            if ($r.StatusCode -eq 200) { return $true }
        } catch { }
        Start-Sleep -Milliseconds 800
    }
    return $false
}

# ---------------------------------------------------------------------------
Write-Host ''
Write-Host '  GemBridge Windows Kit - installer (for GemBridge 0.12.x)' -ForegroundColor White
Write-Host '  ------------------------------------------------------------' -ForegroundColor DarkGray
Write-Note "Workspace : $Workspace"
Write-Note "Kit home  : $KitHome"
Write-Note "Port      : $Port"
Write-Note "Profile   : $SecurityProfile"
if ($ExtraRoots) { Write-Note "Mounts    : $ExtraRoots" }
if ($PublicUrl)  { Write-Note "PublicUrl : $PublicUrl" }
if ($PinVersion) { Write-Note "Version   : $PinVersion (pinned)" }
if ($DryRun) { Write-Host '   [DRY]  DryRun 模式：不会修改系统' -ForegroundColor DarkGray }

# --- 0. 前置检查 -----------------------------------------------------------
Write-Step '0/8 前置检查'

if (-not (Test-Path -LiteralPath $Workspace)) {
    Write-Fail "工作目录不存在: $Workspace"
    exit 2
}
Write-Ok "工作目录可访问: $Workspace"

$os = Get-CimInstance Win32_OperatingSystem
Write-Ok ("系统: {0} (build {1})" -f $os.Caption, $os.BuildNumber)

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if ($isAdmin) { Write-Note '当前以管理员身份运行（安装本身不需要）' }
else          { Write-Ok '当前为普通用户（符合预期，全程无需管理员）' }

# --- 1. Python -------------------------------------------------------------
Write-Step '1/8 解析 Python 3.11+'

$pyExe = Resolve-PythonExe
if ($null -eq $pyExe -and -not $DryRun) {
    Write-Warn2 '未找到 Python 3.11+，尝试通过 winget 安装 Python 3.12'
    try {
        winget install --id Python.Python.3.12 -e --source winget `
            --accept-source-agreements --accept-package-agreements --silent | Out-Null
    } catch {
        Write-Fail 'winget 安装失败'
    }
    $pyExe = Resolve-PythonExe
}
if ($null -eq $pyExe) {
    if ($DryRun) {
        Write-Note '[DRY] 将会安装 Python 3.12 并创建隔离环境'
        $pyExe = 'python'
    } else {
        Write-Fail '仍无可用 Python。请手动安装 https://www.python.org/downloads/ 后重跑（勾选 Add to PATH）'
        exit 3
    }
} else {
    Write-Ok "使用解释器: $pyExe"
}

# --- 2. 隔离虚拟环境 -------------------------------------------------------
Write-Step '2/8 准备隔离虚拟环境（避免污染全局依赖）'

if (Test-Path -LiteralPath $script:VenvPy) {
    Write-Ok "已存在: $script:VenvPy"
} else {
    Invoke-Dry "创建 venv: $script:VenvDir" {
        New-Item -ItemType Directory -Path $KitHome -Force | Out-Null
        & $pyExe -m venv $script:VenvDir
        if ($LASTEXITCODE -ne 0) {
            Write-Fail 'venv 创建失败（疑似杀软拦截或权限问题）'
            exit 3
        }
    } | Out-Null
    if (-not $DryRun) { Write-Ok "已创建: $script:VenvDir" }
}
Write-Note '为什么隔离：gembridge 依赖 starlette<1.0，与全局 fastapi(>=1.6) 互斥；且其顶层模块名 gateway 极易与其它项目撞名。'

# --- 3. 安装 gembridge[office] --------------------------------------------
Write-Step '3/8 安装 / 升级 gembridge[office]'

$pkgSpec = 'gembridge[office]'
if (-not [string]::IsNullOrWhiteSpace($PinVersion)) {
    $pkgSpec = "gembridge[office]==$($PinVersion.Trim())"
}

Invoke-Dry "pip install -U `"$pkgSpec`"" {
    & $script:VenvPy -m pip install --disable-pip-version-check -q -U $pkgSpec
    if ($LASTEXITCODE -ne 0) {
        Write-Fail 'pip 安装失败（检查网络 / 代理，或先 pip config set global.index-url 换源）'
        exit 4
    }
} | Out-Null

if (-not $DryRun) {
    if (-not (Test-Path -LiteralPath $script:GbExe)) {
        Write-Fail "未找到 $script:GbExe，安装似乎未成功"
        exit 4
    }
    $gbVer = & $script:GbExe --version 2>$null
    Write-Ok "gembridge: $gbVer"
} else {
    Write-Note '[DRY] 跳过版本校验'
}

# --- 4. PATH ---------------------------------------------------------------
Write-Step '4/8 写入用户 PATH（追加，不前置）'

$added1 = Add-UserPath (Join-Path $script:VenvDir 'Scripts')
$added2 = Add-UserPath $script:BinDir
if ($added1) { Write-Ok "已追加: $(Join-Path $script:VenvDir 'Scripts')" } else { Write-Ok 'venv\Scripts 已在 PATH 中' }
if ($added2) { Write-Ok "已追加: $script:BinDir" }            else { Write-Ok 'bin 已在 PATH 中或暂不存在' }
Write-Note '追加而非前置：保证 python 仍指向你原来的解释器，只有 gembridge 被解析到隔离环境。'

# --- 5. cloudflared -------------------------------------------------------
Write-Step '5/8 准备 cloudflared（临时隧道备用）'

New-Item -ItemType Directory -Path $script:BinDir -Force | Out-Null
$cfExe = Join-Path $script:BinDir 'cloudflared.exe'
if (Test-Path -LiteralPath $cfExe) {
    $cfSize = (Get-Item -LiteralPath $cfExe).Length
    Write-Ok ("已存在 cloudflared.exe ({0:N1} MB)" -f ($cfSize / 1MB))
} else {
    $url = 'https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe'
    Invoke-Dry "下载 $url" {
        Invoke-WebRequest -Uri $url -OutFile $cfExe -UseBasicParsing -TimeoutSec 300
        if ((Get-Item -LiteralPath $cfExe).Length -lt 10MB) {
            Remove-Item -LiteralPath $cfExe -Force -ErrorAction SilentlyContinue
            Write-Fail 'cloudflared 下载不完整，已删除残留文件，请重跑'
            exit 6
        }
    } | Out-Null
    if (-not $DryRun) { Write-Ok 'cloudflared 下载完成' }
}
Write-Note '不用 winget 装 cloudflared：它需要提权，且常因源问题失败；独立 exe 更稳。'

# --- 6. 首次初始化 + 后台服务 ----------------------------------------------
Write-Step '6/8 初始化网关并注册开机自启'

if (Test-Path -LiteralPath $script:GwEnv) {
    Write-Ok "已有配置: $script:GwEnv"
}

# 注意：gembridge up 是"前台阻塞"进程，直接同步调用会让安装器永远挂住。
# 正确做法：后台拉起（加 --no-open 避免 0.12.x 自动弹多余浏览器）-> 轮询 /health -> 停掉 -> 改由计划任务托管。
$upArgs = New-Object System.Collections.ArrayList
[void]$upArgs.Add('up')
[void]$upArgs.Add('--workspace'); [void]$upArgs.Add($Workspace)
[void]$upArgs.Add('--port');      [void]$upArgs.Add("$Port")
[void]$upArgs.Add('--no-open')
if ($SecurityProfile -eq 'standard') {
    [void]$upArgs.Add('--standard')
} elseif ($SecurityProfile -eq 'read-only') {
    [void]$upArgs.Add('--read-only')
} else {
    [void]$upArgs.Add('--allow-shell')
}
if (-not [string]::IsNullOrWhiteSpace($ExtraRoots)) {
    [void]$upArgs.Add('--extra-roots'); [void]$upArgs.Add($ExtraRoots)
}
if (-not [string]::IsNullOrWhiteSpace($script:ResolvedPublicUrl)) {
    [void]$upArgs.Add('--public-url'); [void]$upArgs.Add($script:ResolvedPublicUrl)
} else {
    [void]$upArgs.Add('--tunnel');          [void]$upArgs.Add('none')
    [void]$upArgs.Add('--tunnel-protocol'); [void]$upArgs.Add($TunnelProtocol)
}

if ($DryRun) {
    Write-Host ("   [DRY]  初始化网关: gembridge {0}" -f ($upArgs -join ' ')) -ForegroundColor DarkGray
} else {
    $alreadyUp = Wait-HttpOk "http://127.0.0.1:$Port/health" 3
    if ($alreadyUp) {
        Write-Ok "网关已在运行，跳过初始化"
    } else {
        $upLog = Join-Path $env:TEMP 'gembridge-kit-up.log'
        $upErr = Join-Path $env:TEMP 'gembridge-kit-up.err'
        $upProc = Start-Process -FilePath $script:GbExe `
            -ArgumentList @($upArgs) `
            -NoNewWindow -PassThru -RedirectStandardOutput $upLog -RedirectStandardError $upErr

        if (Wait-HttpOk "http://127.0.0.1:$Port/health" 90) {
            Write-Ok '网关初始化成功 (/health 200)'
        } else {
            Write-Fail '网关 90 秒内未就绪，日志：'
            foreach ($f in @($upLog, $upErr)) {
                if (Test-Path -LiteralPath $f) { Get-Content -LiteralPath $f -Tail 15 | ForEach-Object { Write-Host "     $_" } }
            }
            exit 5
        }
        # 停掉前台实例，端口交给计划任务托管
        & $script:GbExe stop 1>$null 2>$null
        Start-Sleep -Seconds 2
    }
    if (-not (Test-Path -LiteralPath $script:GwEnv)) {
        Write-Fail "未生成配置文件 $script:GwEnv"
        exit 5
    }
    Write-Ok "配置已就绪: $script:GwEnv"
}

if ($SkipService) {
    Write-Warn2 '按参数跳过服务注册（-SkipService）'
} else {
    Invoke-Dry 'gembridge service install' { & $script:GbExe service install 1>$null }
    Invoke-Dry 'gembridge restart'        { & $script:GbExe restart 1>$null }
    if (-not $DryRun) {
        Start-Sleep -Seconds 2
        if (Wait-HttpOk "http://127.0.0.1:$Port/health" 45) {
            Write-Ok "网关已就绪: http://127.0.0.1:$Port/health"
        } else {
            Write-Fail '网关未在 45 秒内就绪，请运行 manage.ps1 -Action doctor 排查'
        }
    }
}
Write-Note '服务触发器为 AtLogOn（登录后自起），不需要管理员，也不会在无人登录时抢你桌面的权限。'

# --- 7. Tailscale Funnel 固定域名 -----------------------------------------
Write-Step '7/8 固定 HTTPS 域名（Tailscale Funnel / 自定义公网地址）'

if (-not [string]::IsNullOrWhiteSpace($script:ResolvedPublicUrl)) {
    Write-Ok "使用自定义公网地址: $($script:ResolvedPublicUrl)（已跳过 Tailscale Funnel）"
    if (-not $DryRun) {
        $token = Get-GatewayToken
        if ($token) {
            $body = @{ public_url = $script:ResolvedPublicUrl; persist = $true } | ConvertTo-Json -Compress
            try {
                Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:$Port/_local/api/runtime-url" `
                    -Headers @{ Authorization = "Bearer $token" } `
                    -ContentType 'application/json' -Body $body | Out-Null
                Write-Ok '已写入 TASK_GATEWAY_PUBLIC_URL（重启后地址不变）'
            } catch {
                Write-Warn2 "写回公网地址失败: $($_.Exception.Message)"
            }
        }
    }
} elseif ($DryRun) {
    Write-Host '   [DRY]  Tailscale：检查安装 -> 未登录则拉起登录 -> funnel --bg <port> -> 写回 TASK_GATEWAY_PUBLIC_URL' -ForegroundColor DarkGray
    if (Test-Path -LiteralPath $script:TsExe) {
        try {
            $tsDry = ((& $script:TsExe status --json 2>$null) -join "`n") | ConvertFrom-Json
            $dnsDry = $tsDry.Self.DNSName
            if ($dnsDry) {
                $script:ResolvedPublicUrl = 'https://' + $dnsDry.TrimEnd('.')
                Write-Note "已是登录态，DryRun 将使用: $($script:ResolvedPublicUrl)（不改动）"
            } else {
                Write-Note 'Tailscale 已安装但未登录，DryRun 将拉起登录流程'
            }
        } catch {
            Write-Note 'Tailscale 已安装，DryRun 跳过状态读取'
        }
    } else {
        Write-Note 'Tailscale 未安装，DryRun 将走 winget 安装'
    }
} elseif ($SkipTailscale) {
    Write-Warn2 '按参数跳过 Tailscale（域名将不固定）'
} else {
    if (-not (Test-Path -LiteralPath $script:TsExe)) {
        Write-Warn2 '未检测到 Tailscale，尝试 winget 安装（会请求一次提权）'
        try {
            winget install --id Tailscale.Tailscale -e --source winget `
                --accept-source-agreements --accept-package-agreements --silent 1>$null
        } catch {
            Write-Fail 'Tailscale 安装失败，请手动安装 https://tailscale.com/download'
        }
    }

    if (Test-Path -LiteralPath $script:TsExe) {
        Write-Ok "Tailscale: $(& $script:TsExe version 2>$null | Select-Object -First 1)"

        $statusText = (& $script:TsExe status 2>&1) -join "`n"
        if ($statusText -match 'Logged out|NeedsLogin') {
            Write-Warn2 '尚未登录 Tailscale，正在拉起登录流程（见下方链接）'
            $upLog = Join-Path $env:TEMP 'gembridge-kit-tsup.log'
            $upErr = Join-Path $env:TEMP 'gembridge-kit-tsup.err'
            $proc = Start-Process -FilePath $script:TsExe -ArgumentList 'up', '--accept-dns=false' `
                -NoNewWindow -PassThru -RedirectStandardOutput $upLog -RedirectStandardError $upErr

            $printed = $false
            $deadline = (Get-Date).AddSeconds(300)
            while ((Get-Date) -lt $deadline) {
                Start-Sleep -Seconds 2
                $logText = ''
                foreach ($f in @($upLog, $upErr)) {
                    if (Test-Path -LiteralPath $f) {
                        try { $logText += (Get-Content -LiteralPath $f -Raw -ErrorAction SilentlyContinue) } catch { }
                    }
                }
                if (-not $printed -and $logText -match '(https://login\.tailscale\.com/\S+)') {
                    Write-Host ''
                    Write-Host '   >>> 请在浏览器打开并登录: ' -NoNewline
                    Write-Host $Matches[1] -ForegroundColor Yellow
                    Write-Host ''
                    $printed = $true
                }
                $st2 = (& $script:TsExe status 2>&1) -join "`n"
                if ($st2 -notmatch 'Logged out|NeedsLogin') { break }
                if ($proc.HasExited) { break }
            }
            $statusText = (& $script:TsExe status 2>&1) -join "`n"
        }

        if ($statusText -match 'Logged out|NeedsLogin') {
            Write-Fail 'Tailscale 仍未登录，Funnel 无法开启。登录后重跑本脚本（已完成的步骤会跳过）。'
        } else {
            $funnelLog = Join-Path $env:TEMP 'gembridge-kit-funnel.log'
            & $script:TsExe funnel --bg $Port *> $funnelLog
            $funnelText = ''
            if (Test-Path -LiteralPath $funnelLog) {
                $funnelText = Get-Content -LiteralPath $funnelLog -Raw
            }

            if ($funnelText -match 'not enabled') {
                Write-Warn2 'Funnel 未在你的 tailnet 启用，需要手动开一次（一次性）'
                if ($funnelText -match '(https://login\.tailscale\.com/f/funnel\S*)') {
                    Write-Host ''
                    Write-Host '   >>> 打开启用 Funnel: ' -NoNewline
                    Write-Host $Matches[1] -ForegroundColor Yellow
                    Write-Host ''
                }
            }

            $fStatus = (& $script:TsExe funnel status 2>&1) -join "`n"
            if ($fStatus -match 'Funnel on') {
                try {
                    $tsJson = (& $script:TsExe status --json 2>$null) -join "`n" | ConvertFrom-Json
                    $dns = $tsJson.Self.DNSName
                    if ($dns) {
                        $script:ResolvedPublicUrl = 'https://' + $dns.TrimEnd('.')
                        Write-Ok "Funnel 已就绪: $($script:ResolvedPublicUrl)"
                    }
                } catch {
                    Write-Warn2 "无法解析节点域名: $($_.Exception.Message)"
                }

                if ($script:ResolvedPublicUrl) {
                    $token = Get-GatewayToken
                    if ($token) {
                        $body = @{ public_url = $script:ResolvedPublicUrl; persist = $true } | ConvertTo-Json -Compress
                        try {
                            Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:$Port/_local/api/runtime-url" `
                                -Headers @{ Authorization = "Bearer $token" } `
                                -ContentType 'application/json' -Body $body | Out-Null
                            Write-Ok '已写入 TASK_GATEWAY_PUBLIC_URL（重启后地址不变）'
                        } catch {
                            Write-Warn2 "写回公网地址失败: $($_.Exception.Message)"
                        }
                    }
                }
            } else {
                Write-Warn2 'Funnel 尚未生效。若刚启用，重跑本脚本即可。'
            }
        }
    }
}

# --- 8. 验收 -------------------------------------------------------------
Write-Step '8/8 验收'

if (-not $DryRun) {
    $localOk = Wait-HttpOk "http://127.0.0.1:$Port/health" 20
    if ($localOk) { Write-Ok "本地 /health 200" } else { Write-Fail '本地 /health 未通过' }

    if ($script:ResolvedPublicUrl) {
        if (Wait-HttpOk "$($script:ResolvedPublicUrl)/health" 30) {
            Write-Ok "公网 /health 200"
        } else {
            Write-Warn2 '公网 /health 未响应（Funnel 可能还在生效中，等 1 分钟再试）'
        }
    }

    & $script:GbExe doctor --live 2>&1 | ForEach-Object { Write-Host "   $_" }
}

# --- 总结 -----------------------------------------------------------------
Write-Host ''
Write-Host '  ============================================================' -ForegroundColor DarkGray
if ($script:ResolvedPublicUrl) {
    Write-Host "  MCP Endpoint : $($script:ResolvedPublicUrl)/mcp" -ForegroundColor Green
} else {
    Write-Host '  MCP Endpoint : 尚未固定（未启用 Funnel）' -ForegroundColor Yellow
}
Write-Host "  Local Console: http://127.0.0.1:$Port/ui"
Write-Host "  Workspace    : $Workspace"
Write-Host '  ============================================================' -ForegroundColor DarkGray
Write-Host ''
Write-Host '  下一步：'
Write-Host '    1) 把上面的 MCP Endpoint 填进 Gemini 的自定义 MCP'
Write-Host '    2) 授权页弹出时执行:  .\manage.ps1 -Action pair'
Write-Host '    3) 打开 /ui 可按需配置「减少 Gemini 重复允许弹窗」与「上下文规则/虚拟技能信任目录」'
Write-Host '    4) 验证：在 Gemini 里让它列出可用工具'
Write-Host ''
Write-Host '  常用命令： .\manage.ps1 -Action status | upgrade | version | doctor | ui | pair | stop | restart' -ForegroundColor DarkGray
Write-Host ''

if ($NoOpen) { exit 0 }
if (-not $DryRun -and -not $SkipService) {
    $ans = Read-Host '现在打开本地控制台? [Y/n]'
    if ($ans -eq '' -or $ans -match '^[Yy]') {
        Start-Process "http://127.0.0.1:$Port/ui"
    }
}
exit 0
