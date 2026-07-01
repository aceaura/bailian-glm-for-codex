#!/usr/bin/env bash
# bailian-glm-for-codex 一键安装：起容器 + 合并 Codex 配置 + 自检
set -euo pipefail
cd "$(cd "$(dirname "$0")" && pwd)"

say() { printf "\033[1;36m%s\033[0m\n" "$*"; }
err() { printf "\033[1;31m%s\033[0m\n" "$*" >&2; }

# 1) 前置检查
command -v docker >/dev/null 2>&1 || { err "❌ 未找到 docker，请先安装并启动 Docker Desktop"; exit 1; }
docker compose version >/dev/null 2>&1 || { err "❌ 未找到 docker compose v2"; exit 1; }
docker info >/dev/null 2>&1 || { err "❌ Docker 未运行，请先启动 Docker Desktop"; exit 1; }
command -v python3 >/dev/null 2>&1 || { err "❌ 需要 python3"; exit 1; }

# 2) .env 与 key
if [ ! -f .env ]; then cp .env.example .env; say "已生成 .env"; fi
if grep -q "sk-your-bailian-key-here" .env; then
  printf "请输入你的阿里云百炼 (DashScope) API key (sk-...): "
  read -r KEY
  [ -n "$KEY" ] || { err "key 不能为空"; exit 1; }
  KEY="$KEY" python3 - <<'PY'
import os, re
key = os.environ["KEY"].strip()
c = open(".env").read()
c = re.sub(r"BAILIAN_API_KEY=.*", "BAILIAN_API_KEY=" + key, c)
open(".env", "w").write(c)
print("已写入 .env")
PY
fi

# 2.5) 读取 sanitizer 端口（供 patch 写进 base_url + 自检用）；默认 4001
SANITIZER_PORT="$(grep -E '^SANITIZER_PORT=' .env 2>/dev/null | tail -1 | cut -d= -f2 | tr -d '[:space:]')"
SANITIZER_PORT="${SANITIZER_PORT:-4001}"
export SANITIZER_PORT

# 3) 合并 Codex config.toml
CODEX_HOME="${CODEX_HOME:-$HOME/.codex}"
say "合并 Codex 配置: $CODEX_HOME/config.toml"
python3 patch_codex_config.py "$CODEX_HOME/config.toml"

# 4) 桌面 App 首次登录门槛：写占位 auth.json（仅当不存在，避免覆盖已有 OpenAI 登录）
AUTH="$CODEX_HOME/auth.json"
if [ ! -f "$AUTH" ]; then
  mkdir -p "$CODEX_HOME"
  printf '{\n  "auth_mode": "apikey",\n  "OPENAI_API_KEY": "sk-not-used-glm-via-proxy"\n}\n' > "$AUTH"
  chmod 600 "$AUTH"
  say "已写占位 auth.json（满足桌面 App 首次登录；此 key 不会被使用）"
fi

# 5) 起容器
say "启动容器..."
docker compose up -d

# 6) 等就绪 + 自检
printf "等待代理就绪"
for _ in $(seq 1 40); do
  if curl -sf http://localhost:4000/health/readiness >/dev/null 2>&1; then break; fi
  printf "."; sleep 2
done
echo
# 默认开思考(enable_thinking)，GLM 先烧 reasoning token；token 预算给小了会在推理阶段
# 就 status=incomplete、匹配不到 completed 造成误报，所以给足 2000。
RESP="$(curl -sS --max-time 60 "http://localhost:${SANITIZER_PORT}/v1/responses" \
  -H "Authorization: Bearer any" -H "Content-Type: application/json" \
  -d '{"model":"glm-5.2","input":"say pong","max_output_tokens":2000}' 2>&1 || true)"
if printf '%s' "$RESP" | grep -q '"status":"completed"'; then
  say "✅ 安装成功！"
  echo "   - Codex 默认模型已设为 glm-5.2"
  echo "   - 桌面 App 请【完全退出后重开】以加载配置"
  echo "   - 别在 App 的模型列表里选 GPT 系（那会切走 GLM）"
else
  err "⚠️ 自检未通过，返回："
  printf '%s\n' "$RESP" | head -c 500; echo
  err "可看日志排查:  docker compose logs litellm  /  docker compose logs sanitizer"
fi
