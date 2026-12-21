import os
import pathlib
import subprocess
import tempfile


root = pathlib.Path(__file__).resolve().parents[2]
with tempfile.TemporaryDirectory(prefix="csk-test-key-") as directory:
    key = pathlib.Path(directory) / "bastion-key"
    subprocess.run(
        ["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "", "-f", str(key)],
        check=True,
    )
    subprocess.run(
        ["terraform", "test", "-no-color", "-test-directory=tests/ssh-override"],
        cwd=root,
        env={**os.environ, "TF_VAR_bastion_ssh_private_key_file": str(key)},
        check=True,
    )
