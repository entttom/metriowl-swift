#!/usr/bin/env python3
"""A small local stand-in for the MetriOwl server's support protocol (docs/SUPPORT_PROTOCOL.md).

For trying the example app and the SDK without a MetriOwl server: it keeps everything in memory, answers the endpoints
under /api/v0/support and accepts events under /api/v0/events. Not for production, no limits, no security.

    python3 server.py [--port 8765]

Control endpoints for the person testing (they are not part of the protocol):
    POST /__admin/reply         {"text": "..."}              the team answers the newest conversation
    POST /__admin/resolve                                    marks the newest conversation as resolved
    POST /__admin/announcement  {"title","body","cta_label","cta_url"}   publishes an announcement
    GET  /__admin/log                                        every request received (method, path, headers of interest, body size)
    GET  /__admin/uploads                                    the pictures received (size, whether JPEG metadata is present)
"""
import argparse, os, base64, hashlib, json, re, secrets, threading, uuid
from datetime import datetime, timezone
from email import policy
from email.parser import BytesParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOCK = threading.Lock()
STATE = {"secret": None, "installation": None, "conversations": [], "announcements": [], "receipts": [], "shown": set(),
         "push": None, "log": [], "uploads": {}, "version": 1}


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f") + "Z"


def jpeg_has_metadata(data: bytes) -> bool:
    # APP1 (EXIF/XMP) or COM segments before the image data
    i = 2
    while i + 4 < len(data) and data[0:2] == b"\xff\xd8":
        if data[i] != 0xFF:
            break
        marker = data[i + 1]
        if marker == 0xFE:
            return True
        if marker == 0xE1:
            seg = data[i + 4:i + 2 + int.from_bytes(data[i + 2:i + 4], "big")]
            # ImageIO always writes a tiny Exif block with colour space and pixel size; that is no personal data.
            # GPS (0x8825), Make (0x010F), Model (0x0110), DateTime (0x0132), XMP or a MakerNote are.
            if seg.startswith(b"http://ns.adobe.com") or any(tag in seg for tag in (b"\x88\x25", b"\x01\x0f", b"\x01\x10", b"\x01\x32")):
                return True
        if marker == 0xDA:
            break
        i += 2 + int.from_bytes(data[i + 2:i + 4], "big")
    return False


def unread(conv):
    return sum(1 for m in conv["messages"] if m["author"] == "team" and not m.get("read"))


def conv_json(conv, detail=True):
    out = {k: conv[k] for k in ("id", "category", "subject", "status", "rating", "created_at", "last_message_at")}
    out["unread"] = unread(conv)
    if detail:
        out["messages"] = [{k: m[k] for k in ("id", "author", "body", "created_at", "attachments")} for m in conv["messages"]]
    else:
        out["preview"] = (conv["messages"][-1]["body"] if conv["messages"] else "")[:140]
    return out


def state_json():
    convs = [c for c in STATE["conversations"] if unread(c) > 0]
    due = [a for a in STATE["announcements"] if a["id"] not in STATE["shown"]][:1]
    return {
        "unread": sum(unread(c) for c in STATE["conversations"]),
        "conversations": [{"id": c["id"], "subject": c["subject"], "category": c["category"], "status": c["status"], "unread": unread(c),
                           "preview": [m for m in c["messages"] if m["author"] == "team"][-1]["body"][:140],
                           "last_team_message_at": [m for m in c["messages"] if m["author"] == "team"][-1]["created_at"]}
                          for c in convs[:10]],
        "expected_response": "few_hours",
        "expected_response_text": "Wir antworten in der Regel innerhalb weniger Stunden.",
        "away_text": None,
        "settings": {"shake_enabled": True, "screenshot_enabled": True, "crash_prompt_enabled": True},
        "announcements": due,
    }


def etag_for(obj):
    return '"' + base64.urlsafe_b64encode(hashlib.sha256(json.dumps(obj, sort_keys=True).encode()).digest())[:22].decode() + '"'


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def reply(self, status, body=None, headers=None, raw=None, ctype="application/json; charset=utf-8"):
        data = raw if raw is not None else (json.dumps(body).encode() if body is not None else b"")
        self.send_response(status)
        self.send_header("Cache-Control", "no-store")
        if data or status not in (204, 304):
            self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def error(self, status, code, detail):
        self.reply(status, {"error": code, "detail": detail})

    def body_bytes(self):
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n) if n else b""

    def do_GET(self): self.route()
    def do_POST(self): self.route()
    def do_PUT(self): self.route()
    def do_DELETE(self): self.route()

    def route(self):
        path = self.path.split("?")[0]
        raw = self.body_bytes()
        with LOCK:
            STATE["log"].append({"method": self.command, "path": path, "bytes": len(raw),
                                 "idempotency_key": self.headers.get("Idempotency-Key"), "if_none_match": self.headers.get("If-None-Match"),
                                 "accept_language": self.headers.get("Accept-Language"), "content_type": self.headers.get("Content-Type"),
                                 "body": raw[:300].decode("utf8", "replace") if (self.headers.get("Content-Type") or "").startswith("application/json") else None})
            try:
                self.dispatch(path, raw)
            except Exception as exc:  # noqa
                self.error(500, "internal_error", str(exc))

    def dispatch(self, path, raw):
        if path.startswith("/__admin/"):
            return self.admin(path, raw)
        if path == "/api/v0/events" or path == "/api/v0/error":
            return self.reply(202, {})
        if not path.startswith("/api/v0/support"):
            return self.error(404, "not_found", "Not found")
        sub = path[len("/api/v0/support"):]
        if not self.headers.get("App-Key"):
            return self.error(401, "missing_app_key", "App-Key header is missing.")
        if sub == "/register" and self.command == "POST":
            body = json.loads(raw or b"{}")
            STATE["secret"] = secrets.token_urlsafe(24)
            STATE["installation"] = body.get("installation_id")
            return self.reply(201, {"installation_id": STATE["installation"], "secret": STATE["secret"]})
        if not STATE["secret"] or self.headers.get("X-Installation-Secret") != STATE["secret"] or self.headers.get("X-Installation-Id") != STATE["installation"]:
            return self.error(401, "invalid_installation", "Unknown installation.")
        if sub == "/state" and self.command == "GET":
            s = state_json()
            tag = etag_for(s)
            if self.headers.get("If-None-Match") == tag:
                return self.reply(304, headers={"ETag": tag})
            return self.reply(200, s, headers={"ETag": tag})
        if sub == "/conversations" and self.command == "GET":
            convs = sorted(STATE["conversations"], key=lambda c: c["last_message_at"], reverse=True)
            return self.reply(200, {"conversations": [conv_json(c, False) for c in convs]})
        if sub == "/conversations" and self.command == "POST":
            return self.create_conversation(raw)
        m = re.fullmatch(r"/conversations/([^/]+)(?:/(messages|read|rating))?", sub)
        if m:
            conv = next((c for c in STATE["conversations"] if c["id"] == m.group(1)), None)
            if not conv:
                return self.error(404, "not_found", "Not found.")
            action = m.group(2)
            if action is None and self.command == "GET":
                return self.reply(200, conv_json(conv))
            if action == "messages" and self.command == "POST":
                return self.add_message(conv, raw)
            if action == "read":
                for msg in conv["messages"]:
                    msg["read"] = True
                return self.reply(200, {"id": conv["id"], "unread": 0})
            if action == "rating":
                body = json.loads(raw or b"{}")
                if conv["status"] != "resolved":
                    return self.error(409, "rating_not_allowed", "Only a resolved conversation can be rated.")
                conv["rating"] = body.get("rating")
                return self.reply(200, {"id": conv["id"], "rating": conv["rating"]})
        m = re.fullmatch(r"/attachments/([^/]+)", sub)
        if m and m.group(1) in STATE["uploads"]:
            up = STATE["uploads"][m.group(1)]
            return self.reply(200, raw=up["data"], ctype=up["content_type"])
        m = re.fullmatch(r"/announcements/([^/]+)/receipt", sub)
        if m and self.command == "POST":
            kind = json.loads(raw or b"{}").get("kind")
            first = (m.group(1), kind) not in [(r["id"], r["kind"]) for r in STATE["receipts"]]
            STATE["receipts"].append({"id": m.group(1), "kind": kind, "at": now()})
            STATE["shown"].add(m.group(1))
            return self.reply(200, {"id": m.group(1), "kind": kind, "recorded": first})
        if sub == "/push-token":
            if self.command == "PUT":
                body = json.loads(raw or b"{}")
                STATE["push"] = body
                return self.reply(200, {"provider": body.get("provider"), "environment": body.get("environment", "production"), "announcements": bool(body.get("announcements"))})
            if self.command == "DELETE":
                STATE["push"] = None
                return self.reply(204)
        if sub == "/installation" and self.command == "DELETE":
            STATE["secret"] = None
            STATE["conversations"].clear()
            return self.reply(204)
        return self.error(404, "not_found", "Not found.")

    def parse_message(self, raw):
        ctype = self.headers.get("Content-Type") or ""
        files = []
        if ctype.startswith("multipart/form-data"):
            msg = BytesParser(policy=policy.default).parsebytes(b"Content-Type: " + ctype.encode() + b"\r\n\r\n" + raw)
            fields = {}
            for part in msg.iter_parts():
                name = part.get_param("name", header="content-disposition")
                if part.get_filename():
                    files.append((part.get_content_type(), part.get_payload(decode=True)))
                else:
                    fields[name] = part.get_content()
            return fields, files
        return json.loads(raw or b"{}"), files

    def make_message(self, author, fields, files):
        atts = []
        for ctype, data in files:
            att_id = str(uuid.uuid4())
            if os.environ.get("MOCK_DUMP_DIR"):
                open(os.path.join(os.environ["MOCK_DUMP_DIR"], att_id + ".bin"), "wb").write(data)
            STATE["uploads"][att_id] = {"data": data, "content_type": ctype, "bytes": len(data), "has_metadata": jpeg_has_metadata(data) if ctype == "image/jpeg" else None}
            atts.append({"id": att_id, "content_type": ctype, "bytes": len(data), "width": None, "height": None, "url": f"/api/v0/support/attachments/{att_id}"})
        return {"id": str(uuid.uuid4()), "author": author, "body": (fields.get("body") or "").strip(), "created_at": now(), "attachments": atts}

    def create_conversation(self, raw):
        key = self.headers.get("Idempotency-Key")
        for c in STATE["conversations"]:
            if key and c.get("key") == key:
                return self.reply(200, conv_json(c))
        fields, files = self.parse_message(raw)
        if fields.get("category") not in ("problem", "bug", "idea", "question"):
            return self.error(422, "invalid_category", "Unknown category.")
        if not (fields.get("body") or "").strip() and not files:
            return self.error(422, "message_required", "Write a message or add a picture.")
        t = now()
        conv = {"id": str(uuid.uuid4()), "category": fields["category"], "subject": fields.get("subject") or None, "status": "open", "rating": None,
                "created_at": t, "last_message_at": t, "key": key, "messages": [self.make_message("user", fields, files)],
                "diagnostics": {"consent": str(fields.get("diagnostics_consent")), "session_id": fields.get("session_id"), "app_version": fields.get("app_version")}}
        STATE["conversations"].append(conv)
        STATE["log"][-1]["created"] = conv["diagnostics"]
        return self.reply(201, conv_json(conv))

    def add_message(self, conv, raw):
        key = self.headers.get("Idempotency-Key")
        for m in conv["messages"]:
            if key and m.get("key") == key:
                return self.reply(200, {**{k: m[k] for k in ("id", "author", "body", "created_at", "attachments")}, "conversation_id": conv["id"], "conversation_status": conv["status"]})
        fields, files = self.parse_message(raw)
        if not (fields.get("body") or "").strip() and not files:
            return self.error(422, "message_required", "Write a message or add a picture.")
        msg = self.make_message("user", fields, files)
        msg["key"] = key
        conv["messages"].append(msg)
        conv["last_message_at"] = msg["created_at"]
        conv["status"] = "open"
        return self.reply(201, {**{k: msg[k] for k in ("id", "author", "body", "created_at", "attachments")}, "conversation_id": conv["id"], "conversation_status": "open"})

    def admin(self, path, raw):
        body = json.loads(raw) if raw else {}
        if path == "/__admin/reply":
            conv = sorted(STATE["conversations"], key=lambda c: c["created_at"])[-1]
            msg = {"id": str(uuid.uuid4()), "author": "team", "body": body.get("text", "We are looking into it."), "created_at": now(), "attachments": []}
            conv["messages"].append(msg)
            conv["last_message_at"] = msg["created_at"]
            conv["status"] = "waiting_for_user"
            return self.reply(200, {"ok": True, "conversation": conv["id"]})
        if path == "/__admin/resolve":
            conv = sorted(STATE["conversations"], key=lambda c: c["created_at"])[-1]
            conv["status"] = "resolved"
            return self.reply(200, {"ok": True})
        if path == "/__admin/announcement":
            STATE["announcements"].append({"id": str(uuid.uuid4()), "language": "de", "title": body.get("title", "News"), "body": body.get("body", ""),
                                           "image_path": None, "cta": ({"label": body["cta_label"], "url": body["cta_url"]} if body.get("cta_label") else None), "published_at": now()})
            return self.reply(200, {"ok": True})
        if path == "/__admin/log":
            return self.reply(200, {"log": STATE["log"], "receipts": STATE["receipts"], "push": STATE["push"]})
        if path == "/__admin/uploads":
            return self.reply(200, {k: {x: v[x] for x in ("content_type", "bytes", "has_metadata")} for k, v in STATE["uploads"].items()})
        return self.error(404, "not_found", "Unknown admin path.")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=8765)
    args = ap.parse_args()
    print(f"MetriOwl support mock on http://localhost:{args.port}")
    ThreadingHTTPServer(("127.0.0.1", args.port), Handler).serve_forever()
