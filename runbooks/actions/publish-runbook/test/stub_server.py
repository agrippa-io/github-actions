"""Stub Run Book API + token endpoint for publish-runbook tests (no network)."""
import hashlib
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

STORE = {}  # (key, version) -> sha256 of the canonical manifest + bundle
LOG = sys.argv[2]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self.reply(200, {'ok': True})

    def do_POST(self):
        form = self.rfile.read(int(self.headers.get('Content-Length', 0))).decode()
        ok = self.path == '/token' and 'grant_type=client_credentials' in form and ('scope=runbooks%3Apublish' in form or 'scope=runbooks:publish' in form)
        self.reply(200 if ok else 400, {'access_token': 'fetched-token'} if ok else {'error': 'bad'})

    def do_PUT(self):
        body = json.loads(self.rfile.read(int(self.headers.get('Content-Length', 0))))
        parts = self.path.strip('/').split('/')  # runbooks/v1/sources/<key>/versions/<v>
        with open(LOG, 'a') as log:
            log.write(json.dumps({
                'path': self.path,
                'auth': self.headers.get('Authorization'),
                'keys': sorted(body),
                'body': {k: v for k, v in body.items() if k not in ('manifest', 'bundle')},
                'manifestKey': body['manifest'].get('key'),
                'dependsOn': body['manifest'].get('dependsOn', []),
                'workflows': body['manifest'].get('workflows', []),
                'bundle': sorted(body['bundle']),
            }) + '\n')
        if self.headers.get('Authorization') not in ('Bearer good-token', 'Bearer fetched-token'):
            return self.reply(401, {'message': 'Invalid service token'})
        if parts[-3] == 'boom':
            return self.reply(500, {'message': 'boom'})
        if any('SERVER_LINT' in md for md in body['bundle'].values()):
            return self.reply(422, {'code': 'RUNBOOK_LINT_FAILED', 'details': {'ok': False, 'errors': 1, 'warnings': 0, 'issues': [
                {'rule': 'link-resolves', 'severity': 'error', 'path': ['procedures', 0, 'path'], 'message': 'link "x.md" does not resolve', 'file': 'docs/runbooks/down.md', 'line': 3}]}})
        if any('SERVER_PLAIN' in md for md in body['bundle'].values()):
            return self.reply(422, {'message': 'unprocessable'})
        key = (parts[-3], parts[-1])
        digest = hashlib.sha256(json.dumps([body['manifest'], body['bundle']], sort_keys=True).encode()).hexdigest()
        if key in STORE:
            return self.reply(200, {'outcome': 'unchanged'}) if STORE[key] == digest else self.reply(409, {'message': 'different content'})
        STORE[key] = digest
        if any('SERVER_DRIFT' in md for md in body['bundle'].values()):
            return self.reply(201, {'outcome': 'created', 'warnings': [
                {'rule': 'procedure-unused', 'severity': 'warning', 'path': ['procedures', 1, 'id'], 'message': 'procedure "spare" is not used by any alert, dependency or workflow'},
                {'rule': 'dependency-unseen', 'severity': 'warning', 'path': [], 'message': 'service "authz" is declared but was not seen', 'file': 'deploy.yaml'},
                {'rule': 'dependency-undeclared', 'severity': 'warning', 'path': ['dependsOn'], 'message': 'service "rates" was seen but is not declared'}]})
        return self.reply(201, {'outcome': 'created'})


HTTPServer(('127.0.0.1', int(sys.argv[1])), Handler).serve_forever()
