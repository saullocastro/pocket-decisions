#!/usr/bin/env python3
"""An SSH server for the tests, with the real helper behind it.

    python3 test/fixtures/server.py HOME_DIR

Listens on 127.0.0.1 on a free port and prints "PORT <n>". Lets in the keys
in HOME_DIR/keys (read at each login), and adds a line to HOME_DIR/logins for
each that is tried. Whatever command is asked for, it runs
the helper's `app`, with HOME_DIR as the home folder, as sshd does for a key
limited to one command. While HOME_DIR/<name> exists:

    nohelper   says that there is no such command
    strict     allows no second key, and hangs up at the first
    noise      a login script prints something first
    slow       takes 3 seconds more to answer
    drip       says something every second, 4 times, before it does
    deaf       takes the request and hangs up without a reply, once
"""
import asyncio
import os
import sys

import asyncssh

HOME = os.path.realpath(sys.argv[1])
HELPER = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "helper", "pocket_decisions.py")


def there(name):
    return os.path.exists(os.path.join(HOME, name))


class Server(asyncssh.SSHServer):
    def connection_made(self, conn):
        self.conn = conn

    def begin_auth(self, username):
        with open(os.path.join(HOME, "logins"), "a") as f:
            f.write("login\n")
        return True

    def public_key_auth_supported(self):
        return True

    def validate_public_key(self, username, key):
        if there("strict"):
            raise asyncssh.DisconnectError(asyncssh.DISC_PROTOCOL_ERROR, "Too many authentication failures")
        if not there("keys"):
            return False
        with open(os.path.join(HOME, "keys")) as f:
            return key.export_public_key().split()[1].decode() in f.read()


async def run(process):
    if there("nohelper"):
        process.stderr.write(b"sh: pocket-decisions: No such file or directory\n")
        return process.exit(127)
    request = await process.stdin.read()
    helper = await asyncio.create_subprocess_exec(
        sys.executable, HELPER, "app", stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
        env={"HOME": HOME, "PATH": os.path.join(HOME, "bin") + ":" + os.environ["PATH"]}, cwd=HOME)
    out, _ = await helper.communicate(request)
    if there("slow"):
        await asyncio.sleep(3)
    for i in range(4 if there("drip") else 0):
        process.stdout.write(b"Still busy\n")
        await asyncio.sleep(1)
    if there("deaf"):
        os.unlink(os.path.join(HOME, "deaf"))
        return process.get_extra_info("connection").abort()
    if there("noise"):
        process.stdout.write(b"Welcome to the cluster\n")
    process.stdout.write(out)
    process.exit(helper.returncode)


async def main():
    server = await asyncssh.create_server(
        Server, "127.0.0.1", 0, server_host_keys=[asyncssh.generate_private_key("ssh-ed25519")],
        process_factory=run, encoding=None)
    print("PORT", server.get_port(), flush=True)
    await asyncio.Event().wait()


asyncio.run(main())
