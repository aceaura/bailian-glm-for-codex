<#
  bailian-glm-for-codex 一键安装 (Windows PowerShell 版，等价于 setup.sh)
  起容器 + 合并 Codex 配置 + 写占位 auth.json + 自检

  用法：
    powershell -ExecutionPolicy Bypass -File .\setup.ps1
        # 交互式：若 .env 里还是占位 key，会提示你输入
    powershell -ExecutionPolicy Bypass -File .\setup.ps1 -Key sk-xxxxxxxx
        # 非交互：直接传入阿里云百炼 (DashScope) key

  与 setup.sh 行为一致；仅将 bash/coreutils/curl 换成 PowerShell 原生等价物。
#>
[CmdletBinding()]
param(
    [string]$Key
)

$ErrorActionPreference = "Stop"
Set-Location -Path $PSScriptRoot

function Say($m) { Write-Host $m -ForegroundColor Cyan }
function Err($m) { Write-Host $m -ForegroundColor Red }

# 用 UTF-8 无 BOM 写文件（PS 5.1 的 Set-Content -Encoding utf8 会带 BOM，会破坏 .env/toml 解析）
function Write-Utf8NoBom([string]$Path, [string]$Content) {
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $enc)
}

# 1) 前置检查 ----------------------------------------------------------------
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Err "X 未找到 docker，请先安装并启动 Docker Desktop"; exit 1
}
docker compose version *> $null
if ($LASTEXITCODE -ne 0) { Err "X 未找到 docker compose v2"; exit 1 }
docker info *> $null
if ($LASTEXITCODE -ne 0) { Err "X Docker 未运行，请先启动 Docker Desktop"; exit 1 }

$py = $null
foreach ($cand in @("python", "py", "python3")) {
    $c = Get-Command $cand -ErrorAction SilentlyContinue
    if ($c) { $py = $c.Source; break }
}
if (-not $py) { Err "X 需要 python (python / py / python3 均未找到)"; exit 1 }

# 2) .env 与 key -------------------------------------------------------------
if (-not (Test-Path ".env")) { Copy-Item ".env.example" ".env"; Say "已生成 .env" }
$envContent = Get-Content ".env" -Raw -Encoding UTF8   # 显式 UTF-8，避免 PS 5.1 按 ANSI 读出乱码
if ($envContent -match "sk-your-bailian-key-here") {
    if (-not $Key) {
        $Key = Read-Host "请输入你的阿里云百炼 (DashScope) API key (sk-...)"
    }
    if ([string]::IsNullOrWhiteSpace($Key)) { Err "key 不能为空"; exit 1 }
    $Key = $Key.Trim()
    $envContent = [regex]::Replace($envContent, "BAILIAN_API_KEY=.*", "BAILIAN_API_KEY=$Key")
    Write-Utf8NoBom ((Resolve-Path ".env").Path) $envContent
    Say "已写入 .env"
}

# 2.5) sanitizer 端口（供 patch 写进 base_url + 自检用）；默认 4001 -----------
$sanitizerPort = "4001"
foreach ($line in (Get-Content ".env" -Encoding UTF8)) {
    if ($line -match '^\s*SANITIZER_PORT\s*=\s*(\S+)') { $sanitizerPort = $Matches[1].Trim() }
}
if ([string]::IsNullOrWhiteSpace($sanitizerPort)) { $sanitizerPort = "4001" }
$env:SANITIZER_PORT = $sanitizerPort   # docker compose 与 patch_codex_config.py 都会读它

# 3) 合并 Codex config.toml --------------------------------------------------
$codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME ".codex" }
$cfg = Join-Path $codexHome "config.toml"
Say "合并 Codex 配置: $cfg"
& $py "patch_codex_config.py" $cfg
if ($LASTEXITCODE -ne 0) { Err "X patch_codex_config.py 失败"; exit 1 }

# 4) 桌面 App 首次登录门槛：写占位 auth.json（仅当不存在，避免覆盖已有 OpenAI 登录）--
$auth = Join-Path $codexHome "auth.json"
if (-not (Test-Path $auth)) {
    New-Item -ItemType Directory -Force -Path $codexHome | Out-Null
    $authJson = "{`n  `"auth_mode`": `"apikey`",`n  `"OPENAI_API_KEY`": `"sk-not-used-glm-via-proxy`"`n}`n"
    Write-Utf8NoBom $auth $authJson
    Say "已写占位 auth.json（满足桌面 App 首次登录；此 key 不会被使用）"
}

# 5) 起容器 ------------------------------------------------------------------
Say "启动容器..."
docker compose up -d
if ($LASTEXITCODE -ne 0) { Err "X docker compose up 失败"; exit 1 }

# 6) 等就绪 + 自检 -----------------------------------------------------------
Write-Host -NoNewline "等待代理就绪"
for ($i = 0; $i -lt 40; $i++) {
    try {
        $r = Invoke-WebRequest -Uri "http://localhost:4000/health/readiness" -UseBasicParsing -TimeoutSec 5
        if ($r.StatusCode -eq 200) { break }
    } catch { }
    Write-Host -NoNewline "."
    Start-Sleep -Seconds 2
}
Write-Host ""

$ok = $false
$respText = ""
try {
    # 默认开思考(enable_thinking)，GLM 先烧 reasoning token；token 预算给小了会在推理阶段
    # 就 status=incomplete、匹配不到 completed 造成误报，所以给足 2000。
    $body = '{"model":"glm-5.2","input":"say pong","max_output_tokens":2000}'
    $resp = Invoke-WebRequest -Uri "http://localhost:$sanitizerPort/v1/responses" -Method Post `
        -Headers @{ "Authorization" = "Bearer any" } `
        -ContentType "application/json" -Body $body -UseBasicParsing -TimeoutSec 60
    $respText = $resp.Content
    if ($respText -match '"status"\s*:\s*"completed"') { $ok = $true }
} catch {
    if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $respText = $_.ErrorDetails.Message }
    else { $respText = $_.Exception.Message }
}

if ($ok) {
    Say "OK 安装成功！"
    Write-Host "   - Codex 默认模型已设为 glm-5.2"
    Write-Host "   - 桌面 App 请【完全退出后重开】以加载配置"
    Write-Host "   - 别在 App 的模型列表里选 GPT 系（那会切走 GLM）"
} else {
    Err "!! 自检未通过，返回："
    if ($respText) { Write-Host ($respText.Substring(0, [Math]::Min(500, $respText.Length))) }
    Err "可看日志排查:  docker compose logs litellm  /  docker compose logs sanitizer"
    exit 1
}
