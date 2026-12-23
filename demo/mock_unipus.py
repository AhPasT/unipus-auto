#!/usr/bin/env python3
"""U校园接口 + 课件页的最小仿真服务，用来演示 unipus-auto.ps1。

起在 127.0.0.1:8099，模拟三样东西：
  /_explorationpc_default/pc.html   课件页（有 audio 和 div.btn-play）
  /api/tla/.../totalAndUnitSituation 总时长
  /api/tla/.../unitTaskSituation     叶子时长
  /api/tick                          真实播放时按秒累加时长（模拟"计时上报"）
"""
import json, re, threading, http.server, socketserver, urllib.parse, os
from datetime import datetime

PORT = 8099
HERE = os.path.dirname(os.path.abspath(__file__))

# courseId -> {unitNodeId: [(leafId, caption, start_duration)]}
COURSES = {
    "20001238642": [("u1", [("n11", "读写 Unit1 Part1", 1180), ("n12", "读写 Unit1 Part2", 1195)])],
    "20001238444": [("u1", [("n21", "视听说1 Unit1 Part1", 30), ("n22", "视听说1 Unit1 Part2", 25)])],
    "20001238543": [("u1", [("n31", "视听说2 Unit1 Part1", 1205)])],
}
DUR = {}
for cid, units in COURSES.items():
    for _, leaves in units:
        for lid, _cap, d in leaves:
            DUR[(cid, lid)] = d

LOCK = threading.Lock()
LOG = []          # 演示用：记录最近请求


def leaves_of(cid):
    out = []
    for un, leaves in COURSES.get(cid, []):
        for lid, cap, _d in leaves:
            out.append({"nodeId": lid, "caption": cap, "required": True,
                        "duration": DUR[(cid, lid)], "path": f"{un}/{lid}"})
    return out


PAGE = """<!doctype html><html lang="zh"><head><meta charset="utf-8">
<title>U校园 - 视听说（仿真课件）</title>
<style>
 body{{margin:0;background:#0f172a;color:#e6edf7;font:15px/1.6 -apple-system,"Microsoft YaHei",sans-serif}}
 .bar{{padding:14px 22px;background:#162442;border-bottom:1px solid #22345c;font-size:13px;color:#8fa6c9}}
 .wrap{{max-width:760px;margin:56px auto;padding:0 22px}}
 h1{{font-size:20px;margin:0 0 8px}}
 .meta{{color:#8fa6c9;font-size:13px;margin-bottom:28px}}
 .player{{background:#162442;border:1px solid #22345c;border-radius:14px;padding:26px;display:flex;align-items:center;gap:20px}}
 .btn-play{{width:64px;height:64px;border-radius:50%;background:#2f6bff;display:flex;align-items:center;
   justify-content:center;cursor:pointer;font-size:26px;user-select:none}}
 .track{{flex:1}}
 .name{{font-size:16px;margin-bottom:8px}}
 .bar2{{height:6px;background:#22345c;border-radius:6px;overflow:hidden}}
 .bar2 i{{display:block;height:100%;width:0;background:#2f6bff}}
 .t{{font-size:12px;color:#8fa6c9;margin-top:8px}}
 .tip{{margin-top:26px;font-size:13px;color:#6f86ab}}
</style></head><body>
<div class="bar">U校园 · 仿真课件页（演示用，非真实站点） · courseResourceId=<span id="cid"></span></div>
<div class="wrap">
  <h1 id="cap">加载中…</h1>
  <div class="meta" id="path"></div>
  <div class="player">
    <div class="btn-play" id="play">▶</div>
    <div class="track">
      <div class="name" id="name">音频</div>
      <div class="bar2"><i id="prog"></i></div>
      <div class="t" id="time">0:00 / 0:00</div>
    </div>
  </div>
  <div class="tip">播放进度每秒回调一次 /api/tick，模拟平台计时上报。</div>
</div>
<audio id="a" src="/a.wav" preload="auto"></audio>
<script>
const q = new URLSearchParams(location.search);
const cid = q.get('courseResourceId') || '';
document.getElementById('cid').textContent = cid;
const hash = decodeURIComponent(location.hash || '');
const leaf = (hash.split('/').pop() || '').trim();
document.getElementById('path').textContent = hash || '(无 hash)';
document.getElementById('cap').textContent = '叶子 ' + leaf;
const a = document.getElementById('a');
const btn = document.getElementById('play');
let last = 0;

btn.addEventListener('click', () => { a.paused ? a.play().catch(()=>{}) : a.pause(); });
a.addEventListener('play',  () => { btn.textContent = '❚❚'; });
a.addEventListener('pause', () => { btn.textContent = '▶'; });

function tick() {
  const t = a.currentTime;
  document.getElementById('prog').style.width = Math.min(100, t / (a.duration || 1) * 100) + '%';
  const f = s => Math.floor(s / 60) + ':' + String(Math.floor(s % 60)).padStart(2, '0');
  document.getElementById('time').textContent = f(t) + ' / ' + f(a.duration || 0);
  if (!a.paused && t - last >= 1) {
    last = t;
    fetch('/api/tick?cid=' + encodeURIComponent(cid) + '&leaf=' + encodeURIComponent(leaf), {method: 'POST'});
  }
  requestAnimationFrame(tick);
}
requestAnimationFrame(tick);
</script></body></html>"""

PAGE = PAGE.replace("{{", "{").replace("}}", "}")


class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *a):
        pass

    def _send(self, code, body, ctype):
        if isinstance(body, str):
            body = body.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        qs = urllib.parse.parse_qs(u.query)
        p = u.path
        LOG.append(f"{datetime.now():%H:%M:%S} GET {p}")
        if p == "/_explorationpc_default/pc.html":
            return self._send(200, PAGE, "text/html; charset=utf-8")
        if p == "/a.wav":
            with open(os.path.join(HERE, "a.wav"), "rb") as f:
                return self._send(200, f.read(), "audio/wav")
        if p.startswith("/api/tla/learningDetail/studyRecord/totalAndUnitSituation"):
            cid = (qs.get("id") or [""])[0]
            leaves = leaves_of(cid)
            total = sum(l["duration"] for l in leaves)
            units = [{"nodeId": un, "caption": "Unit"} for un, _ in COURSES.get(cid, [])]
            return self._send(200, json.dumps({"value": {
                "totalDetail": {"duration": total, "score": 88.5,
                                "finishProgress": round(min(1, total / 1220 * len(leaves) / max(1, len(leaves))), 3)},
                "unitList": units}}), "application/json")
        if p.startswith("/api/tla/learningDetail/studyRecord/unitTaskSituation"):
            cid = (qs.get("id") or [""])[0]
            un = (qs.get("nodeId") or [""])[0]
            leaves = [l for l in leaves_of(cid) if l["path"].startswith(un + "/")]
            return self._send(200, json.dumps({"value": {"list": [
                {"nodeId": un, "caption": "Unit", "children": leaves}]}}), "application/json")
        if p == "/api/state":
            return self._send(200, json.dumps({f"{k[0]}/{k[1]}": v for k, v in DUR.items()}), "application/json")
        return self._send(404, "not found", "text/plain")

    def do_POST(self):
        u = urllib.parse.urlparse(self.path)
        qs = urllib.parse.parse_qs(u.query)
        if u.path == "/api/tick":
            cid = (qs.get("cid") or [""])[0]
            leaf = (qs.get("leaf") or [""])[0]
            k = (cid, leaf)
            with LOCK:
                if k in DUR:
                    DUR[k] = min(DUR[k] + 1, 99999)
            return self._send(200, json.dumps({"ok": True, "duration": DUR.get(k, -1)}), "application/json")
        return self._send(404, "not found", "text/plain")


if __name__ == "__main__":
    socketserver.ThreadingTCPServer.allow_reuse_address = True
    with socketserver.ThreadingTCPServer(("127.0.0.1", PORT), H) as srv:
        print(f"mock unipus on http://127.0.0.1:{PORT}")
        srv.serve_forever()
