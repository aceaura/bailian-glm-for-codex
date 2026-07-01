#!/usr/bin/env python3
"""幂等地把 bailian-glm-for-codex 的 provider 配置合并进 Codex 的 config.toml。
用法: python3 patch_codex_config.py /path/to/.codex/config.toml
- 先备份 (.bak.<时间戳>)
- 用 marker 保证可重复运行不重复插入
- 顶层键放到所有 [table] 之前（TOML 规则），并清掉已存在的同名顶层键避免重复键报错
"""
import sys, os, shutil, time

# Windows 上 Python 默认用本地代码页(如 GBK)写 stdout/stderr，遇到 ✓/⚠️ 等
# 非本地字符会抛 UnicodeEncodeError。统一切到 UTF-8，跨平台安全（Linux/mac 本就是 UTF-8）。
for _s in (sys.stdout, sys.stderr):
    try:
        _s.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass

MARKER = "bailian-glm-for-codex"

TOP = '''# >>> bailian-glm-for-codex >>>  (由 setup.sh 管理，勿手改)
model = "glm-5.2"
model_provider = "bailian_glm"
model_context_window = 200000
model_max_output_tokens = 32768
# <<< bailian-glm-for-codex <<<
'''

# sanitizer 在本机暴露的端口（Codex 连它）；由 .env 的 SANITIZER_PORT 决定，默认 4001。
SANITIZER_PORT = os.environ.get("SANITIZER_PORT", "4001").strip() or "4001"

PROV = '''# >>> bailian-glm-for-codex (provider) >>>
[model_providers.bailian_glm]
name = "Bailian GLM-5.2 (via local proxy)"
base_url = "http://localhost:%s/v1"
wire_api = "responses"

[model_providers.bailian_glm.http_headers]
Authorization = "Bearer local-overridden-by-sanitizer"
# <<< bailian-glm-for-codex (provider) <<<
''' % SANITIZER_PORT

DROP_KEYS = {"model", "model_provider", "model_context_window", "model_max_output_tokens"}


def keyname(line):
    s = line.split("#", 1)[0]
    if "=" in s:
        return s.split("=", 1)[0].strip()
    return None


def main():
    if len(sys.argv) < 2:
        print("usage: patch_codex_config.py <config.toml>", file=sys.stderr)
        sys.exit(2)
    path = sys.argv[1]
    os.makedirs(os.path.dirname(path), exist_ok=True)

    content = ""
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            content = f.read()

    if MARKER in content:
        print("✓ config.toml 已配置过（发现 marker），跳过")
        return

    if "[model_providers.bailian_glm]" in content:
        print("⚠️ config.toml 里已有 [model_providers.bailian_glm]（非本工具管理），"
              "为避免重复表已中止。请手动清理后重试。", file=sys.stderr)
        sys.exit(1)

    if os.path.exists(path):
        bak = path + ".bak." + time.strftime("%Y%m%d%H%M%S")
        shutil.copy(path, bak)
        print("已备份 ->", bak)

    # 清掉已存在的同名顶层键（第一个 [table] 之前）
    lines = content.split("\n")
    first_tbl = next((i for i, l in enumerate(lines) if l.lstrip().startswith("[")), len(lines))
    head = [l for l in lines[:first_tbl] if keyname(l) not in DROP_KEYS]
    rest = lines[first_tbl:]
    body = "\n".join(head + rest).strip("\n")

    new = TOP + "\n"
    if body:
        new += body + "\n"
    new += "\n" + PROV
    with open(path, "w", encoding="utf-8") as f:
        f.write(new)
    print("✓ 已把 glm-5.2 provider 合并进", path)


if __name__ == "__main__":
    main()
