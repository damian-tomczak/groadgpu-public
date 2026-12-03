"""Strict SSH transport for the hardware diagnostic utilities."""

import os
from pathlib import Path
import selectors
import stat
import subprocess
import sys
import time

from groadgpu_target import ssh_argv, validate_host


def private_directory(path):
    path.mkdir(mode=0o700, exist_ok=True)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise RuntimeError(f"SSH directory must belong to you and have mode 0700: {path}")
    return path


def clean_environment():
    env = os.environ.copy()
    for name in ("SSH_ASKPASS", "DISPLAY", "WAYLAND_DISPLAY", "LD_PRELOAD", "LD_LIBRARY_PATH"):
        env.pop(name, None)
    env.update(SSH_ASKPASS_REQUIRE="never", LC_ALL="C")
    return env


class SSHConnectionError(RuntimeError):
    def __init__(self, host, stderr):
        detail = stderr.decode(errors="replace").strip()
        if "Host key verification failed" in detail or "REMOTE HOST IDENTIFICATION HAS CHANGED" in detail:
            self.kind = "host-key"
        elif "Permission denied" in detail:
            self.kind = "authentication"
        else:
            self.kind = "transport"
        super().__init__(f"SSH {host}: {detail or 'connection failed'}")


class SSHConnection:
    """OpenSSH owns any password prompt, and the control socket stays private."""

    def __init__(self, target, directory, *, persist=60):
        validate_host(target)
        self.target = target
        self.directory = private_directory(directory)
        self.persist = persist
        self.options = [
            "-S", str(self.directory / "ssh.sock"),
            "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=10",
            "-o", "ForwardAgent=no", "-o", "ForwardX11=no", "-o", "ClearAllForwardings=yes",
            "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
            "-o", "PermitLocalCommand=no",
        ]

    def _control(self, operation):
        return subprocess.run(
            ["ssh", *self.options, "-o", "BatchMode=yes", "-O", operation, "--", self.target],
            stdin=subprocess.DEVNULL, capture_output=True, timeout=5, env=clean_environment(),
        )

    def connect(self, *, interactive=False):
        if self._control("check").returncode == 0:
            return
        master = ["ssh", *self.options, "-o", f"ControlPersist={self.persist}", "-fMN"]
        result = subprocess.run(
            master + ["-o", "BatchMode=yes", "--", self.target],
            stdin=subprocess.DEVNULL, capture_output=True, timeout=20, env=clean_environment(),
        )
        if result.returncode == 0:
            return
        error = SSHConnectionError(self.target, result.stderr)
        if error.kind != "authentication" or not interactive or not sys.stdin.isatty():
            raise error
        result = subprocess.run(
            master + ["-o", "BatchMode=no", "-o", "NumberOfPasswordPrompts=1", "--", self.target],
            stdin=subprocess.DEVNULL, capture_output=True, timeout=75, env=clean_environment(),
        )
        if result.returncode:
            raise SSHConnectionError(self.target, result.stderr)

    def args(self, command):
        return ssh_argv(
            self.target, command, options=[*self.options, "-o", "BatchMode=yes",
                                           "-o", "ControlMaster=no", "-T"],
        )

    def close(self):
        self._control("exit")


def bounded_command(command, *, data=None, timeout=20, max_output=32 * 1024 * 1024):
    """Bound memory and time while draining both SSH pipes and uploading stdin."""
    child = subprocess.Popen(command, stdin=subprocess.PIPE if data is not None else subprocess.DEVNULL,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=clean_environment(), bufsize=0)
    output, errors = bytearray(), bytearray()
    deadline = time.monotonic() + timeout
    offset = 0
    try:
        with selectors.DefaultSelector() as selector:
            for stream, label in ((child.stdout, "out"), (child.stderr, "err")):
                os.set_blocking(stream.fileno(), False)
                selector.register(stream, selectors.EVENT_READ, label)
            if data:
                os.set_blocking(child.stdin.fileno(), False)
                selector.register(child.stdin, selectors.EVENT_WRITE, "in")
            elif child.stdin:
                child.stdin.close()
            while selector.get_map():
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise subprocess.TimeoutExpired(command, timeout)
                for key, _ in selector.select(min(remaining, 0.5)):
                    if key.data == "in":
                        try:
                            offset += os.write(key.fd, data[offset:offset + 16384])
                        except BlockingIOError:
                            continue
                        except BrokenPipeError:
                            offset = len(data)
                        if offset == len(data):
                            selector.unregister(key.fileobj)
                            key.fileobj.close()
                        continue
                    try:
                        chunk = os.read(key.fd, 16384)
                    except BlockingIOError:
                        continue
                    if not chunk:
                        selector.unregister(key.fileobj)
                    elif key.data == "out":
                        if len(output) + len(chunk) > max_output:
                            raise RuntimeError("Przekroczono limit rozmiaru odpowiedzi SSH")
                        output.extend(chunk)
                    else:
                        errors.extend(chunk)
                        del errors[:-8192]
            code = child.wait(timeout=max(0.01, deadline - time.monotonic()))
        return subprocess.CompletedProcess(command, code, bytes(output), bytes(errors))
    finally:
        if child.poll() is None:
            child.kill()
        child.wait()
        for stream in (child.stdin, child.stdout, child.stderr):
            if stream:
                stream.close()

