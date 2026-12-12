#!/usr/bin/env python3
"""Submit a signed ZIP or DMG to Apple with the signing Mac's asc profile."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import subprocess
import time
from uuid import UUID


def asc(*args):
    # Credentials stay with asc. Never print private API responses or log URLs.
    result = subprocess.run(
        ["asc", "--strict-auth", *args, "--output", "json"], capture_output=True
    )
    if result.returncode:
        raise SystemExit(f"asc {args[0]} {args[1]} failed. Check the selected profile and Apple service status.")
    return json.loads(result.stdout)


def check_identity(identity):
    certificates = asc("certificates", "list", "--certificate-type",
                       "DEVELOPER_ID_APPLICATION,DEVELOPER_ID_APPLICATION_G2",
                       "--fields", "certificateType,certificateContent", "--paginate")
    for entry in certificates["data"]:
        content = entry["attributes"].get("certificateContent")
        # Match the identity identifier returned by macOS security find-identity.
        if content and hashlib.sha1(base64.b64decode(content)).hexdigest() == identity.lower():
            return
    raise SystemExit("The asc team does not contain the selected Developer ID certificate. No upload made.")


def notarize(identity, artifact, receipt):
    if artifact.suffix not in {".zip", ".dmg"} or not artifact.is_file() or artifact.is_symlink():
        raise SystemExit("Expected a signed app ZIP or disk image")
    check_identity(identity)
    digest = hashlib.sha256(artifact.read_bytes()).hexdigest()
    if receipt.exists():
        saved = json.loads(receipt.read_text())
        if saved["sha256"] != digest:
            raise SystemExit("The saved submission belongs to a different file")
        submission_id = str(UUID(saved["id"]))
    else:
        data = asc("notarization", "submit", "--file", str(artifact))["data"]
        submission_id = str(UUID(data["id"]))
        with receipt.open("x") as output:
            json.dump({"id": submission_id, "sha256": digest}, output)
    print(f"Apple notarization of {artifact.name} · {submission_id}", flush=True)
    deadline = time.monotonic() + 45 * 60
    while True:
        data = asc("notarization", "status", "--id", submission_id)["data"]
        status = data["attributes"]["status"]
        if data["id"] != submission_id:
            raise SystemExit("Unexpected notarization submission ID")
        if status == "Accepted":
            break
        if status != "In Progress":
            raise SystemExit(f"Apple returned {status}. Inspect asc notarization log --id {submission_id} --fetch")
        if time.monotonic() >= deadline:
            raise SystemExit(f"Notarization is still processing. See {receipt}")
        time.sleep(15)
    log = asc("notarization", "log", "--id", submission_id, "--fetch")
    if (log.get("status") != "Accepted" or log.get("jobId") != submission_id
            or log.get("sha256") != digest or hashlib.sha256(artifact.read_bytes()).hexdigest() != digest):
        raise SystemExit("Apple's notarization log does not match the submitted file")
    print(f"PASS: Apple accepted {artifact.name} and confirmed its SHA-256 digest")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("identity", help="Local signing identity fingerprint")
    parser.add_argument("artifact", type=Path)
    parser.add_argument("receipt", type=Path)
    args = parser.parse_args()
    notarize(args.identity, args.artifact, args.receipt)
