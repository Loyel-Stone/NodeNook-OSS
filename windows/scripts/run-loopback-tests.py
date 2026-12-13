#!/usr/bin/env python3
"""Start disposable loopback OpenSSH servers (direct + 20ms delayed SFTP) and an isolated ssh-agent,
then execute the .NET NodeNook.Tests loopback integration and benchmark suite."""
import contextlib
import getpass
import os
from pathlib import Path
import shlex
import socket
import subprocess
import sys
import tempfile
import time

REPO = Path(__file__).resolve().parent.parent
RELAY_SCRIPT = REPO / "scripts" / "ssh-loopback.py"
DOTNET = os.environ.get("DOTNET_BIN", "/opt/homebrew/opt/dotnet@10/bin/dotnet")


def run(args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


@contextlib.contextmanager
def managed_process(args, **kwargs):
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


def wait_port(port, child):
    for _ in range(80):
        if child.poll() is not None:
            raise RuntimeError(f"sshd exited early with {child.returncode}")
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.1):
                return
        except OSError:
            time.sleep(0.05)
    raise RuntimeError(f"Port {port} did not open in time")


def start_sshd(root: Path, delayed: bool, stack: contextlib.ExitStack):
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    stem = "delayed-" if delayed else ""
    (root / f"{stem}port").write_text(str(port))
    base = root / "server"
    relay = f"{shlex.quote(sys.executable)} {shlex.quote(str(RELAY_SCRIPT))} --relay"
    subsystem = relay if delayed else "/usr/libexec/sftp-server"
    cfg = base / f"{stem}config"
    cfg.write_text(f"""ListenAddress 127.0.0.1
AddressFamily inet
Port {port}
HostKey {base / 'host'}
AuthorizedKeysFile {base / 'authorized'}
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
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
    child = stack.enter_context(managed_process(["/usr/sbin/sshd", "-D", "-E", str(base / f"{stem}log"), "-f", str(cfg)]))
    wait_port(port, child)
    return port


def main():
    with tempfile.TemporaryDirectory(prefix="nodenook-win-loopback-") as tmp:
        root = Path(tmp)
        (root / "server").mkdir(mode=0o700)
        (root / "client").mkdir(mode=0o700)

        # Generate host key, plain client key, and encrypted agent client key
        run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(root / "server" / "host")])
        run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(root / "client" / "plain")])
        run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "agent-pass-1234", "-f", str(root / "client" / "agent")])
        os.chmod(root / "client" / "plain", 0o600)
        os.chmod(root / "client" / "agent", 0o600)

        auth_keys = (root / "client" / "plain.pub").read_text() + (root / "client" / "agent.pub").read_text()
        (root / "server" / "authorized").write_text(auth_keys)

        with contextlib.ExitStack() as stack:
            direct_port = start_sshd(root, delayed=False, stack=stack)
            delayed_port = start_sshd(root, delayed=True, stack=stack)

            agent_sock = root / "agent.sock"
            stack.enter_context(managed_process(["ssh-agent", "-D", "-a", str(agent_sock)],
                                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
            for _ in range(40):
                if agent_sock.exists():
                    break
                time.sleep(0.05)

            askpass = root / "askpass.sh"
            askpass.write_text("#!/bin/sh\nprintf '%s\\n' 'agent-pass-1234'\n")
            os.chmod(askpass, 0o700)

            env = os.environ.copy()
            env["SSH_AUTH_SOCK"] = str(agent_sock)
            env["SSH_ASKPASS"] = str(askpass)
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["DISPLAY"] = ":0"
            run(["ssh-add", str(root / "client" / "agent")], env=env, stdin=subprocess.DEVNULL)

            test_env = os.environ.copy()
            test_env["SSH_AUTH_SOCK"] = str(agent_sock)
            test_env["NODENOOK_LOOPBACK_DIR"] = str(root)

            print(f"Loopback fixture ready: direct=127.0.0.1:{direct_port}, delayed=127.0.0.1:{delayed_port}")
            result = subprocess.run(
                [DOTNET, "test", str(REPO / "tests" / "NodeNook.Tests" / "NodeNook.Tests.csproj"),
                 "--no-restore", "--logger", "console;verbosity=detailed"],
                env=test_env,
            )
            sys.exit(result.returncode)


if __name__ == "__main__":
    main()
