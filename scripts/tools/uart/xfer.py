#!/usr/bin/env python3
"""Offline UART file transfer (base64 + SHA256 + dynamic --fast-baud)."""

from __future__ import annotations

import argparse
import base64
import contextlib
import errno
import hashlib
import os
import re
import select
import shlex
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import bridge  # noqa: E402

_SHA256_RE = re.compile(r"\b([0-9a-fA-F]{64})\b")


def _drain_until(sock, marker: bytes, timeout: float) -> bytes:
    buf, deadline = bytearray(), time.monotonic() + timeout
    while time.monotonic() < deadline:
        r, _, _ = select.select([sock], [], [], min(0.1, max(0.05, deadline - time.monotonic())))
        if not r:
            continue
        try:
            data = sock.recv(4096)
        except OSError as e:
            if e.errno in (errno.EAGAIN, errno.EWOULDBLOCK):
                continue
            break
        if not data:
            break
        buf.extend(data)
        if marker in buf:
            return bytes(buf)
    raise TimeoutError(f"timed out waiting for {marker!r}")


def _drain_nonblock(sock) -> None:
    while True:
        try:
            if not sock.recv(65536):
                raise RuntimeError("bridge disconnected")
        except BlockingIOError:
            return


def _send_paced(sock, data: bytes, chunk: int, baud: int) -> None:
    rate = max(1200.0, baud / 10.0) * 0.85
    for off in range(0, len(data), chunk):
        part, sent = data[off:off + chunk], 0
        while sent < len(part):
            _drain_nonblock(sock)
            try:
                n = sock.send(part[sent:])
                if n <= 0:
                    raise RuntimeError("bridge disconnected")
                sent += n
            except BlockingIOError:
                select.select([], [sock], [], 0.2)
        end = time.monotonic() + len(part) / rate
        while True:
            rem = end - time.monotonic()
            if rem <= 0:
                break
            r, _, _ = select.select([sock], [], [], min(rem, 0.02))
            if r:
                _drain_nonblock(sock)


def _find_sha256(text: str) -> str:
    m = _SHA256_RE.search(text)
    return m.group(1).lower() if m else ""


@contextlib.contextmanager
def _session(args: argparse.Namespace):
    sock, hs = bridge.rpc(args.sock, {"mode": "rw", "label": args.label, "takeover": args.takeover}, keep_open=True)
    assert sock is not None
    orig = int(hs.get("baud") or args.baud)
    active, switched = orig, False
    sock.setblocking(False)
    try:
        sock.sendall(b"PS2=; stty -echo; printf '\\n%s\\n' __UART_READY__\r\n")
        _drain_until(sock, b"\n__UART_READY__", 5.0)
        if args.fast_baud and args.fast_baud != orig:
            print(f"[{args.subcmd}] baud {orig} -> {args.fast_baud}", file=sys.stderr)
            switched = True
            sock.sendall(f"stty {args.fast_baud}\r\n".encode())
            time.sleep(0.15)
            bridge.rpc(args.sock, {"mode": "baud", "baud": args.fast_baud})
            time.sleep(0.1)
            sock.sendall(b"\r\nprintf '\\n%s\\n' __UART_BAUD_OK__\r\n")
            _drain_until(sock, b"\n__UART_BAUD_OK__", 4.0)
            active = args.fast_baud
        yield sock, active
    finally:
        with contextlib.suppress(OSError):
            sock.sendall((f"\rstty {orig} echo\r\n" if switched else "\rstty echo\r\n").encode())
            time.sleep(0.15 if switched else 0.05)
        if switched:
            with contextlib.suppress(Exception):
                bridge.rpc(args.sock, {"mode": "baud", "baud": orig})
                time.sleep(0.1)
        sock.close()


def cmd_put(args: argparse.Namespace) -> int:
    src = Path(args.local)
    if not src.is_file():
        print(f"ERROR: local file not found: {src}", file=sys.stderr)
        return 1
    raw = src.read_bytes()
    local_sha, b64 = hashlib.sha256(raw).hexdigest(), base64.encodebytes(raw)
    dst_q, tmp_q = shlex.quote(args.remote), shlex.quote(f"{args.remote}.uart_tmp")
    with _session(args) as (sock, baud):
        print(f"[put] {src} ({len(raw)} B) -> {args.remote} (@ {baud} baud)", file=sys.stderr)
        sock.sendall(f"rm -f {tmp_q} && base64 -d <<'__UART_B64_EOF__' > {tmp_q}\n".encode())
        time.sleep(0.05)
        for off in range(0, len(b64), args.chunk):
            _send_paced(sock, b64[off:off + args.chunk], args.chunk, baud)
        sock.sendall(f"__UART_B64_EOF__\nsha256sum {tmp_q}\necho __UART_PUT_DONE__\n".encode())
        resp = _drain_until(sock, b"__UART_PUT_DONE__", max(10.0, args.timeout)).decode(errors="replace")
        remote_sha = _find_sha256(resp)
        if remote_sha != local_sha:
            sock.sendall(f"rm -f {tmp_q}\r\n".encode())
            print(f"ERROR: SHA256 mismatch (local={local_sha}, remote={remote_sha or 'MISSING'})", file=sys.stderr)
            return 1
        sock.sendall(f"mv -f {tmp_q} {dst_q} && echo __UART_MV_OK__\r\n".encode())
        _drain_until(sock, b"__UART_MV_OK__", 5.0)
        print(f"[put] OK sha256={local_sha}", file=sys.stderr)
    return 0


def cmd_get(args: argparse.Namespace) -> int:
    src_q, dst = shlex.quote(args.remote), Path(args.local)
    with _session(args) as (sock, baud):
        print(f"[get] {args.remote} -> {dst} (@ {baud} baud)", file=sys.stderr)
        sock.sendall((
            f"if [ -f {src_q} ]; then echo __UART_B64_BEGIN__; base64 {src_q}; "
            f"echo __UART_B64_END__; sha256sum {src_q}; else echo __UART_B64_ERR__; fi; echo __UART_GET_DONE__\n"
        ).encode())
        resp = _drain_until(sock, b"__UART_GET_DONE__", args.timeout).decode(errors="replace")
        if "__UART_B64_ERR__" in resp:
            print(f"ERROR: remote file not found: {args.remote}", file=sys.stderr)
            return 1
        b64_part, tail = resp.split("__UART_B64_BEGIN__", 1)[1].split("__UART_B64_END__", 1)
        raw = base64.b64decode("".join(b64_part.split()), validate=True)
        local_sha, remote_sha = hashlib.sha256(raw).hexdigest(), _find_sha256(tail)
        if remote_sha and remote_sha != local_sha:
            print(f"ERROR: SHA256 mismatch (remote={remote_sha}, local={local_sha})", file=sys.stderr)
            return 1
        dst.parent.mkdir(parents=True, exist_ok=True)
        tmp = dst.with_suffix(dst.suffix + ".uart_tmp")
        tmp.write_bytes(raw)
        tmp.replace(dst)
        print(f"[get] OK {len(raw)} B sha256={local_sha}", file=sys.stderr)
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Offline UART file transfer")
    sub = parser.add_subparsers(dest="subcmd")
    for name, fn, a1, a2, d_to in (
        ("put", cmd_put, "local", "remote", 30.0),
        ("get", cmd_get, "remote", "local", 120.0),
    ):
        p = sub.add_parser(name)
        p.add_argument(a1)
        p.add_argument(a2)
        p.add_argument("--sock", default=bridge.DEFAULT_SOCK)
        p.add_argument("--baud", type=int, default=bridge.DEFAULT_BAUD)
        p.add_argument("--fast-baud", type=int, default=0)
        p.add_argument("--timeout", type=float, default=d_to)
        p.add_argument("--label", default=f"{name}-{os.getpid()}")
        p.add_argument("--takeover", action="store_true")
        if name == "put":
            p.add_argument("--chunk", type=int, default=512)
        p.set_defaults(func=fn)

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
