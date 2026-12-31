"""Drives a rendered agent-launch without a listening socket, which macOS
sandboxes often refuse.

Usage: agent_launch_request.py <agent-launch> <role> <root> <cwd> <name> [args...]

Hands one request to the launcher's handler over a socket pair, encoded as
agent-request does, and prints the reply: stdout to stdout, stderr to stderr,
with the reply's status as exit status. RAW replaces the encoded request.
ENDED=1 also waits for the end of the session, whose nono name SESSION_NAME
gives, and runs what follows it.
"""

import importlib.machinery
import importlib.util
import os
import socket
import sys
import threading

sys.dont_write_bytecode = True


def load(path):
    loader = importlib.machinery.SourceFileLoader("agent_launch", path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader("agent_launch", loader))
    loader.exec_module(module)
    return module


def main_without_socket(path):
    """The launcher's own main, except that it never listens for requests."""
    module = load(path)

    def listen(session):
        session.server = socket.socket(socket.AF_UNIX)

    module.Session.listen = listen
    try:
        sys.exit(module.main(sys.argv[1:]))
    except module.Refused as refused:
        print(f"agent: {refused}", file=sys.stderr)
        sys.exit(1)


def main():
    path, role, root, cwd, name, *args = sys.argv[1:]
    session = load(path).Session(role, root, workers=os.environ.get("WORKERS", "1") == "1")
    ours, theirs = socket.socketpair()
    server = threading.Thread(target=session.handle, args=(theirs,))
    server.start()
    fields = [os.fsencode(a) for a in (cwd, name, *args)]
    if "RAW" in os.environ:
        ours.sendall(os.environ["RAW"].encode())
    else:
        ours.sendall(b"%d\n" % len(fields) + b"".join(b"%d\n%s" % (len(f), f) for f in fields))
    try:
        ours.shutdown(socket.SHUT_WR)
    except OSError:
        pass  # The launcher has already replied and hung up. The reply is still there.
    reply = b""
    while chunk := ours.recv(65536):
        reply += chunk
    server.join()
    status, size, rest = reply.split(b"\n", 2)
    sys.stdout.buffer.write(rest[: int(size)])
    sys.stdout.flush()
    sys.stderr.buffer.write(rest[int(size) :])
    sys.stderr.flush()
    if os.environ.get("ENDED"):
        session.name = os.environ.get("SESSION_NAME", session.name)
        session.wait(None, 0)
        session.after_exit()
    sys.exit(int(status))


if __name__ == "__main__":
    main()
