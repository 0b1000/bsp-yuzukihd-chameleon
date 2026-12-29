#!/usr/bin/env python3
"""Multi-viewer, single-writer UART bridge over a Unix domain socket."""

from __future__ import annotations

import argparse
import contextlib
import errno
import json
import os
import select
import signal
import socket
import sys
import termios
import time
import tty
from pathlib import Path

try:
    import serial
except ImportError:
    print("ERROR: pyserial is required (apt install python3-serial).", file=sys.stderr)
    raise SystemExit(1)

ROOT_DIR = Path(__file__).resolve().parents[3]
OUT_DIR = Path(os.environ.get("OUT_DIR", str(ROOT_DIR / "out")))
DEFAULT_PORT = os.environ.get("UART_PORT") or next(
    (p for p in ("/dev/ttyACM0", "/dev/ttyUSB0") if os.path.exists(p)), "/dev/ttyACM0"
)
DEFAULT_BAUD = int(os.environ.get("UART_BAUD", "115200"))
DEFAULT_SOCK = os.environ.get("UART_SOCK", str(OUT_DIR / "uart.sock"))
DEFAULT_LOG = os.environ.get("UART_LOG", str(OUT_DIR / "uart.log"))


def send_json(sock: socket.socket, obj: dict) -> None:
    sock.sendall((json.dumps(obj) + "\n").encode())


def rpc(sock_path: str, req: dict, keep_open: bool = False) -> tuple[socket.socket | None, dict]:
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.connect(sock_path)
    try:
        send_json(sock, req)
        buf = b""
        while b"\n" not in buf:
            chunk = sock.recv(4096)
            if not chunk:
                raise RuntimeError("bridge closed connection")
            buf += chunk
        line, rest = buf.split(b"\n", 1)
        info = json.loads(line.decode())
        if not info.get("ok"):
            holder = info.get("holder")
            raise RuntimeError(info.get("error", "rejected") + (f" (held by {holder})" if holder else ""))
        if rest:
            sys.stdout.buffer.write(rest)
            sys.stdout.buffer.flush()
        if keep_open:
            return sock, info
        sock.close()
        return None, info
    except Exception:
        sock.close()
        raise


def cmd_serve(args: argparse.Namespace) -> int:
    for path in (args.sock, args.log):
        os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    if os.path.exists(args.sock):
        os.unlink(args.sock)

    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(args.sock)
    os.chmod(args.sock, 0o660)
    srv.listen(32)
    srv.setblocking(False)
    logf = open(args.log, "ab" if args.append else "wb", buffering=0)

    ser: serial.Serial | None = None
    cur_baud, next_retry, next_cid, running = args.baud, 0.0, 1, True
    clients: dict[int, tuple[socket.socket, str, str, bytes]] = {}
    writer_fd: int | None = None

    def stop(_s, _f):
        nonlocal running
        running = False

    signal.signal(signal.SIGINT, stop)
    signal.signal(signal.SIGTERM, stop)

    def drop(fd: int) -> None:
        nonlocal writer_fd
        entry = clients.pop(fd, None)
        if entry:
            if writer_fd == fd:
                writer_fd = None
            with contextlib.suppress(OSError):
                entry[0].close()

    def close_ser() -> None:
        nonlocal ser, next_retry
        if ser is not None:
            with contextlib.suppress(OSError):
                ser.close()
        ser, next_retry = None, time.monotonic() + 1.0

    def handle_handshake(fd: int) -> None:
        nonlocal writer_fd, cur_baud
        csock, _, label, buf = clients[fd]
        if b"\n" not in buf:
            return
        line, rest = buf.split(b"\n", 1)
        try:
            req = json.loads(line.decode())
        except Exception:
            with contextlib.suppress(OSError):
                send_json(csock, {"ok": False, "error": "invalid handshake"})
            return drop(fd)

        mode = req.get("mode", "ro")
        label = str(req.get("label") or label)
        if mode == "ro":
            clients[fd] = (csock, "ro", label, b"")
            send_json(csock, {"ok": True, "mode": "ro", "baud": cur_baud,
                              "writer": clients[writer_fd][2] if writer_fd in clients else None})
        elif mode == "baud":
            new_baud = int(req.get("baud", 0))
            if new_baud <= 0 or ser is None:
                send_json(csock, {"ok": False, "error": "invalid baud or disconnected"})
            else:
                prev = cur_baud
                try:
                    ser.flush()
                    ser.baudrate = new_baud
                    cur_baud = new_baud
                    print(f"[bridge] baud {prev} -> {new_baud}", flush=True)
                    send_json(csock, {"ok": True, "baud": new_baud, "prev_baud": prev})
                except (serial.SerialException, ValueError, OSError) as e:
                    send_json(csock, {"ok": False, "error": str(e)})
            drop(fd)
        elif mode == "rw":
            if writer_fd is not None and writer_fd != fd and not req.get("takeover"):
                send_json(csock, {"ok": False, "error": "writer busy",
                                  "holder": clients[writer_fd][2] if writer_fd in clients else "unknown"})
                return drop(fd)
            if writer_fd in clients and writer_fd != fd:
                osock, _, olabel, obuf = clients[writer_fd]
                clients[writer_fd] = (osock, "ro", olabel, obuf)
            writer_fd = fd
            clients[fd] = (csock, "rw", label, b"")
            send_json(csock, {"ok": True, "mode": "rw", "label": label, "baud": cur_baud})
            if rest and ser is not None:
                with contextlib.suppress(serial.SerialException):
                    ser.write(rest)
                    ser.flush()
        else:
            send_json(csock, {"ok": False, "error": f"unknown mode: {mode}"})
            drop(fd)

    print(f"UART bridge serving {args.port}@{cur_baud} | sock={args.sock} | log={args.log}", flush=True)
    try:
        while running:
            if ser is None and time.monotonic() >= next_retry:
                try:
                    ser = serial.Serial(args.port, cur_baud, timeout=0, write_timeout=1.0)
                    print(f"[bridge] connected to {args.port}@{cur_baud}", flush=True)
                except serial.SerialException as e:
                    next_retry = time.monotonic() + 1.0
                    print(f"[bridge] waiting for {args.port}: {e}", file=sys.stderr, flush=True)

            rlist = [srv.fileno(), *clients.keys(), *([ser.fileno()] if ser is not None else [])]
            try:
                readable, _, _ = select.select(rlist, [], [], 0.1)
            except (InterruptedError, ValueError):
                continue

            if srv.fileno() in readable:
                with contextlib.suppress(OSError):
                    csock, _ = srv.accept()
                    csock.setblocking(False)
                    clients[csock.fileno()] = (csock, "handshake", f"client-{next_cid}", b"")
                    next_cid += 1

            if ser is not None and ser.fileno() in readable:
                try:
                    data = ser.read(4096)
                    if data:
                        logf.write(data)
                        for fd in [k for k, v in clients.items() if v[1] in ("ro", "rw")]:
                            try:
                                clients[fd][0].sendall(data)
                            except OSError:
                                drop(fd)
                except serial.SerialException as e:
                    print(f"[bridge] serial disconnected: {e}", file=sys.stderr, flush=True)
                    close_ser()

            for fd in list(clients.keys()):
                if fd not in readable or fd not in clients:
                    continue
                csock, mode, label, buf = clients[fd]
                try:
                    chunk = csock.recv(4096)
                except OSError as e:
                    if e.errno in (errno.EAGAIN, errno.EWOULDBLOCK):
                        continue
                    drop(fd)
                    continue
                if not chunk:
                    drop(fd)
                elif mode == "handshake":
                    if len(buf) + len(chunk) > 4096:
                        drop(fd)
                    else:
                        clients[fd] = (csock, mode, label, buf + chunk)
                        handle_handshake(fd)
                elif mode == "rw" and fd == writer_fd and ser is not None:
                    try:
                        ser.write(chunk)
                        ser.flush()
                    except serial.SerialException as e:
                        print(f"[bridge] serial write failed: {e}", file=sys.stderr, flush=True)
                        close_ser()
    finally:
        for fd in list(clients.keys()):
            drop(fd)
        close_ser()
        logf.close()
        srv.close()
        if os.path.exists(args.sock):
            os.unlink(args.sock)
    return 0


def cmd_watch(args: argparse.Namespace) -> int:
    sock, _ = rpc(args.sock, {"mode": "ro", "label": args.label}, keep_open=True)
    assert sock is not None
    print(f"[watch] attached read-only to {args.sock} (Ctrl-C to exit)", file=sys.stderr)
    with contextlib.suppress(KeyboardInterrupt):
        while data := sock.recv(4096):
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()
    sock.close()
    return 0


def cmd_shell(args: argparse.Namespace) -> int:
    sock, _ = rpc(args.sock, {"mode": "rw", "label": args.label, "takeover": args.takeover}, keep_open=True)
    assert sock is not None
    print(f"[shell] acquired RW lock as '{args.label}' (Ctrl-] to quit)", file=sys.stderr)
    in_fd = sys.stdin.fileno()
    old = termios.tcgetattr(in_fd) if os.isatty(in_fd) else None
    if old is not None:
        tty.setraw(in_fd)
    try:
        while True:
            r, _, _ = select.select([sock, in_fd], [], [], 0.2)
            if sock in r:
                data = sock.recv(4096)
                if not data:
                    break
                sys.stdout.buffer.write(data)
                sys.stdout.buffer.flush()
            if in_fd in r:
                ch = os.read(in_fd, 4096)
                if not ch or b"\x1d" in ch:
                    break
                sock.sendall(ch)
    except KeyboardInterrupt:
        pass
    finally:
        if old is not None:
            termios.tcsetattr(in_fd, termios.TCSADRAIN, old)
        sock.close()
        print("\r\n[shell] released RW lock", file=sys.stderr)
    return 0


def cmd_send(args: argparse.Namespace) -> int:
    sock, _ = rpc(args.sock, {"mode": "rw", "label": args.label, "takeover": args.takeover}, keep_open=True)
    assert sock is not None
    sock.setblocking(False)
    sock.sendall((args.command + ("" if args.raw else "\r\n")).encode())
    expect, out, deadline = (args.expect.encode() if args.expect else None), b"", time.monotonic() + args.wait
    try:
        while time.monotonic() < deadline:
            r, _, _ = select.select([sock], [], [], min(0.1, max(0.05, deadline - time.monotonic())))
            if not r:
                continue
            with contextlib.suppress(BlockingIOError):
                data = sock.recv(4096)
                if not data:
                    break
                out += data
                sys.stdout.buffer.write(data)
                sys.stdout.buffer.flush()
                if expect and expect in out:
                    break
    finally:
        sock.close()
    return 0


def cmd_baud(args: argparse.Namespace) -> int:
    _, info = rpc(args.sock, {"mode": "baud", "baud": args.baud})
    print(f"[baud] {info.get('prev_baud')} -> {info.get('baud')}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Multi-viewer, single-writer UART bridge")
    sub = parser.add_subparsers(dest="subcmd")

    def add_rw(p: argparse.ArgumentParser, prefix: str) -> None:
        p.add_argument("--sock", default=DEFAULT_SOCK)
        p.add_argument("--label", default=f"{prefix}-{os.getpid()}")
        p.add_argument("--takeover", action="store_true")

    p = sub.add_parser("serve", help="Run UART bridge daemon")
    p.add_argument("--port", default=DEFAULT_PORT)
    p.add_argument("--baud", type=int, default=DEFAULT_BAUD)
    p.add_argument("--sock", default=DEFAULT_SOCK)
    p.add_argument("--log", default=DEFAULT_LOG)
    p.add_argument("--append", action="store_true")
    p.set_defaults(func=cmd_serve)

    p = sub.add_parser("watch", help="Read-only viewer")
    p.add_argument("--sock", default=DEFAULT_SOCK)
    p.add_argument("--label", default=f"watch-{os.getpid()}")
    p.set_defaults(func=cmd_watch)

    p = sub.add_parser("shell", help="Interactive RW writer (Ctrl-] to quit)")
    add_rw(p, "shell")
    p.set_defaults(func=cmd_shell)

    p = sub.add_parser("send", help="One-shot command sender")
    p.add_argument("command")
    add_rw(p, "send")
    p.add_argument("--wait", type=float, default=2.0)
    p.add_argument("--expect", default="")
    p.add_argument("--raw", action="store_true")
    p.set_defaults(func=cmd_send)

    p = sub.add_parser("baud", help="Switch bridge host serial baud rate")
    p.add_argument("baud", type=int)
    p.add_argument("--sock", default=DEFAULT_SOCK)
    p.set_defaults(func=cmd_baud)

    args = parser.parse_args()
    if not args.subcmd:
        parser.print_help()
        return 1
    try:
        return args.func(args)
    except Exception as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
