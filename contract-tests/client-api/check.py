"""Verify native call sites against the server-owned registry and transport boundaries."""
import argparse
from pathlib import Path
import re
import runpy
import subprocess
import sys


CLIENT = Path(__file__).resolve().parents[2]
TRANSPORTS = {"ServerClient.swift", "HealthSyncTransport.swift"}
# The push relay is a separate service with its own protocol. Its transport may
# use URLSession, but must never call Health server routes.
EXTERNAL_TRANSPORTS = {"RelayPushClient.swift"}
NETWORK = re.compile(r"\b(?:URLSession|URLRequest)\b")


def check_ownership(source, consumer_paths):
    errors = []
    for file in sorted(source.rglob("*.swift")):
        if file.parent == source and file.name in TRANSPORTS:
            continue
        paths = consumer_paths([file])
        code = "\n".join(line for line in file.read_text().splitlines()
                         if not line.lstrip().startswith(("//", "/*", "*")))
        external = file.parent == source and file.name in EXTERNAL_TRANSPORTS
        if paths or (NETWORK.search(code) and not external):
            errors.append(f"{file.relative_to(source)}: use the shared dashboard or sync transport")
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("server", type=Path, help="Health dashboard checkout")
    parser.add_argument("--client", type=Path, default=CLIENT, help="Health Sync checkout")
    args = parser.parse_args()
    checker = args.server.resolve() / "scripts/check-client-routes.py"
    if not checker.is_file():
        parser.error("The server checkout must include the shared client route checker")
    source = args.client.resolve() / "health-sync"
    result = subprocess.run([sys.executable, checker, "--ios", source.parent], check=False)
    if result.returncode:
        return result.returncode
    scanner = runpy.run_path(str(checker))["consumer_paths"]
    errors = check_ownership(source, scanner)
    for error in errors:
        print(error, file=sys.stderr)
    if not errors:
        print("Native networking is confined to the dashboard and sync transports.")
    return bool(errors)


if __name__ == "__main__":
    sys.exit(main())
