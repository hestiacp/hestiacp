#!/usr/bin/env python3
"""Minimal Cloudflare API v4 mock for test/letsencrypt-dns.bats.

Serves the calls func/dns-api.sh makes (zone lookup, TXT record list, create
and delete) plus two test-only endpoints:
  GET  /_records          all records of all zones
  POST /_records/<zone>   add a record without checks (to seed leftovers)

Usage: cloudflare-mock.py PORT TOKEN ZONE [ZONE...]
Only requests with "Authorization: Bearer TOKEN" are accepted.
"""

import json
import sys
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

PORT = int(sys.argv[1])
TOKEN = sys.argv[2]
ZONES = {"zone-%d" % i: name for i, name in enumerate(sys.argv[3:], 1)}
RECORDS = {zone_id: [] for zone_id in ZONES}
PREFIX = "/client/v4"


def ok(result):
    return 200, {"success": True, "errors": [], "messages": [], "result": result}


def error(status, code, message):
    return status, {"success": False, "errors": [{"code": code, "message": message}], "result": None}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(length) or b"{}")

    def handle_any(self, method):
        url = urlparse(self.path)
        query = {k: v[0] for k, v in parse_qs(url.query).items()}
        parts = [p for p in url.path.split("/") if p]

        # Test-only endpoints, no authentication
        if parts[:1] == ["_records"]:
            if method == "GET":
                return self.reply(*ok(RECORDS))
            if method == "POST" and len(parts) == 2 and parts[1] in RECORDS:
                record = self.body()
                record["id"] = uuid.uuid4().hex
                RECORDS[parts[1]].append(record)
                return self.reply(*ok(record))
            return self.reply(*error(404, 7003, "Could not route"))

        if self.headers.get("Authorization") != "Bearer " + TOKEN:
            return self.reply(*error(403, 10000, "Authentication error"))
        if not url.path.startswith(PREFIX):
            return self.reply(*error(404, 7003, "Could not route"))
        parts = [p for p in url.path[len(PREFIX):].split("/") if p]

        # GET /zones?name=...
        if parts == ["zones"] and method == "GET":
            zones = [
                {"id": zone_id, "name": name, "status": "active", "name_servers": []}
                for zone_id, name in ZONES.items()
                if "name" not in query or query["name"] == name
            ]
            return self.reply(*ok(zones))

        if len(parts) >= 3 and parts[0] == "zones" and parts[2] == "dns_records":
            zone_id = parts[1]
            if zone_id not in RECORDS:
                return self.reply(*error(404, 7003, "Could not route"))
            records = RECORDS[zone_id]
            if len(parts) == 3 and method == "GET":
                found = [
                    r for r in records
                    if all(r.get(k) == query[k] for k in ("type", "name") if k in query)
                ]
                return self.reply(*ok(found))
            if len(parts) == 3 and method == "POST":
                record = self.body()
                if record.get("type") != "TXT" or not record.get("name") or not record.get("content"):
                    return self.reply(*error(400, 9000, "Invalid record"))
                if not record["name"].endswith(ZONES[zone_id]):
                    return self.reply(*error(400, 9005, "Name is outside the zone"))
                record["id"] = uuid.uuid4().hex
                records.append(record)
                return self.reply(*ok(record))
            if len(parts) == 4 and method == "DELETE":
                for record in records:
                    if record["id"] == parts[3]:
                        records.remove(record)
                        return self.reply(*ok({"id": parts[3]}))
                return self.reply(*error(404, 81044, "Record does not exist"))

        return self.reply(*error(404, 7003, "Could not route"))

    def do_GET(self):
        self.handle_any("GET")

    def do_POST(self):
        self.handle_any("POST")

    def do_DELETE(self):
        self.handle_any("DELETE")


ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
