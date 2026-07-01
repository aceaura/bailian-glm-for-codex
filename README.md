# bailian-glm-for-codex

用**阿里云百炼**的 **GLM-5.2** 驱动 **Codex**（桌面 App / CLI）。全程跑在本地 Docker 里，不往系统装 Python 依赖。

> Run OpenAI **Codex** on Alibaba **Bailian**'s **GLM-5.2**, via a small local Docker proxy chain.

## 为什么需要这个

Codex 0.142.5 只支持 OpenAI 的 **Responses API**（`wire_api = "chat"` 已被移除），而百炼上的 GLM-5.2
只提供 **Chat Completions** 接口。两边协议对不上，没法直连。本项目用两个本地容器把它们打通：

```
Codex ──Responses──▶ glm-sanitizer:4001 ──▶ glm-litellm:4000 ──Chat Completions──▶ 百炼 glm-5.2
                  (剥非function工具/过滤推理)   (Responses→Chat 桥接 + 开思考)
```

- **glm-litellm**：[LiteLLM](https://github.com/BerriAI/litellm) 代理。`use_chat_completions_api: true`
  强制把 Responses 请求桥接成 Chat Completions；`enable_thinking: true` 开启 GLM 思考。
- **glm-sanitizer**：约 80 行的标准库小代理，解决三个坑：
  1. **剥掉非 `function` 工具**：Codex 会发 `namespace` / `web_search` 等特殊工具类型，百炼不认（`tools.N` 报错）。
  2. **强制改写 Authorization**：与 Codex/桌面 App 里填的任何 key 解耦，统一用本地 master key。
  3. **过滤 reasoning 流事件**：LiteLLM 桥接思考模型时，推理 SSE 事件的 `item_id` 不一致，会让 Codex **卡死**。
     过滤掉这些事件即可——思考仍在服务端进行，**质量保留**，Codex 只收到干净的 message 流。

## 前置要求

- **Docker Desktop**（运行中）
- 一个 **阿里云百炼 API key** → https://bailian.console.aliyun.com
- **Codex**（本项目在桌面版 `codex-cli 0.142.5` 上测试通过）

## 快速开始

```bash
git clone https://github.com/aceaura/bailian-glm-for-codex.git
cd bailian-glm-for-codex
cp .env.example .env          # 然后编辑 .env 填入你的 BAILIAN_API_KEY
./setup.sh
```

`setup.sh` 会：起容器 → 幂等合并进 `~/.codex/config.toml`（先备份）→ 写占位 `auth.json` → 自检一发。
桌面 App **完全退出后重开**即可，默认模型就是 `glm-5.2`。

> ⚠️ 别在桌面 App 的模型列表里选 GPT 系——那会切到 OpenAI provider（你没配真 key）。GLM-5.2 由配置文件生效，不在那个下拉里。

## 日常管理

```bash
docker compose ps                 # 状态
docker compose up -d              # 启动
docker compose down               # 停止并移除
docker compose restart            # 重启
docker compose logs -f sanitizer  # 看日志
```

## 思考开关（速度 vs 质量）

默认**开思考**，难任务质量更好，但更慢、更贵（先烧 reasoning token 再出答案，UI 里看不到思考过程）。
想要更快更省：把 `litellm_config.yaml` 里 `enable_thinking: true` 改成 `false`，再 `docker compose up -d`。

## 卸载

```bash
docker compose down
# 然后手动删除 ~/.codex/config.toml 里 “bailian-glm-for-codex” 两段标记之间的内容（有 .bak 备份可还原）
```

## 安全说明

- 你的百炼 key 只存在本机的 `.env`（已被 `.gitignore` 忽略），**不会**进仓库、不会进镜像。
- 两个端口都只绑 `127.0.0.1`，不暴露到局域网。

## 已知局限 / 脆弱性

这是一套**绑定当前版本行为的 workaround**，不是稳定产品：

- 依赖 Codex 0.142.5 的行为（砍了 chat 接口、特定工具类型）。**Codex 升级可能导致失效。**
- 依赖 LiteLLM 的 Responses↔Chat 桥接与其推理流的具体行为。
- 桌面 App 的模型下拉不显示自定义 provider 的模型（功能正常，只是 UI 不展示）。
- GLM-5.2 延迟高于原生模型，多轮 agent 任务偏慢；多一跳 sanitizer 也有轻微开销。

欢迎提 issue / PR。

## License

MIT
