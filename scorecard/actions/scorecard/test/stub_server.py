"""Stub node-service-ci for the score card action tests.

usage: stub_server.py <port> <log-file>

Base paths pick the behaviour:
  /ok      GET /health 200; POST /v1/scorecards 201 the first time for a sha, 200 after
  /sick    GET /health 503
  /refuse  GET /health 200; POST /v1/scorecards 422
Every request is appended to the log as one JSON line.
"""
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT, LOG = int(sys.argv[1]), sys.argv[2]
seen = set()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, status, body=None):
        data = json.dumps(body if body is not None else {}).encode()
        self.send_response(status)
        self.send_header('content-type', 'application/json')
        self.send_header('content-length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def record(self, body=None):
        with open(LOG, 'a') as f:
            f.write(json.dumps({'method': self.command, 'path': self.path, 'auth': self.headers.get('authorization'), 'body': body}) + '\n')

    def do_GET(self):
        self.record()
        if self.path == '/sick/health':
            return self.reply(503)
        return self.reply(200, {'ok': True}) if self.path.endswith('/health') else self.reply(404)

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get('content-length', 0)))
        body = json.loads(raw or b'{}')
        self.record(body)
        if self.path == '/refuse/v1/scorecards':
            return self.reply(422, {'error': 'unprocessable'})
        if self.path == '/ok/v1/scorecards':
            key = body.get('sha')
            first = key not in seen
            seen.add(key)
            return self.reply(201 if first else 200)
        return self.reply(404)


HTTPServer(('127.0.0.1', PORT), Handler).serve_forever()
