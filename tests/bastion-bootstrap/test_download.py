import hashlib
import pathlib
import subprocess
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = (ROOT / "modules/network/bastion-startup.sh").read_text()
DOWNLOAD = SCRIPT.split("download() {", 1)[1].split("\n}", 1)[0]


class DownloadTests(unittest.TestCase):
    def run_download(self, digest, curl_body="return 0"):
        command = f"""
set -Eeuo pipefail
curl() {{ {curl_body}; }}
sha256sum() {{
  python3 -c 'import hashlib, sys; expected, path = sys.stdin.read().strip().split("  ", 1); sys.exit(hashlib.sha256(open(path, "rb").read()).hexdigest() != expected)'
}}
download() {{{DOWNLOAD}
}}
download https://example.invalid/artifact /dev/null {digest}
"""
        return subprocess.run(["bash", "-c", command], capture_output=True, text=True)

    def test_correct_checksum_succeeds(self):
        digest = hashlib.sha256(b"").hexdigest()
        self.assertEqual(self.run_download(digest).returncode, 0)

    def test_checksum_mismatch_fails(self):
        self.assertNotEqual(self.run_download("0" * 64).returncode, 0)

    def test_download_failure_stops_bootstrap(self):
        digest = hashlib.sha256(b"").hexdigest()
        self.assertNotEqual(self.run_download(digest, "return 22").returncode, 0)


if __name__ == "__main__":
    unittest.main()
