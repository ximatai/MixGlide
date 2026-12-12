"""Exercise the same asc command sequence without contacting Apple or using a key."""
import base64
import hashlib
import json
from pathlib import Path
import runpy
import subprocess
import tempfile
from unittest.mock import patch


notarize = runpy.run_path(str(Path(__file__).resolve().parents[1] / "scripts/notarize-asc.py"))["notarize"]
identity = hashlib.sha1(b"test certificate").hexdigest().upper()
job = "e0ea09d5-c4e8-49cd-96ae-038fe07e386a"


def check(case):
    with tempfile.TemporaryDirectory() as temp:
        artifact = Path(temp) / "application.zip"
        receipt = Path(temp) / "receipt.json"
        artifact.write_bytes(b"test artifact")
        digest = hashlib.sha256(artifact.read_bytes()).hexdigest()
        calls = []

        def simulate(cmd, **kwargs):
            assert cmd[:2] == ["asc", "--strict-auth"] and cmd[-2:] == ["--output", "json"]
            op = " ".join(cmd[2:4])
            calls.append(op)
            if op == "certificates list":
                cert = b"other certificate" if case == "wrong team" else b"test certificate"
                response = {"data": [{"attributes": {"certificateContent": base64.b64encode(cert).decode()}}]}
            elif op == "notarization submit":
                assert cmd[4:6] == ["--file", str(artifact)]
                response = {"data": {"id": job, "attributes": {"status": "In Progress"}}}
            elif op == "notarization status":
                assert cmd[4:6] == ["--id", job] and receipt.exists()
                status = "In Progress" if calls.count(op) == 1 else "Accepted"
                response = {"data": {"id": job if case != "wrong ID" else "unknown",
                                     "attributes": {"status": "Invalid" if case == "rejected" else status}}}
            elif op == "notarization log":
                assert cmd[4:7] == ["--id", job, "--fetch"]
                if case == "changed file":
                    artifact.write_bytes(b"changed")
                response = {"status": "Accepted", "jobId": job, "sha256": "wrong" if case == "bad log" else digest}
            else:
                raise AssertionError(op)
            return subprocess.CompletedProcess(cmd, 0, json.dumps(response).encode())

        with patch("subprocess.run", side_effect=simulate), patch("time.sleep"):
            try:
                notarize(identity, artifact, receipt)
                if case == "resume different file":
                    artifact.write_bytes(b"changed after submission")
                notarize(identity, artifact, receipt)
            except SystemExit:
                assert case != "success"
            else:
                assert case == "success" and calls.count("notarization log") == 2
            assert calls.count("notarization submit") == (0 if case == "wrong team" else 1)


for scenario in ("success", "wrong team", "rejected", "wrong ID", "bad log", "changed file", "resume different file"):
    check(scenario)
print("PASS: simulated asc notarization, verified resume and six failure cases")
