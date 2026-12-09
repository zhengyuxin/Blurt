import json
from pathlib import Path
import subprocess
import sys


def normalized(url):
    return url.strip().removesuffix("/").removesuffix(".git")


def prepare(cache, lockfile):
    if not cache.is_absolute():
        raise ValueError("The source package cache must be an explicit absolute path.")
    lock = json.loads(lockfile.read_text())
    locations = {normalized(pin["location"]) for pin in lock["pins"]}
    prepared = 0
    for repository in sorted((cache / "repositories").iterdir()):
        if repository.is_symlink():
            raise ValueError("Refusing a symlink in the dependency repository cache.")
        if not repository.is_dir():
            continue
        command = ["/usr/bin/git", f"--git-dir={repository}"]
        origin = subprocess.run(
            [*command, "config", "--get", "remote.origin.url"],
            capture_output=True, text=True,
        )
        if origin.returncode != 0 or normalized(origin.stdout) not in locations:
            continue
        bare = subprocess.run(
            [*command, "rev-parse", "--is-bare-repository"],
            check=True, capture_output=True, text=True,
        )
        if bare.stdout.strip() != "true":
            continue
        marker = repository / ".git"
        try:
            with marker.open("x") as output:
                output.write("gitdir: .\n")
        except FileExistsError:
            if marker.is_symlink() or not marker.is_file() or marker.read_text() != "gitdir: .\n":
                raise ValueError("Refusing to replace an existing Git directory reference.")
        prepared += 1
    print(f"Prepared explicit Git directory references for {prepared} locked dependency caches.")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("Usage: prepare-swiftpm-cache.py ABSOLUTE_CACHE PACKAGE_RESOLVED")
    prepare(Path(sys.argv[1]), Path(sys.argv[2]))
