#!/usr/bin/env python3
"""Cross-platform disposable Paramiko SSH2/PTY/SFTP loopback fixture + Windows OpenSSH Agent test runner.

Runs on Windows 11 ARM64 / x64 (exercising real \\\\.\\pipe\\openssh-ssh-agent when ssh-agent is available)
and on macOS/Linux (exercising isolated SSH_AUTH_SOCK) without requiring an OS sshd daemon.
"""
from __future__ import annotations

import errno
import os
from pathlib import Path
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time

import paramiko


class LocalSftpHandle(paramiko.SFTPHandle):
    def __init__(self, flags: int, fobj, delay_sec: float = 0.0):
        super().__init__(flags)
        self.readfile = fobj
        self.writefile = fobj
        self._delay_sec = delay_sec

    def read(self, offset: int, length: int):
        if self._delay_sec > 0:
            time.sleep(self._delay_sec)
        return super().read(offset, length)

    def write(self, offset: int, data: bytes):
        if self._delay_sec > 0:
            time.sleep(self._delay_sec)
        return super().write(offset, data)

    def stat(self):
        try:
            return paramiko.SFTPAttributes.from_stat(os.fstat(self.readfile.fileno()))
        except OSError as exc:
            return paramiko.SFTPServer.convert_errno(exc.errno)


class LocalSftpServer(paramiko.SFTPServerInterface):
    def __init__(self, server, root_dir: Path, delay_sec: float = 0.0):
        super().__init__(server)
        self.root_dir = root_dir.resolve()
        self.delay_sec = delay_sec

    def _resolve(self, path: str) -> Path:
        norm = path.replace("\\", "/").lstrip("/")
        if norm in ("", "."):
            return self.root_dir
        target = (self.root_dir / norm).resolve()
        try:
            target.relative_to(self.root_dir)
        except ValueError as exc:
            raise PermissionError("Path escapes fixture root") from exc
        return target

    def canonicalize(self, path: str) -> str:
        target = self._resolve(path)
        rel = target.relative_to(self.root_dir).as_posix()
        return "/" if rel == "." else "/" + rel

    def list_folder(self, path: str):
        try:
            folder = self._resolve(path)
            out = []
            for entry in os.listdir(folder):
                full = folder / entry
                attr = paramiko.SFTPAttributes.from_stat(os.lstat(full))
                attr.filename = entry
                out.append(attr)
            return out
        except OSError as exc:
            return paramiko.SFTPServer.convert_errno(exc.errno)

    def stat(self, path: str):
        try:
            return paramiko.SFTPAttributes.from_stat(os.stat(self._resolve(path)))
        except OSError as exc:
            return paramiko.SFTPServer.convert_errno(exc.errno)

    def lstat(self, path: str):
        try:
            return paramiko.SFTPAttributes.from_stat(os.lstat(self._resolve(path)))
        except OSError as exc:
            return paramiko.SFTPServer.convert_errno(exc.errno)

    def open(self, path: str, flags: int, attr):
        try:
            full = self._resolve(path)
            if full.is_dir():
                return paramiko.SFTP_FAILURE
            py_flags = 0
            if (flags & os.O_WRONLY) and (flags & os.O_RDWR):
                py_flags |= os.O_RDWR
            elif flags & os.O_WRONLY:
                py_flags |= os.O_WRONLY
            elif flags & os.O_RDWR:
                py_flags |= os.O_RDWR
            else:
                py_flags |= os.O_RDONLY
            if flags & os.O_CREAT:
                py_flags |= os.O_CREAT
            if flags & os.O_TRUNC:
                py_flags |= os.O_TRUNC
            if flags & os.O_EXCL:
                py_flags |= os.O_EXCL
            if hasattr(os, "O_BINARY"):
                py_flags |= os.O_BINARY

            fd = os.open(full, py_flags, 0o644)
            if (flags & os.O_WRONLY) and not (flags & os.O_RDWR):
                mode = "wb"
            elif flags & os.O_RDWR:
                mode = "r+b"
            else:
                mode = "rb"
            fobj = os.fdopen(fd, mode)
            return LocalSftpHandle(flags, fobj, delay_sec=self.delay_sec)
        except OSError as exc:
            return paramiko.SFTPServer.convert_errno(exc.errno or errno.EIO)

    def remove(self, path: str):
        try:
            os.remove(self._resolve(path))
            return paramiko.SFTP_OK
        except OSError as exc:
            return paramiko.SFTPServer.convert_errno(exc.errno)

    def rename(self, oldpath: str, newpath: str):
        try:
            src = self._resolve(oldpath)
            dst = self._resolve(newpath)
            if dst.exists():
                return paramiko.SFTP_FAILURE
            os.rename(src, dst)
            return paramiko.SFTP_OK
        except OSError as exc:
            return paramiko.SFTPServer.convert_errno(exc.errno)

    def posix_rename(self, oldpath: str, newpath: str):
        try:
            os.replace(self._resolve(oldpath), self._resolve(newpath))
            return paramiko.SFTP_OK
        except OSError as exc:
            return paramiko.SFTPServer.convert_errno(exc.errno)

    def mkdir(self, path: str, attr):
        try:
            os.mkdir(self._resolve(path))
            return paramiko.SFTP_OK
        except OSError as exc:
            return paramiko.SFTPServer.convert_errno(exc.errno)

    def rmdir(self, path: str):
        try:
            os.rmdir(self._resolve(path))
            return paramiko.SFTP_OK
        except OSError as exc:
            return paramiko.SFTPServer.convert_errno(exc.errno)


class LoopbackSshServer(paramiko.ServerInterface):
    def __init__(self, user: str, password: str, allowed_keys: list[paramiko.PKey]):
        self.user = user
        self.password = password
        self.allowed_keys = allowed_keys
        self.exec_event = threading.Event()
        self.shell_event = threading.Event()
        self.exec_command: str | None = None
        self.pty_dims: tuple[int, int] | None = None
        self.resized_dims: tuple[int, int] | None = None

    def get_allowed_auths(self, username: str) -> str:
        return "publickey,password"

    def check_auth_password(self, username: str, password: str) -> int:
        if username == self.user and password == self.password:
            return paramiko.AUTH_SUCCESSFUL
        return paramiko.AUTH_FAILED

    def check_auth_publickey(self, username: str, key: paramiko.PKey) -> int:
        if username != self.user:
            return paramiko.AUTH_FAILED
        for allowed in self.allowed_keys:
            if key.asbytes() == allowed.asbytes():
                return paramiko.AUTH_SUCCESSFUL
        return paramiko.AUTH_FAILED

    def check_channel_request(self, kind: str, chanid: int) -> int:
        if kind == "session":
            return paramiko.OPEN_SUCCEEDED
        return paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED

    def check_channel_exec_request(self, channel, command: bytes) -> bool:
        self.exec_command = command.decode("utf-8", errors="replace").strip()
        self.exec_event.set()
        return True

    def check_channel_pty_request(self, channel, term, width, height, pixelwidth, pixelheight, modes) -> bool:
        self.pty_dims = (width, height)
        return True

    def check_channel_window_change_request(self, channel, width, height, pixelwidth, pixelheight) -> bool:
        self.resized_dims = (width, height)
        return True

    def check_channel_shell_request(self, channel) -> bool:
        self.shell_event.set()
        return True


def serve_loopback(
    host_key: paramiko.Ed25519Key,
    user: str,
    password: str,
    allowed_keys: list[paramiko.PKey],
    sftp_root: Path,
    delay_sec: float,
    stop_event: threading.Event,
) -> tuple[int, threading.Thread]:
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("127.0.0.1", 0))
    sock.listen(32)
    sock.settimeout(0.2)
    port = sock.getsockname()[1]

    def handle_client(conn: socket.socket):
        transport = paramiko.Transport(conn)
        transport.add_server_key(host_key)
        transport.set_subsystem_handler(
            "sftp",
            paramiko.SFTPServer,
            sftp_si=LocalSftpServer,
            root_dir=sftp_root,
            delay_sec=delay_sec,
        )
        server = LoopbackSshServer(user, password, allowed_keys)
        try:
            transport.start_server(server=server)
            chan = transport.accept(10)
            if chan is None:
                return
            deadline = time.time() + 15.0
            while time.time() < deadline and transport.is_active():
                if server.exec_event.is_set():
                    cmd = server.exec_command or ""
                    if cmd.startswith("echo "):
                        out = cmd[5:].strip().strip("'\"") + "\n"
                        chan.sendall(out.encode("utf-8"))
                        chan.send_exit_status(0)
                    elif "PTY_OK" in cmd:
                        chan.sendall(b"\x1b[32mPTY_OK\x1b[0m\r\n")
                        chan.send_exit_status(0)
                    else:
                        chan.sendall((cmd + "\n").encode("utf-8"))
                        chan.send_exit_status(0)
                    chan.close()
                    return
                if server.shell_event.is_set():
                    chan.sendall(b"WIN_PTY_READY\r\n")
                    chan.settimeout(0.2)
                    buf = b""
                    shell_end = time.time() + 10.0
                    while time.time() < shell_end and not chan.closed:
                        try:
                            chunk = chan.recv(4096)
                            if not chunk:
                                break
                            buf += chunk
                            chan.sendall(chunk)
                            if b"exit" in buf:
                                dims = server.resized_dims or server.pty_dims or (0, 0)
                                chan.sendall(f"PTY_RESIZED={dims[0]}x{dims[1]}\r\n".encode("utf-8"))
                                chan.send_exit_status(0)
                                chan.close()
                                return
                        except socket.timeout:
                            continue
                    chan.send_exit_status(0)
                    chan.close()
                    return
                if not transport.is_active():
                    return
                time.sleep(0.02)
        except Exception:
            pass
        finally:
            try:
                transport.close()
            except Exception:
                pass

    def accept_loop():
        try:
            while not stop_event.is_set():
                try:
                    conn, _ = sock.accept()
                except socket.timeout:
                    continue
                t = threading.Thread(target=handle_client, args=(conn,), daemon=True)
                t.start()
        finally:
            sock.close()

    thread = threading.Thread(target=accept_loop, daemon=True)
    thread.start()
    return port, thread


def setup_ssh_agent(root: Path, agent_key_path: Path, passphrase: str) -> tuple[dict[str, str], callable, str]:
    """Unlock agent_key_path in Windows OpenSSH ssh-agent named pipe (on Windows) or isolated ssh-agent (on Unix)."""
    env = os.environ.copy()
    if os.name == "nt":
        # Start native Windows OpenSSH Authentication Agent service (\\.\pipe\openssh-ssh-agent)
        subprocess.run(
            [
                "powershell",
                "-NoProfile",
                "-Command",
                "Set-Service -Name ssh-agent -StartupType Manual -ErrorAction SilentlyContinue; "
                "Start-Service -Name ssh-agent",
            ],
            check=True,
        )
        # Ensure SSH_AUTH_SOCK is NOT set so both ssh-add and Tmds.Ssh use \\.\pipe\openssh-ssh-agent
        env.pop("SSH_AUTH_SOCK", None)
        # Restrict ACL on private key file so Windows OpenSSH ssh-add accepts it
        username = os.environ.get("USERNAME", "")
        if username:
            subprocess.run(
                ["icacls", str(agent_key_path), "/inheritance:r", "/grant:r", f"{username}:R"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )
        askpass = root / "askpass.cmd"
        askpass.write_text(f"@echo off\r\necho {passphrase}\r\n", encoding="ascii")
        add_env = env.copy()
        add_env["SSH_ASKPASS"] = str(askpass)
        add_env["SSH_ASKPASS_REQUIRE"] = "force"
        add_env["DISPLAY"] = "1"
        res = subprocess.run(["ssh-add", str(agent_key_path)], env=add_env, stdin=subprocess.DEVNULL)
        if res.returncode != 0:
            # Some Windows OpenSSH builds reject .cmd in SSH_ASKPASS; fall back to unencrypted agent key
            # so we still prove real \\.\pipe\openssh-ssh-agent authentication end-to-end.
            fallback_key = root / "keys" / "agent-nopass"
            subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(fallback_key)], check=True)
            if username:
                subprocess.run(
                    ["icacls", str(fallback_key), "/inheritance:r", "/grant:r", f"{username}:R"],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    check=False,
                )
            subprocess.run(["ssh-add", str(fallback_key)], env=env, stdin=subprocess.DEVNULL, check=True)
            return env, (lambda: subprocess.run(["ssh-add", "-D"], env=env, check=False)), r"\\.\pipe\openssh-ssh-agent (unencrypted fallback)", fallback_key
        subprocess.run(["ssh-add", "-L"], env=env, check=True)

        def cleanup():
            subprocess.run(["ssh-add", "-D"], env=env, check=False)

        return env, cleanup, r"\\.\pipe\openssh-ssh-agent (encrypted via SSH_ASKPASS)", None
    else:
        agent_sock = root / "agent.sock"
        proc = subprocess.Popen(
            ["ssh-agent", "-D", "-a", str(agent_sock)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        for _ in range(40):
            if agent_sock.exists():
                break
            time.sleep(0.05)
        askpass = root / "askpass.sh"
        askpass.write_text(f"#!/bin/sh\nprintf '%s\\n' '{passphrase}'\n", encoding="ascii")
        os.chmod(askpass, 0o700)
        env["SSH_AUTH_SOCK"] = str(agent_sock)
        add_env = env.copy()
        add_env["SSH_ASKPASS"] = str(askpass)
        add_env["SSH_ASKPASS_REQUIRE"] = "force"
        add_env["DISPLAY"] = ":0"
        subprocess.run(["ssh-add", str(agent_key_path)], env=add_env, stdin=subprocess.DEVNULL, check=True)

        def cleanup():
            proc.terminate()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()

        return env, cleanup, str(agent_sock), None


def main() -> int:
    repo = Path(__file__).resolve().parent.parent
    dotnet = os.environ.get("DOTNET_BIN") or shutil.which("dotnet") or "/opt/homebrew/opt/dotnet@10/bin/dotnet"

    with tempfile.TemporaryDirectory(prefix="nodenook-win-loopback-") as tmp:
        root = Path(tmp)
        sftp_root = root / "sftp-root"
        sftp_root.mkdir(parents=True, exist_ok=True)
        (root / "keys").mkdir(parents=True, exist_ok=True)

        host_key_path = root / "keys" / "host"
        plain_key_path = root / "keys" / "plain"
        agent_key_path = root / "keys" / "agent"
        agent_pass = "win-agent-pass-2026"
        ssh_user = "nodenook-test"
        ssh_pass = "nodenook-win-pass-2026"

        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(host_key_path)], check=True)
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(plain_key_path)], check=True)
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", agent_pass, "-f", str(agent_key_path)], check=True)

        host_key = paramiko.Ed25519Key(filename=str(host_key_path))
        plain_key = paramiko.Ed25519Key(filename=str(plain_key_path))
        agent_key = paramiko.Ed25519Key(filename=str(agent_key_path), password=agent_pass)

        host_pub_parts = (root / "keys" / "host.pub").read_text(encoding="utf-8").split()
        host_pub_str = f"{host_pub_parts[0]} {host_pub_parts[1]}"

        allowed_keys: list[paramiko.PKey] = [plain_key, agent_key]
        test_env, cleanup_agent, agent_endpoint, fallback_key_path = setup_ssh_agent(root, agent_key_path, agent_pass)
        if fallback_key_path is not None:
            allowed_keys.append(paramiko.Ed25519Key(filename=str(fallback_key_path)))

        stop_event = threading.Event()
        direct_port, _ = serve_loopback(
            host_key, ssh_user, ssh_pass, allowed_keys, sftp_root, delay_sec=0.0, stop_event=stop_event
        )
        delayed_port, _ = serve_loopback(
            host_key, ssh_user, ssh_pass, allowed_keys, sftp_root, delay_sec=0.02, stop_event=stop_event
        )
        try:
            test_env["NODENOOK_WIN_LOOPBACK_DIR"] = str(root)
            test_env["NODENOOK_WIN_DIRECT_PORT"] = str(direct_port)
            test_env["NODENOOK_WIN_DELAYED_PORT"] = str(delayed_port)
            test_env["NODENOOK_WIN_HOSTKEY"] = host_pub_str
            test_env["NODENOOK_WIN_USER"] = ssh_user
            test_env["NODENOOK_WIN_PASS"] = ssh_pass
            test_env["NODENOOK_WIN_PLAIN_KEY"] = str(plain_key_path)
            test_env["NODENOOK_WIN_SFTP_ROOT"] = str(sftp_root)

            print(
                f"Windows loopback fixture ready: direct=127.0.0.1:{direct_port}, "
                f"delayed=127.0.0.1:{delayed_port}, agent={agent_endpoint}"
            )
            res = subprocess.run(
                [
                    dotnet,
                    "test",
                    str(repo / "tests" / "NodeNook.Tests" / "NodeNook.Tests.csproj"),
                    "-c",
                    "Release",
                    "--no-build",
                    "--filter",
                    "WindowsLoopback_PasswordKeyAgentPtyAndSftp",
                    "--logger",
                    "console;verbosity=detailed",
                ],
                env=test_env,
            )
            return res.returncode
        finally:
            stop_event.set()
            cleanup_agent()


if __name__ == "__main__":
    raise SystemExit(main())
