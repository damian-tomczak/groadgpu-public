"""Local configuration and SSH command construction for release deployment."""

import json
import os
import re
import shlex
import tempfile
from dataclasses import asdict, dataclass
from pathlib import Path, PurePosixPath
from typing import Sequence


def config_path() -> Path:
    override = os.environ.get("GROADGPU_CONFIG")
    if override:
        return Path(override).expanduser()
    base = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
    return base / "groadgpu" / "deploy.json"


def validate_host(host: str) -> None:
    # Both ssh and rsync accept this spelling. Use an SSH alias for IPv6,
    # non-default ports and any extra connection options.
    if not isinstance(host, str) or not re.fullmatch(
        r"(?:[A-Za-z0-9_][A-Za-z0-9_.-]*@)?[A-Za-z0-9_][A-Za-z0-9_.-]*", host
    ):
        raise ValueError("Podaj alias SSH lub [użytkownik@]host. Port i klucz można ustawić w ~/.ssh/config.")


@dataclass(frozen=True)
class Target:
    host: str
    directory: str

    def __post_init__(self) -> None:
        validate_host(self.host)
        if not isinstance(self.directory, str) or not self.directory.isprintable():
            raise ValueError("Niepoprawna ścieżka katalogu wydania na komputerze FPGA.")
        path = PurePosixPath(self.directory)
        if path.anchor != "/" or ".." in path.parts or path == PurePosixPath("/"):
            raise ValueError("Podaj bezwzględną ścieżkę katalogu wydania, inną niż / i bez składników '..'.")
        object.__setattr__(self, "directory", str(path))


def load_target(path: Path | None = None) -> Target:
    path = path or config_path()
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError as error:
        raise ValueError(f"Brak konfiguracji {path}. Uruchom make groadgpu-setup.") from error
    except ValueError as error:
        raise ValueError(f"Niepoprawny plik {path}. Uruchom make groadgpu-setup, aby go zastąpić.") from error
    if not isinstance(data, dict) or data.keys() != {"host", "directory"}:
        raise ValueError(f"Konfiguracja {path} musi zawierać pola host i directory.")
    return Target(host=data["host"], directory=data["directory"])


def save_target(target: Target, path: Path | None = None) -> None:
    path = path or config_path()
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    output = tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=path.parent, delete=False)
    temporary = Path(output.name)
    try:
        with output:
            json.dump(asdict(target), output, ensure_ascii=False, indent=2)
            output.write("\n")
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


def ssh_argv(host: str, args: Sequence[str], *, options: Sequence[str] = (), tty: bool = False) -> list[str]:
    validate_host(host)
    return ["ssh", *options, *(["-tt"] if tty else []), "--", host, shlex.join(args)]
