#!/usr/bin/env python3
"""Run opted-in SSH tests against a disposable loopback-only OpenSSH server."""

import argparse
import contextlib
import getpass
import os
from pathlib import Path
import queue
import shlex
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time


def delayed_subsystem():
    """Add per-response propagation, allowing multiple packets in flight."""
    packets = queue.Queue(maxsize=128)
    with subprocess.Popen(["/usr/libexec/sftp-server"], stdin=sys.stdin.buffer, stdout=subprocess.PIPE) as child:
        def read_packets():
            try:
                while header := child.stdout.read(4):
                    count, = struct.unpack(">I", header)
                    if not 0 < count <= 1_048_576:
                        raise ValueError("invalid packet size")
                    contents = child.stdout.read(count)
                    if len(contents) != count:
                        raise ValueError("truncated packet")
                    packets.put((time.monotonic() + .020, header + contents))
            finally:
                packets.put(None)

        threading.Thread(target=read_packets, daemon=True).start()
        while packet := packets.get():
            when, data = packet
            time.sleep(max(0, when - time.monotonic()))
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()
        return child.wait()


def run(args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


@contextlib.contextmanager
def process(args, **kwargs):
    with subprocess.Popen(args, **kwargs) as child:
        try:
            yield child
        finally:
            if child.poll() is None:
                child.terminate()
                try:
                    child.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()


def wait_until(available, child):
    for _ in range(60):
        if child.poll() is not None:
            raise RuntimeError(f"fixture process exited with {child.returncode}")
        if available():
            return
        time.sleep(.05)
    raise RuntimeError("fixture did not become ready")


def listened(port):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=.1):
            return True
    except OSError:
        return False


def server(root, delayed, stack):
    with socket.socket() as selected:
        selected.bind(("127.0.0.1", 0))
        port = selected.getsockname()[1]
    stem = "delayed-" if delayed else ""
    (root / f"{stem}port").write_text(str(port))
    base = root / "server"
    relay = f"{shlex.quote(sys.executable)} {shlex.quote(__file__)} --relay"
    subsystem = relay if delayed else "/usr/libexec/sftp-server"
    configuration = base / f"{stem}config"
    configuration.write_text(f"""ListenAddress 127.0.0.1
AddressFamily inet
Port {port}
HostKey {base / 'host'}
AuthorizedKeysFile {base / 'authorized'}
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
# Only this test daemon: /tmp is world-writable, the item and workspace are private.
StrictModes no
PerSourcePenalties no
PermitRootLogin no
AllowUsers {getpass.getuser()}
DisableForwarding yes
PermitUserRC no
PidFile {base / f'{stem}pid'}
LogLevel VERBOSE
Subsystem sftp {subsystem}
""")
    child = stack.enter_context(process(["/usr/sbin/sshd", "-D",
        "-E", str(base / f"{stem}log"), "-f", str(configuration)]))
    wait_until(lambda: listened(port), child)


def open_ssh_reference(root):
    base = root / "bench"
    host_key = " ".join((root / "server/host.pub").read_text().split()[:2])
    ports = {route: (root / name).read_text().strip()
             for route, name in (("local", "port"), ("delay20", "delayed-port"))}
    pinned = base / "known"
    pinned.write_text("".join(f"[127.0.0.1]:{port} {host_key}\n" for port in ports.values()))
    common = ["-F", "/dev/null", "-o", "StrictHostKeyChecking=yes",
              "-o", f"UserKnownHostsFile={pinned}", "-o", "GlobalKnownHostsFile=/dev/null",
              "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes", "-o", "ForwardAgent=no",
              "-i", str(root / "client/plain")]
    target = f"{getpass.getuser()}@127.0.0.1"

    def measure(label, number, arguments, expected=None):
        start = time.monotonic_ns()
        output = run(arguments, capture_output=True).stdout
        print(f"LOOPBACKREF {label}_ms {number} {(time.monotonic_ns() - start) / 1e6:.3f}", flush=True)
        if expected is not None and output != expected:
            raise RuntimeError("wrong command output")

    ssh = ["/usr/bin/ssh", *common, "-p", ports["local"]]
    path = base / "control"
    with process([*ssh, "-S", str(path), "-o", "ControlMaster=yes", "-N", target], stderr=subprocess.DEVNULL) as master:
        wait_until(path.exists, master)
        for attempt in range(1, 4):
            measure("command_cold", attempt, [*ssh, "-o", "ControlMaster=no", "-S", "none", target, "printf REF"], b"REF")
            run([*ssh, "-S", str(path), "-O", "check", target], capture_output=True)
            measure("command_mux", attempt, [*ssh, "-S", str(path), target, "printf REF"], b"REF")
            for route, port in ports.items():
                for size in ((10, 100) if route == "local" else (10,)):
                    source = base / f"input-{size}"
                    output = base / "reference-output"
                    remote = root / "remote/reference-file"
                    batch = base / "reference-batch"
                    args = ["/usr/bin/sftp", *common, "-q", "-P", port, "-b", str(batch), target]
                    for operation, line in (("upload", f"put {source} {remote}"),
                                            ("download", f"get {remote} {output}")):
                        batch.write_text(line + "\n")
                        measure(f"{route}_{operation}_{size}", attempt, args)
                    if output.stat().st_size != source.stat().st_size:
                        raise RuntimeError("reference transfer size mismatch")
                    output.unlink()
                    remote.unlink()


def main(benchmark, reference):
    repo = Path(__file__).resolve().parent.parent
    with tempfile.TemporaryDirectory(prefix="nodenook-loopback.", dir="/tmp") as scratch, contextlib.ExitStack() as stack:
        root = Path(scratch)
        for folder in ("server", "remote/small", "remote/many", "client", "bench"):
            (root / folder).mkdir(parents=True, mode=0o700)
        (root / "local-user").write_text(getpass.getuser())
        password = "synthetic-loopback-agent-passphrase"
        for name, phrase in (("server/host", ""), ("server/otherhost", ""),
                             ("client/plain", ""), ("client/unauthorized", ""), ("client/encrypted", password)):
            run(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", phrase, "-f", str(root / name)])
        authorized = root / "server/authorized"
        authorized.write_bytes((root / "client/plain.pub").read_bytes() + (root / "client/encrypted.pub").read_bytes())
        authorized.chmod(0o600)
        server(root, False, stack)
        if benchmark:
            server(root, True, stack)
            for folder, count in (("small", 12), ("many", 1200)):
                for index in range(count):
                    (root / "remote" / folder / f"item-{index:04}").touch()
            for size in (10, 100):
                with (root / "bench" / f"input-{size}").open("wb") as stream:
                    stream.truncate(size * 1_048_576)

        agent = root / "agent"
        child = stack.enter_context(process(["/usr/bin/ssh-agent", "-D", "-a", str(agent)],
                                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
        wait_until(agent.exists, child)
        askpass = root / "askpass-synthetic"
        askpass.write_text(f"#!/bin/sh\nprintf '%s\\n' {password}\n")
        askpass.chmod(0o700)
        environment = dict(os.environ, SSH_AUTH_SOCK=str(agent), NODENOOK_LOOPBACK_FIXTURE=scratch)
        run(["/usr/bin/ssh-add", str(root / "client/encrypted")],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            env=dict(environment, SSH_ASKPASS_REQUIRE="force", SSH_ASKPASS=str(askpass)))
        if reference:
            open_ssh_reference(root)
        filter_name = "LoopbackTransportTests" if benchmark else "authenticationPinTerminalAndCancellation"
        return subprocess.call([str(repo / "scripts/swift.sh"), "test", "--no-parallel", "--filter", filter_name],
                               cwd=repo, env=environment)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--benchmark", action="store_true", help="also run three timing samples per operation")
    parser.add_argument("--reference", action="store_true", help="time OpenSSH CLI on the same fixture")
    parser.add_argument("--relay", action="store_true", help=argparse.SUPPRESS)
    options = parser.parse_args()
    sys.exit(delayed_subsystem() if options.relay else main(options.benchmark or options.reference, options.reference))
