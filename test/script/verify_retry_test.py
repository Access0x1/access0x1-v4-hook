#!/usr/bin/env python3
"""Offline test of the verification step's retry logic (script/utils/explorer_verify.py): a fake explorer on 127.0.0.1 answers
"pending", then HTTP 429, then an HTML challenge page ("Just a moment...", HTTP 403), then success. Each of the first three must be
waited out and tried again, never a stop; the fourth is read; the requests never call themselves a browser; and when time runs out the
loop returns False (it never raises, so it never ends a stage). No network, no sleeping: the waits are recorded, not slept.

    python3 test/script/verify_retry_test.py        (prints one line per check, ends 0 when every check passes)
"""
import http.server
import json
import os
import sys
import threading

sys.dont_write_bytecode = True
ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "script", "utils"))
import explorer_verify as ev  # noqa: E402

ANSWERS = [
    (200, "application/json", json.dumps({"status": "0", "message": "NOTOK", "result": "Pending in queue"})),
    (429, "application/json", json.dumps({"status": "0", "message": "NOTOK", "result": "Max calls per sec rate limit reached (3/sec)"})),
    (403, "text/html", "<!DOCTYPE html><html><head><title>Just a moment...</title></head><body>Checking your browser</body></html>"),
    (200, "application/json", json.dumps({"status": "1", "message": "OK", "result": [{"SourceCode": "contract X {}", "ContractName": "X",
                                                                                     "CompilerVersion": "v0.8.38", "ConstructorArguments": ""}]})),
]
SEEN = []


class Fake(http.server.BaseHTTPRequestHandler):
    def do_GET(self):  # noqa: N802
        SEEN.append({"path": self.path, "agent": self.headers.get("User-Agent", "")})
        code, kind, body = ANSWERS[min(len(SEEN) - 1, len(ANSWERS) - 1)]
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.end_headers()
        self.wfile.write(body.encode())

    def log_message(self, *a):
        pass


def main():
    server = http.server.HTTPServer(("127.0.0.1", 0), Fake)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_port}/api?chainid=1&module=contract&action=getsourcecode&address=0x1"
    bad = 0

    def check(ok, what):
        nonlocal bad
        print(f"{'ok  ' if ok else 'FAIL'} {what}")
        bad += not ok

    # 1. each of the first three answers is a reason to wait, the fourth is read
    reasons = []
    for _ in range(3):
        try:
            ev.get(url, "not-a-real-key")
            reasons.append(None)
        except ev.Wait as w:
            reasons.append(str(w))
    check(reasons[0] is not None and "pending" in reasons[0].lower(), f"'Pending in queue' is waited out: {reasons[0]}")
    check(reasons[1] is not None and "429" in reasons[1], f"HTTP 429 is waited out: {reasons[1]}")
    check(reasons[2] is not None and "html" in reasons[2].lower(), f"the challenge page is waited out, not solved: {reasons[2]}")
    d = ev.get(url, "not-a-real-key")
    check(d["result"][0]["ContractName"] == "X", "the fourth answer, a success, is read")
    check(all("mozilla" not in s["agent"].lower() and "safari" not in s["agent"].lower() for s in SEEN),
          f"no request calls itself a browser (User-Agent {SEEN[0]['agent']!r})")

    # 2. the loop: the same four answers through keep_trying, waits recorded (30, 60, 120 s), done on the fourth try
    SEEN.clear()
    slept, lines, now = [], [], [0.0]

    def attempt():
        data = ev.get(url, "not-a-real-key")  # raises Wait on the first three
        return bool(data["result"][0]["SourceCode"]), "1 of 1 verified", ""

    def sleep(s):
        slept.append(s)
        now[0] += s

    os.environ.pop("VERIFY_WAITS", None)
    done = ev.keep_trying(attempt, 30, "Etherscan", sleep=sleep, clock=lambda: now[0], say=lines.append)
    check(done is True and len(SEEN) == 4, f"the loop ends verified on the fourth try ({len(SEEN)} requests)")
    check(slept == [30, 60, 120], f"it waited 30, 60 and 120 s between the tries: {slept}")
    check(len(lines) == 4 and all(l.startswith("try ") for l in lines), "one line per try:\n      " + "\n      ".join(lines))

    # 3. time runs out: never a raise, a False, and every wait after the third is 5 minutes
    slept.clear()
    now[0] = 0.0
    lines.clear()
    never = lambda: (_ for _ in ()).throw(ev.Wait("HTTP 429"))  # noqa: E731
    done = ev.keep_trying(never, 30, "Etherscan", sleep=sleep, clock=lambda: now[0], say=lines.append)
    check(done is False, "out of time: False, not an exception (the stage goes on)")
    check(slept[:3] == [30, 60, 120] and set(slept[3:]) == {300}, f"then every 5 minutes: {slept}")
    check(sum(slept) <= 30 * 60 and "out of the 30 minutes" in lines[-1], f"it stops trying inside the 30 minutes: {lines[-1]}")

    # 4. an HTML page with HTTP 200 (a challenge some CDNs serve as 200) is still a wait
    try:
        ev.classify(200, "<html><title>Just a moment...</title></html>")
        check(False, "an HTML 200 is waited out")
    except ev.Wait as w:
        check("challenge" in str(w), f"an HTML 200 is waited out: {w}")

    server.shutdown()
    print("verify retry: " + ("all checks pass" if not bad else f"{bad} checks FAIL"))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
