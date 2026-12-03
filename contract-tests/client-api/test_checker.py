"""Exercise the cross-repository guard with isolated native source changes."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

here = Path(__file__).resolve().parent
server = Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory() as checkout:
    source = Path(checkout) / "health-sync"
    shutil.copytree(here.parents[1] / "health-sync", source)
    fixture = source / "NewMetricsScreen.swift"
    for path, reason in [
        ("/api/metrics/data", "use the shared dashboard or sync transport"),
        ("/api/metrics/experimental", "missing registration"),
    ]:
        fixture.write_text(f'let path = "{path}"\n')
        result = subprocess.run([sys.executable, here / "check.py", server, "--client", checkout],
                                text=True, capture_output=True)
        if result.returncode != 1 or reason not in result.stderr:
            sys.exit(f"Expected rejection of {path}: {result.stderr}")
        print(f"Rejected {path}: {reason}")

    # The relay transport may use URLSession but not Health routes.
    fixture.unlink()
    relay = source / "RelayPushClient.swift"
    original = relay.read_text()
    relay.write_text(original + '\nlet healthPath = "/api/metrics/data"\n')
    result = subprocess.run([sys.executable, here / "check.py", server, "--client", checkout],
                            text=True, capture_output=True)
    if result.returncode != 1 or "RelayPushClient.swift" not in result.stderr:
        sys.exit(f"Expected rejection of a Health route in the relay transport: {result.stderr}")
    print("Rejected Health route in RelayPushClient.swift")
    relay.write_text(original)
    result = subprocess.run([sys.executable, here / "check.py", server, "--client", checkout],
                            text=True, capture_output=True)
    if result.returncode != 0:
        sys.exit(f"Expected the unmodified checkout to pass: {result.stderr}")
    print("Unmodified checkout passes")
