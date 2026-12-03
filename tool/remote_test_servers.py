"""Local FTP (2121), FTPES (2990, explicit TLS, self-signed), SFTP (2222) and
WebDAV (8088) test servers, user test / test,
for test/remote_clients_live_test.dart.

Each serves its own folder under build/remote_test_roots/<proto>, re-seeded with
tricky names (spaces, '#?%', CJK, a symlink to a folder) on every start.

    python3 -m venv /tmp/venv && /tmp/venv/bin/pip install pyftpdlib pyopenssl wsgidav cheroot asyncssh
    /tmp/venv/bin/python tool/remote_test_servers.py &
    flutter test test/remote_clients_live_test.dart --run-skipped
"""
import asyncio
import os
import shutil
import sys
import threading

import asyncssh
from cheroot import wsgi
from pyftpdlib.authorizers import DummyAuthorizer
from pyftpdlib.handlers import FTPHandler
from pyftpdlib.servers import FTPServer
from wsgidav.wsgidav_app import WsgiDAVApp

BASE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "build", "remote_test_roots")


def seed(root):
    shutil.rmtree(root, ignore_errors=True)
    os.makedirs(os.path.join(root, "docs", "sub dir"))
    os.makedirs(os.path.join(root, "中文 資料夾"))
    for rel, data in [
        ("hello.txt", b"hello\n"),
        ("docs/a#b?c%d.txt", b"odd\n"),
        ("docs/sub dir/deep.txt", b"deep\n"),
        ("中文 資料夾/檔案.txt", b"zh\n"),
    ]:
        with open(os.path.join(root, rel), "wb") as f:
            f.write(data)
    os.symlink("docs", os.path.join(root, "link-to-docs"))


def ftp():
    root = os.path.join(BASE, "ftp")
    seed(root)
    auth = DummyAuthorizer()
    auth.add_user("test", "test", root, perm="elradfmwMT")
    h = FTPHandler
    h.authorizer = auth
    h.passive_ports = range(30000, 30100)
    return FTPServer(("0.0.0.0", 2121), h)


def ftps():
    import subprocess
    from pyftpdlib.handlers import TLS_FTPHandler
    root = os.path.join(BASE, "ftps")
    seed(root)
    cert = os.path.join(BASE, "..", "ftps_cert.pem")
    if not os.path.exists(cert):
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", cert,
                        "-out", cert, "-days", "365", "-subj", "/CN=localhost"], check=True, capture_output=True)
    auth = DummyAuthorizer()
    auth.add_user("test", "test", root, perm="elradfmwMT")

    class H(TLS_FTPHandler):
        pass
    H.certfile = cert
    H.authorizer = auth
    H.tls_control_required = True
    H.tls_data_required = True
    H.passive_ports = range(30100, 30200)
    return FTPServer(("0.0.0.0", 2990), H)


def ftp_both():
    # pyftpdlib has one IO loop per process: serve both FTP servers from it
    # (two serve_forever threads corrupt each other's transfers)
    plain = ftp()
    ftps()
    plain.serve_forever()


def dav():
    root = os.path.join(BASE, "dav")
    seed(root)
    app = WsgiDAVApp({
        "provider_mapping": {"/": root},
        "simple_dc": {"user_mapping": {"*": {"test": {"password": "test"}}}},
        "http_authenticator": {"accept_basic": True, "accept_digest": False, "default_to_digest": False},
        "verbose": 1,
        "logging": {"enable": False},
    })
    wsgi.Server(("0.0.0.0", 8088), app).start()


class SSHServer(asyncssh.SSHServer):
    def begin_auth(self, username):
        return True

    def password_auth_supported(self):
        return True

    def validate_password(self, username, password):
        return username == "test" and password == "test"


async def sftp_main():
    root = os.path.join(BASE, "sftp")
    seed(root)
    key = os.path.join(BASE, "..", "ssh_host_key")
    if not os.path.exists(key):
        asyncssh.generate_private_key("ssh-ed25519").write_private_key(key)
    await asyncssh.create_server(
        SSHServer, "0.0.0.0", 2222, server_host_keys=[key],
        sftp_factory=lambda chan: asyncssh.SFTPServer(chan, chroot=root),
    )
    await asyncio.Future()


if __name__ == "__main__":
    os.makedirs(BASE, exist_ok=True)
    threading.Thread(target=ftp_both, daemon=True).start()
    threading.Thread(target=dav, daemon=True).start()
    print("servers up", flush=True)
    asyncio.run(sftp_main())
