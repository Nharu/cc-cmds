#!/usr/bin/env python3
"""A loopback stand-in for ClickUp, Jenkins and a plain HTTP service.

    stub-server.py <work dir>

Binds 127.0.0.1 on a free port, writes the port to `<work dir>/port`, and
appends one JSON line per request to `<work dir>/requests.jsonl`:
`{"method", "path", "host", "auth"}` where `auth` says only whether an
`Authorization` header arrived, never its value.

Routes:
  GET  /api/v2/task/<id>            a task (`REDIR` answers 302 to another host,
                                    `BARE` answers 200 without a status or an
                                    update time, `PAIR` holds each request until
                                    a second one is there - 15 s at most - and
                                    names the task `겹침 <0|1>`, or `혼자`)
  GET  /api/v2/task/<id>/comment    its comments, 25 to a page, from the one
                                    after `start_id` when `start` is there too
                                    (`BARE`: a comment without its text; `BIG`:
                                    80 KB of comments; `PAGES`: 30 comments)
  POST /api/v2/task/<id>/comment    adds a comment, answers its id, and keeps
                                    the posted text as `<work dir>/posted-<id>.txt`
  PUT  /api/v2/task/<id>            sets its status
  GET  /job/<job…>/<build>/api/json a Jenkins build (`job/redir` answers 302,
                                    `job/echo` puts the Authorization header and
                                    its own base URL in `result` so the caller's
                                    masking is seen,
                                    `job/bare` answers 200 with no commit)
  GET  /leak/…                      where a followed redirect would land
"""
import json
import os
import sys
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

WORK = sys.argv[1]
LOG = os.path.join(WORK, "requests.jsonl")
BUILD_SHA = "3f2a9c1d4b5e6f708192a3b4c5d6e7f8091a2b3c"

TASKS = {
    "T1": {"name": "성능 상한", "status": "in progress",
           "comments": [{"id": "101", "comment_text": "상한: p95 300ms 이하 · 통과 규칙: 세 번 연속", "date": "1"}]},
    "T2": {"name": "판정 결과", "status": "in progress", "comments": []},
    "T3": {"name": "결과 보고", "status": "in progress", "comments": []},
    "T4": {"name": "FE 인계", "status": "in progress",
           "comments": [{"id": "401", "comment_text": "FE 인계: API 계약 v2", "date": "2"}]},
    "T9": {"name": "인가 밖", "status": "in progress", "comments": []},
    "BIG": {"name": "긴 코멘트", "status": "in progress",
            "comments": [{"id": str(n), "comment_text": "a" * 2000, "date": "1"} for n in range(40)]},
    "PAGES": {"name": "두 페이지", "status": "in progress",
              "comments": [{"id": str(n), "comment_text": "코멘트 %d" % n, "date": str(n)} for n in range(30, 0, -1)]},
}
NEXT = [900]
PORT = [0]
PAIR = threading.Barrier(2, timeout=15)


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def record(self):
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(json.dumps({"method": self.command, "path": self.path,
                                "host": self.headers.get("Host", ""),
                                "auth": self.headers.get("Authorization") is not None}) + "\n")

    def reply(self, code, obj=None, location=None):
        raw = json.dumps(obj if obj is not None else {}, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        if location:
            self.send_header("Location", location)
        self.end_headers()
        self.wfile.write(raw)

    def away(self, tail):
        self.reply(302, {"moved": True}, "http://localhost:%d/leak/%s" % (PORT[0], tail))

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        try:
            return json.loads(self.rfile.read(n) or b"{}")
        except ValueError:
            return {}

    def task_parts(self):
        p = self.path.split("?")[0].split("/")
        # ['', 'api', 'v2', 'task', id, ('comment')]
        if len(p) >= 5 and p[1:4] == ["api", "v2", "task"]:
            return p[4], (p[5] if len(p) > 5 else "")
        return None, None

    def do_GET(self):
        self.record()
        if self.path.startswith("/leak/"):
            return self.reply(200, {"leak": True})
        if self.path.startswith("/job/"):
            if self.path.startswith("/job/redir/"):
                return self.away("jenkins")
            if self.path.startswith("/job/echo/"):
                return self.reply(200, {"number": 44, "timestamp": 1765500000000,
                                        "result": [self.headers.get("Authorization", ""),
                                                   "http://127.0.0.1:%d" % PORT[0]],
                                        "actions": [{"lastBuiltRevision": {"SHA1": BUILD_SHA}}]})
            if self.path.startswith("/job/bare/"):
                return self.reply(200, {"number": 43, "result": "SUCCESS", "timestamp": 1765500000000})
            return self.reply(200, {"number": 42, "result": "SUCCESS", "timestamp": 1765500000000,
                                    "actions": [{"lastBuiltRevision": {"SHA1": BUILD_SHA}}]})
        tid, sub = self.task_parts()
        if tid == "REDIR":
            return self.away("clickup")
        if tid == "BARE":
            if sub == "comment":
                return self.reply(200, {"comments": [{"id": "1", "date": "1"}]})
            return self.reply(200, {"name": "꼴 없음"})
        if tid == "PAIR":
            try:
                name = "겹침 %d" % PAIR.wait()
            except threading.BrokenBarrierError:
                PAIR.reset()
                name = "혼자"
            return self.reply(200, {"name": name, "status": "s", "date_updated": "3"})
        if tid not in TASKS:
            return self.reply(404, {"err": "no task"})
        t = TASKS[tid]
        if sub == "comment":
            q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
            ids = [c["id"] for c in t["comments"]]
            at = ids.index(q["start_id"][0]) + 1 if "start" in q and "start_id" in q else 0
            return self.reply(200, {"comments": t["comments"][at:at + 25]})
        return self.reply(200, {"name": t["name"], "status": {"status": t["status"]}, "date_updated": "3"})

    def do_POST(self):
        self.record()
        tid, sub = self.task_parts()
        if tid not in TASKS or sub != "comment":
            return self.reply(404, {"err": "no task"})
        NEXT[0] += 1
        cid = str(NEXT[0])
        text = self.body().get("comment_text", "")
        with open(os.path.join(WORK, "posted-%s.txt" % cid), "w", encoding="utf-8", newline="") as f:
            f.write(text)
        TASKS[tid]["comments"].insert(0, {"id": cid, "comment_text": text, "date": cid})
        return self.reply(200, {"id": int(cid), "hist_id": "h", "date": cid})

    def do_PUT(self):
        self.record()
        tid, sub = self.task_parts()
        if tid not in TASKS or sub:
            return self.reply(404, {"err": "no task"})
        TASKS[tid]["status"] = self.body().get("status", TASKS[tid]["status"])
        return self.reply(200, {"id": tid})


srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
PORT[0] = srv.server_address[1]
with open(os.path.join(WORK, "port.tmp"), "w") as f:
    f.write(str(PORT[0]))
os.rename(os.path.join(WORK, "port.tmp"), os.path.join(WORK, "port"))
srv.serve_forever()
