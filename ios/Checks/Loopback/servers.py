"""Synthetic IMAP and Chat Completions servers, for a disposable iOS simulator only."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import socketserver
import ssl
import threading

HOST = '127.0.0.1'
MAIL_PORT, MODEL_PORT = 11993, 18443

def message(subject, mid, body):
    lines = ['From: Reviewer <reviewer@example.com>', f'Subject: {subject}',
             f'Message-ID: <{mid}@example.com>', 'Content-Type: text/plain; charset=UTF-8', '', body, '']
    return '\r\n'.join(lines).encode()

MAIL = [message('Unrelated invoice', 'invoice', 'UNSELECTED_FIXTURE_CANARY'),
        message('Project review slot', 'review', 'The review starts at 15:30 in Room A.')]

class IMAP(socketserver.StreamRequestHandler):
    def reply(self, text):
        self.wfile.write(text.encode() if isinstance(text, str) else text)
        self.wfile.flush()

    def handle(self):
        self.request.settimeout(10)
        self.reply('* OK synthetic IMAP ready\r\n')
        authenticated = False
        for line in self.rfile:
            tag, _, command = line.decode().strip().partition(' ')
            if command == 'CAPABILITY':
                self.reply(f'* CAPABILITY IMAP4rev1\r\n{tag} OK capability\r\n')
            elif command.startswith('LOGIN "probe-') and command.endswith('@example.com" "fixture-password"'):
                authenticated = True
                self.reply(f'{tag} OK authenticated\r\n')
            elif authenticated and command == 'EXAMINE INBOX':
                self.reply(f'* 2 EXISTS\r\n* OK [UIDVALIDITY 91] fixture\r\n{tag} OK [READ-ONLY] examined\r\n')
            elif authenticated and command == 'FETCH 1:2 (UID FLAGS INTERNALDATE BODY.PEEK[]<0.24576>)':
                for seq, data in enumerate(MAIL, start=1):
                    self.reply(f'* {seq} FETCH (BODY[]<0> {{{len(data)}}}\r\n')
                    self.reply(data)
                    # Metadata can appear after a literal in a real IMAP response.
                    flags = '\\Seen' if seq == 1 else ''
                    self.reply(f' UID {seq} FLAGS ({flags}) INTERNALDATE "{seq}-Jul-2026 12:00:00 +0000")\r\n')
                self.reply(f'{tag} OK fetched\r\n')
                print("Served bounded preview for two fixture emails.", flush=True)
            else:
                self.reply(f'{tag} NO unsupported fixture request\r\n')
                break

class Model(BaseHTTPRequestHandler):
    def log_message(self, _format, *_args):
        pass

    def do_POST(self):
        if self.path != '/v1/chat/completions' or self.headers.get('Authorization') != 'Bearer fixture-key':
            self.send_error(401)
            return
        try:
            size = int(self.headers['Content-Length'])
            if not (1 <= size <= 32_768):
                raise ValueError
            data = json.loads(self.rfile.read(size))
            assert data['model'] == 'fixture-model'
            user = data['messages'][-1]['content']
            if user == 'Synthetic connection check. No email data.':
                result = 'OK'
                print("Received synthetic connection check.", flush=True)
            else:
                mail = json.loads(user)['mail']
                assert len(mail) == 1 and mail[0]['subject'] == 'Project review slot'
                assert 'The review starts at 15:30' in mail[0]['excerpt']
                assert 'UNSELECTED_FIXTURE_CANARY' not in user
                print("Received exactly one selected email; unselected content was absent.", flush=True)
                result = json.dumps({'answer': '15:30 in Room A.', 'insufficient': False,
                                     'citations': [{'id': mail[0]['id'], 'quote': 'The review starts at 15:30'}]})
        except (AssertionError, KeyError, ValueError, TypeError, IndexError):
            self.send_error(422)
            return
        response = json.dumps({'choices': [{'message': {'content': result}}]}).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(response)))
        self.end_headers()
        self.wfile.write(response)

class MailServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cert', required=True)
    parser.add_argument('--key', required=True)
    options = parser.parse_args()
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(options.cert, options.key)
    with MailServer((HOST, MAIL_PORT), IMAP) as imap, ThreadingHTTPServer((HOST, MODEL_PORT), Model) as model:
        imap.socket = context.wrap_socket(imap.socket, server_side=True)
        model.socket = context.wrap_socket(model.socket, server_side=True)
        threading.Thread(target=imap.serve_forever, daemon=True).start()
        print('Synthetic IMAP and model are ready on loopback.', flush=True)
        model.serve_forever()
