#Requires -Version 5.1
<#
  DeepSeek Harness（dsh）一键设置 OpenCode（朋友版）
  -----------------------------------------------
  作用：
    1. 检测/下载 Node.js 22（国内 npmmirror 镜像，免管理员）
    2. 通过 npm 安装官方 @deepseek-ai/dsh（可选源码构建，见“源码构建安装.ps1”）
    3. 把 dsh 的 deepseek 适配器指向 OpenCode Go 网关（flash + pro）
    4. 补齐 standard agent 预设（修复“选工作区闪掉/无法建会话”）
    5. 首次运行提示输入 OpenCode API Key，只保存到 Windows 用户环境变量
    6. 验证网关、启动 Web 界面并打开浏览器
  不含任何 API Key；日志不记录对话内容与密钥。

  参数（一般用不到）：
    -DryRun            只打印将要执行的步骤，不做任何修改
    -SkipBrowser       不自动打开浏览器
    -SkipPrompt        不交互（用于静默环境；若缺 key 会直接报错）
    -SkipInstall       跳过 dsh 安装（源码构建脚本会用到）
    -DshCmd <path>     指定 dsh 启动命令（与 -SkipInstall 搭配）
    -DshWorkDir <dir>  指定 dsh 工作目录（与 -SkipInstall 搭配）
    -DshHomeOverride   指定测试用 DSH_HOME（默认 %USERPROFILE%\.dsh）
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$SkipBrowser,
    [switch]$SkipPrompt,
    [switch]$SkipInstall,
    [string]$DshCmd,
    [string]$DshWorkDir,
    [string]$DshHomeOverride
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$script:dry = $DryRun.IsPresent
$script:skipPrompt = $SkipPrompt.IsPresent
$script:skipInstall = $SkipInstall.IsPresent
$script:scriptRoot = $PSScriptRoot
$script:logPath = Join-Path $script:scriptRoot 'setup.log'
$script:toolsDir = Join-Path $env:LOCALAPPDATA 'dsh-opencode-tools'
$script:dshHome = if ($DshHomeOverride) { $DshHomeOverride } elseif ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $env:USERPROFILE '.dsh' }

function Write-Log {
    param([string]$Text)
    $line = "[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Text
    Add-Content -LiteralPath $script:logPath -Value $line -Encoding utf8
}
function Write-Step { param([string]$Text) Write-Host "`n==> $Text" -ForegroundColor Cyan; Write-Log "STEP: $Text" }
function Write-Info { param([string]$Text) Write-Host "    $Text"; Write-Log "INFO: $Text" }
function Write-Ok { param([string]$Text) Write-Host "    [OK] $Text" -ForegroundColor Green; Write-Log "OK: $Text" }
function Write-Warn { param([string]$Text) Write-Host "    [!!] $Text" -ForegroundColor Yellow; Write-Log "WARN: $Text" }
function Write-Fail { param([string]$Text) Write-Host "    [FAIL] $Text" -ForegroundColor Red; Write-Log "FAIL: $Text" }

function Get-UsableNode {
    $nodeRoot = Join-Path $script:toolsDir 'node'
    $nodeDirs = @(Get-ChildItem -LiteralPath $nodeRoot -Directory -Filter 'node-v22*' -ErrorAction SilentlyContinue)
    if ($nodeDirs.Count -gt 0) {
        $portable = Join-Path $nodeDirs[0].FullName 'node.exe'
        if (Test-Path -LiteralPath $portable) { return $portable }
    }
    $cmd = Get-Command node -ErrorAction SilentlyContinue
    if ($cmd) {
        try {
            $verText = & $cmd.Source --version 2>$null
            if ($verText -match '^v(\d+)\.') {
                if ([int]$Matches[1] -ge 22) { return $cmd.Source }
            }
        } catch { }
    }
    return $null
}

function Install-PortableNode {
    Write-Step '下载便携版 Node.js 22（国内 npmmirror 镜像，不影响系统其他程序）'
    if ($script:dry) { Write-Info '[DryRun] 将下载 Node 22 并解压到工具目录'; return (Join-Path $script:toolsDir 'node\node.exe') }
    New-Item -ItemType Directory -Force -Path $script:toolsDir | Out-Null
    Write-Info '查询最新 Node 22 版本...'
    $idx = Invoke-RestMethod -Uri 'https://npmmirror.com/mirrors/node/index.json' -TimeoutSec 60
    $ver = ($idx | Where-Object { $_.version -like 'v22.*' -and $_.version -notmatch '-' } |
        Sort-Object { [version]$_.version.Substring(1) } -Descending | Select-Object -First 1).version
    if (-not $ver) { throw '无法获取 Node 22 版本号' }
    $zipName = "node-$ver-win-x64.zip"
    $zipPath = Join-Path $env:TEMP $zipName
    $url = "https://npmmirror.com/mirrors/node/$ver/$zipName"
    Write-Info "下载 $zipName ..."
    Invoke-WebRequest -Uri $url -OutFile $zipPath -TimeoutSec 300
    $dest = Join-Path $script:toolsDir 'node'
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    Write-Info '解压中...'
    tar -xf $zipPath -C $dest
    $nodeDir = Get-ChildItem -LiteralPath $dest -Directory | Where-Object { $_.Name -like "node-v22*" } | Select-Object -First 1
    if (-not $nodeDir) {
        Expand-Archive -LiteralPath $zipPath -DestinationPath $dest -Force
        $nodeDir = Get-ChildItem -LiteralPath $dest -Directory | Where-Object { $_.Name -like "node-v22*" } | Select-Object -First 1
    }
    if (-not $nodeDir) { throw 'Node 解压后未找到可执行文件' }
    $nodeExe = Join-Path $nodeDir.FullName 'node.exe'
    if (-not (Test-Path -LiteralPath $nodeExe)) { throw 'Node 解压后缺少 node.exe' }
    Write-Ok "Node 就绪: $nodeExe"
    return $nodeExe
}

function Ensure-Pnpm {
    param([string]$NodeExe)
    $nodeDir = Split-Path $NodeExe
    $npmCmd = Join-Path $nodeDir 'npm.cmd'
    if (-not (Test-Path -LiteralPath $npmCmd)) { $npmCmd = Join-Path $nodeDir 'npm' }
    try {
        $prefix = (& $npmCmd prefix -g 2>$null | Select-Object -Last 1)
        if ($prefix) { $env:Path = "$prefix;$env:Path" }
    } catch { }
    $pnpm = Get-Command pnpm -ErrorAction SilentlyContinue
    if ($pnpm) { Write-Ok "pnpm 可用: $($pnpm.Source)"; return }
    if ($script:dry) { Write-Info '[DryRun] 将安装 pnpm（dsh 首次启动 profile 需要）'; return }
    Write-Info '安装 pnpm ...'
    $npmOutLog = Join-Path $script:toolsDir 'npm-install-pnpm.out.log'
    $npmErrLog = Join-Path $script:toolsDir 'npm-install-pnpm.err.log'
    $oldEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $npmCmd install -g pnpm@11 --registry=https://registry.npmmirror.com --no-fund --no-audit 1> $npmOutLog 2> $npmErrLog
        $npmCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldEap
    }
    if ($npmCode -ne 0) { throw 'pnpm 安装失败' }
    $pnpm = Get-Command pnpm -ErrorAction SilentlyContinue
    if (-not $pnpm) { throw 'pnpm 安装后仍不可用' }
    Write-Ok "pnpm 就绪: $($pnpm.Source)"
}

function Install-DshNpm {
    param([string]$NodeExe)
    if ($script:skipInstall) {
        if ($script:dry) { Write-Info "[DryRun] 跳过 dsh 安装（-SkipInstall）"; return $DshCmd }
        if ([string]::IsNullOrWhiteSpace($DshCmd)) { throw '-SkipInstall 需要提供 -DshCmd' }
        return $DshCmd
    }
    Write-Step '安装 dsh（官方 npm 包 @deepseek-ai/dsh，国内镜像加速）'
    $nodeDir = Split-Path $NodeExe
    $npmCmd = Join-Path $nodeDir 'npm.cmd'
    if (-not (Test-Path -LiteralPath $npmCmd)) { $npmCmd = Join-Path $nodeDir 'npm' }
    $prefix = Join-Path $script:toolsDir 'dsh'
    New-Item -ItemType Directory -Force -Path $prefix | Out-Null
    if ($script:dry) { Write-Info '[DryRun] 将执行 npm install -g --prefix <工具目录>\dsh @deepseek-ai/dsh'; return (Join-Path $prefix 'dsh.cmd') }
    $npmOutLog = Join-Path $script:toolsDir 'npm-install-dsh.out.log'
    $npmErrLog = Join-Path $script:toolsDir 'npm-install-dsh.err.log'
    $oldEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $npmCmd install -g --prefix $prefix '@deepseek-ai/dsh' --registry=https://registry.npmmirror.com --no-fund --no-audit 1> $npmOutLog 2> $npmErrLog
        $npmCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldEap
    }
    if ($npmCode -ne 0) {
        if (Test-Path -LiteralPath $npmErrLog) { Get-Content -LiteralPath $npmErrLog -Tail 20 | ForEach-Object { Write-Warn $_ } }
        if (Test-Path -LiteralPath $npmOutLog) { Get-Content -LiteralPath $npmOutLog -Tail 5 | ForEach-Object { Write-Warn $_ } }
        throw 'npm 安装 dsh 失败（可尝试运行“源码构建安装.ps1”）'
    }
    $dshCmd = Join-Path $prefix 'dsh.cmd'
    if (-not (Test-Path -LiteralPath $dshCmd)) {
        $found = Get-ChildItem -LiteralPath $prefix -Filter 'dsh.cmd' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { $dshCmd = $found.FullName }
    }
    if (-not (Test-Path -LiteralPath $dshCmd)) { throw '安装完成但找不到 dsh 启动命令' }
    Write-Ok "dsh 就绪: $dshCmd"
    return $dshCmd
}

function Set-OpenCodeConfig {
    Write-Step '写入 dsh 配置（OpenCode Go 网关，flash + pro 模型）'
    $settings = Join-Path $script:dshHome 'settings.yaml'
    if (Test-Path -LiteralPath $settings) {
        if (-not $script:dry) {
            $backup = '{0}.bak-{1}' -f $settings, (Get-Date -Format 'yyyyMMdd-HHmmss')
            Copy-Item -LiteralPath $settings -Destination $backup -Force
            Write-Info "已备份原配置: $backup"
        } else {
            Write-Info '[DryRun] 将备份原配置后写入'
        }
    } else {
        New-Item -ItemType Directory -Force -Path $script:dshHome | Out-Null
    }
    $block = @(
        'llm-deepseek:'
        '  baseURL: https://opencode.ai/zen/go/v1'
        '  apiKeyEnv: OPENCODE_API_KEY'
        '  models:'
        '    - id: deepseek-v4-flash'
        '      name: DeepSeek-V4-Flash'
        '      contextWindow: 1000000'
        '    - id: deepseek-v4-pro'
        '      name: DeepSeek-V4-Pro'
        '      contextWindow: 1000000'
    )
    $lines = @()
    if (Test-Path -LiteralPath $settings) { $lines = @(Get-Content -LiteralPath $settings) }
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*llm-deepseek\s*:') { $start = $i; break }
    }
    if ($start -ge 0) {
        $end = $lines.Count
        for ($j = $start + 1; $j -lt $lines.Count; $j++) {
            if ($lines[$j] -match '^\S') { $end = $j; break }
        }
        $new = @()
        if ($start -gt 0) { $new += $lines[0..($start - 1)] }
        $new += $block
        if ($end -lt $lines.Count) { $new += $lines[$end..($lines.Count - 1)] }
        $lines = $new
    } else {
        if ($lines.Count -gt 0 -and $lines[-1] -ne '') { $lines += '' }
        $lines += $block
    }
    if (-not $script:dry) {
        [System.IO.File]::WriteAllLines($settings, $lines, [System.Text.UTF8Encoding]::new($false))
    } else {
        Write-Info "[DryRun] 将写入 $settings"
    }
    Write-Ok '配置段 llm-deepseek 已就绪（OpenCode Go + flash/pro，密钥引用 OPENCODE_API_KEY）'
}

function Install-StandardPreset {
    Write-Step '补齐 standard agent 预设（修复“选工作区闪掉/无法新建会话”）'
    $presetDir = Join-Path $script:dshHome '.agent-presets\standard'
    $target = Join-Path $presetDir 'agent.cordis.yml'
    $source = Join-Path $script:scriptRoot 'standard-agent.cordis.yml'
    if (-not (Test-Path -LiteralPath $source)) {
        $fromNpm = Join-Path $script:toolsDir 'dsh\node_modules\@deepseek-ai\dsh\config\agent-presets\standard\agent.cordis.yml'
        if (Test-Path -LiteralPath $fromNpm) { $source = $fromNpm }
    }
    if (-not (Test-Path -LiteralPath $source)) {
        throw '缺少 standard-agent.cordis.yml 文件，无法补齐预设'
    }
    if (-not $script:dry) {
        New-Item -ItemType Directory -Force -Path $presetDir | Out-Null
        Copy-Item -LiteralPath $source -Destination $target -Force
    } else {
        Write-Info "[DryRun] 将复制预设到 $target"
    }
    Write-Ok "standard 预设就位"
}

function Ensure-ApiKey {
    Write-Step '检查 OpenCode API Key'
    $existing = [Environment]::GetEnvironmentVariable('OPENCODE_API_KEY', 'User')
    if (-not [string]::IsNullOrWhiteSpace($existing)) {
        Write-Ok 'OPENCODE_API_KEY 已存在（用户环境变量），直接使用'
        $env:OPENCODE_API_KEY = $existing
        return
    }
    if ($script:dry) { Write-Info '[DryRun] 将提示输入并保存到用户环境变量 OPENCODE_API_KEY'; return }
    if ($script:skipPrompt) { throw 'OPENCODE_API_KEY 未设置（当前为免交互模式）' }
    Write-Info '第一次使用需要输入你的 OpenCode API Key（在 opencode.ai 账号后台获取）'
    $sec = Read-Host -Prompt '请输入 API Key（输入时不显示，粘贴后回车）' -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
    try {
        $key = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
    if ([string]::IsNullOrWhiteSpace($key)) { throw '未输入 API Key，已取消' }
    $key = $key.Trim()
    [Environment]::SetEnvironmentVariable('OPENCODE_API_KEY', $key, 'User')
    $env:OPENCODE_API_KEY = $key
    Write-Ok '已保存到 Windows 用户环境变量（不写入本工具或 dsh 配置文件）'
}

function Test-OpenCodeEndpoint {
    Write-Step '验证 OpenCode Go 网关'
    if ($script:dry) { Write-Info '[DryRun] 将请求 https://opencode.ai/zen/go/v1/models 验证密钥'; return $true }
    $key = [Environment]::GetEnvironmentVariable('OPENCODE_API_KEY', 'User')
    if ([string]::IsNullOrWhiteSpace($key)) { $key = $env:OPENCODE_API_KEY }
    if ([string]::IsNullOrWhiteSpace($key)) { Write-Fail '缺少 OPENCODE_API_KEY'; return $false }
    try {
        $r = Invoke-RestMethod -Uri 'https://opencode.ai/zen/go/v1/models' -Headers @{ Authorization = "Bearer $key" } -TimeoutSec 40
        $ids = @($r.data | ForEach-Object id)
        if ($ids -contains 'deepseek-v4-flash') {
            Write-Ok "网关可达，模型列表包含 deepseek-v4-flash（共 $($ids.Count) 个模型）"
            return $true
        }
        Write-Warn '网关可达，但模型列表中没有 deepseek-v4-flash'
        return $false
    } catch {
        Write-Fail "网关验证失败: $($_.Exception.Message)"
        return $false
    }
}

function Start-DshWeb {
    param([string]$DshCmd)
    Write-Step '启动 dsh Web 界面'
    if ($script:dry) { Write-Info '[DryRun] 将后台启动 dsh web 并打开 http://127.0.0.1:3080'; return $true }
    try {
        $probe = Invoke-WebRequest -Uri 'http://127.0.0.1:3080' -TimeoutSec 5 -UseBasicParsing
        if ($probe.StatusCode -eq 200) {
            Write-Ok 'dsh Web 已在运行（http://127.0.0.1:3080）'
            return $true
        }
    } catch { }
    if (-not (Test-Path -LiteralPath $DshCmd)) { Write-Fail "找不到 dsh 启动命令: $DshCmd"; return $false }
    $out = Join-Path $script:toolsDir 'dsh-web.out.log'
    $err = Join-Path $script:toolsDir 'dsh-web.err.log'
    $workDir = if ($DshWorkDir) { $DshWorkDir } else { $env:USERPROFILE }
    $args = if ($DshWorkDir) { @('dsh', 'web') } else { @('web') }
    $p = Start-Process -FilePath $DshCmd -ArgumentList $args -WorkingDirectory $workDir -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError $err -PassThru
    Write-Info "已启动（PID=$($p.Id)），首次启动可能需要几分钟（自动安装 profile 依赖），请耐心等待..."
    for ($i = 0; $i -lt 120; $i++) {
        Start-Sleep -Seconds 2
        try {
            $r = Invoke-WebRequest -Uri 'http://127.0.0.1:3080' -TimeoutSec 5 -UseBasicParsing
            if ($r.StatusCode -eq 200) {
                Write-Ok 'Web 界面就绪: http://127.0.0.1:3080'
                return $true
            }
        } catch { }
        if ($p.HasExited) { break }
    }
    Write-Fail 'Web 界面未能就绪，最近日志如下：'
    if (Test-Path -LiteralPath $out) { Get-Content -LiteralPath $out -Tail 10 }
    if (Test-Path -LiteralPath $err) { Get-Content -LiteralPath $err -Tail 10 }
    return $false
}

function Test-AgentPresets {
    Write-Step '验证 standard 预设'
    if ($script:dry) { Write-Info '[DryRun] 将调用 /api/agentPreset.list 确认 standard 存在'; return $true }
    for ($attempt = 1; $attempt -le 10; $attempt++) {
        $body = @{ type = 'client-request'; rpcId = [guid]::NewGuid().ToString(); method = 'agentPreset.list'; payload = @{} } | ConvertTo-Json -Depth 6
        try {
            $resp = Invoke-RestMethod -Uri 'http://127.0.0.1:3080/api/agentPreset.list' -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 15
            $ids = @($resp.result.value.presets | ForEach-Object id)
            if ($ids -contains 'standard') { Write-Ok 'standard 预设已就绪'; return $true }
            Write-Warn "standard 预设缺失（当前列表: $($ids -join ', ')），正在重试..."
        } catch {
            Write-Warn "查询预设失败（第 $attempt 次）: $($_.Exception.Message)"
        }
        Start-Sleep -Seconds 2
    }
    Write-Fail 'standard 预设查询失败（可手动打开网页确认）'
    return $false
}

function Main {
    New-Item -ItemType Directory -Force -Path $script:toolsDir | Out-Null
    Write-Host ''
    Write-Host '====================================================' -ForegroundColor Cyan
    Write-Host '  DeepSeek Harness 一键设置 OpenCode（朋友版）'
    Write-Host '====================================================' -ForegroundColor Cyan
    Write-Log "启动（DryRun=$script:dry, DSH_HOME=$script:dshHome）"
    try {
        $nodeExe = Get-UsableNode
        if ($nodeExe) {
            Write-Ok "使用 Node: $nodeExe"
        } else {
            $nodeExe = Install-PortableNode
        }
        $nodeDir = Split-Path $nodeExe
        $env:Path = "$nodeDir;$env:Path"
        Ensure-Pnpm -NodeExe $nodeExe

        $dshCmd = Install-DshNpm -NodeExe $nodeExe
        if (-not $script:dry -and -not (Test-Path -LiteralPath $dshCmd)) {
            $existing = Get-Command dsh -ErrorAction SilentlyContinue
            if ($existing) { $dshCmd = $existing.Source }
        }
        if (-not $script:dry -and [string]::IsNullOrWhiteSpace($dshCmd)) {
            throw 'dsh 未安装成功'
        }

        Set-OpenCodeConfig
        Install-StandardPreset
        Ensure-ApiKey
        $endpointOk = Test-OpenCodeEndpoint

        if ($endpointOk -and -not $script:dry) {
            $webOk = Start-DshWeb -DshCmd $dshCmd
            if ($webOk) { $presetOk = Test-AgentPresets }
        }

        Write-Host ''
        Write-Host '全部完成！' -ForegroundColor Green
        Write-Host '  - 打开浏览器访问: http://127.0.0.1:3080'
        Write-Host '  - 新建对话 -> 选择工作区 -> 使用 deepseek-v4-flash / deepseek-v4-pro'
        Write-Host '  - 以后直接双击“启动马套.bat”即可再次打开'
        if (-not $script:SkipBrowser -and -not $script:dry) {
            Start-Process 'http://127.0.0.1:3080'
        }
        Write-Log '完成'
    } catch {
        Write-Fail "发生错误: $($_.Exception.Message)"
        Write-Host ''
        Write-Host "详细日志: $script:logPath"
        Write-Log "错误: $($_.Exception.Message)"
        exit 1
    }
}

Main
