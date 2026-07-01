#!/usr/bin/env python3
# 瘦身反向代理：
#  请求侧: (1) 剥掉非 function 工具（namespace/web_search 等，百炼不认）
#          (2) 强制改写 Authorization 头为 UPSTREAM_KEY —— 与 Codex/桌面App 的 key 解耦
#  响应侧: 过滤掉 GLM 思考产生的 reasoning SSE 事件（LiteLLM 桥接这些事件有 bug，会让 Codex 卡死）。
#          思考仍在服务端进行 => 答案质量保留；Codex 只收到干净的 message 流。
import http.server, json, os, sys, urllib.request, urllib.error

UPSTREAM = os.environ.get("UPSTREAM", "http://host.docker.internal:4000")
UPSTREAM_KEY = os.environ.get("UPSTREAM_KEY", "sk-glm-local-1234")
PORT = int(os.environ.get("PORT", "4001"))

class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _proxy(self, method):
        n = int(self.headers.get("Content-Length", 0) or 0)
        body = self.rfile.read(n) if n else b""
        if body:
            try:
                d = json.loads(body)
                if isinstance(d.get("tools"), list):
                    kept = [t for t in d["tools"] if isinstance(t, dict) and t.get("type") == "function"]
                    if len(kept) != len(d["tools"]):
                        sys.stderr.write("[sanitizer] tools %d -> %d\n" % (len(d["tools"]), len(kept)))
                        sys.stderr.flush()
                    d["tools"] = kept
                    body = json.dumps(d).encode()
            except Exception as e:
                sys.stderr.write("[sanitizer] json skip: %s\n" % e)

        url = UPSTREAM + self.path
        req = urllib.request.Request(url, data=body if method == "POST" else None, method=method)
        for k, v in self.headers.items():
            if k.lower() in ("host", "content-length", "connection", "accept-encoding", "authorization"):
                continue
            req.add_header(k, v)
        req.add_header("Authorization", "Bearer " + UPSTREAM_KEY)
        if body:
            req.add_header("Content-Length", str(len(body)))

        try:
            up = urllib.request.urlopen(req, timeout=900)
        except urllib.error.HTTPError as e:
            data = e.read()
            self.send_response(e.code)
            self.send_header("Content-Type", e.headers.get("Content-Type", "application/json"))
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(data)
            return
        except Exception as e:
            msg = ('{"error":{"message":"sanitizer upstream error: %s"}}' % e).encode()
            self.send_response(502)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(msg)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(msg)
            return

        ctype = up.headers.get("Content-Type", "application/json")
        self.send_response(up.status)
        self.send_header("Content-Type", ctype)
        self.send_header("Connection", "close")
        self.end_headers()

        is_sse = "event-stream" in ctype
        try:
            if not is_sse:
                data = up.read()
                try:
                    obj = json.loads(data)
                    self._strip_reasoning_items(obj)
                    data = json.dumps(obj).encode()
                except Exception:
                    pass
                self.wfile.write(data); self.wfile.flush()
                return
            for raw in up:
                s = raw.decode("utf-8", "replace")
                st = s.strip()
                if st.startswith("data:"):
                    payload = st[5:].strip()
                    try:
                        obj = json.loads(payload)
                        t = obj.get("type", "")
                        if t.startswith("response.reasoning"):
                            continue
                        if t in ("response.output_item.added", "response.output_item.done") \
                           and (obj.get("item") or {}).get("type") == "reasoning":
                            continue
                        if isinstance(obj.get("response"), dict) and isinstance(obj["response"].get("output"), list):
                            self._strip_reasoning_items(obj["response"])
                            self.wfile.write(("data: " + json.dumps(obj) + "\n").encode())
                            self.wfile.flush()
                            continue
                    except Exception:
                        pass
                self.wfile.write(raw); self.wfile.flush()
        except Exception:
            pass

    @staticmethod
    def _strip_reasoning_items(resp_obj):
        out = resp_obj.get("output")
        if isinstance(out, list):
            resp_obj["output"] = [it for it in out if isinstance(it, dict) and it.get("type") != "reasoning"]

    def do_POST(self): self._proxy("POST")
    def do_GET(self): self._proxy("GET")
    def log_message(self, *a): pass

if __name__ == "__main__":
    print("sanitizer on :%d -> %s (auth override + reasoning filter)" % (PORT, UPSTREAM), flush=True)
    http.server.ThreadingHTTPServer(("0.0.0.0", PORT), H).serve_forever()
