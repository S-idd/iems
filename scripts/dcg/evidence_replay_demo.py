#!/usr/bin/env python3
"""Import official Gradle evidence, replay it idempotently, and prove conflict handling."""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import sys
import urllib.error
import urllib.request

from dcg_package import PHASE1_CAPABILITIES, select_and_validate
from service_registry_demo import (free_port, inventory, port_released, request, rust_processes,
                                   start_service, stop_owned, wait_port_released, write_private)


ROOT = Path(__file__).resolve().parents[2]
REHEARSALS = ROOT / ".dcg/rehearsals"


def require(value: object, message: str) -> None:
    if not value:
        raise RuntimeError(message)


def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def prepare(path: Path) -> Path:
    REHEARSALS.mkdir(parents=True, exist_ok=True, mode=0o700)
    target = path.absolute()
    require(target.parent.resolve() == REHEARSALS.resolve(), "Evidence must be directly under .dcg/rehearsals")
    require(target.name.startswith("evidence-replay-"), "Evidence name must start with evidence-replay-")
    target.mkdir(mode=0o700, exist_ok=False)
    return target.resolve()


def raw_post(base: str, credentials: str, payload: bytes, expected: int) -> tuple[int, dict]:
    authorization = base64.b64encode(credentials.encode()).decode()
    req = urllib.request.Request(base + "/checks/evidence", data=payload, method="POST",
                                 headers={"Authorization": "Basic " + authorization,
                                          "Content-Type": "application/json", "Accept": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=10) as response:
            code, body = response.status, response.read()
    except urllib.error.HTTPError as error:
        code, body = error.code, error.read()
    require(code == expected, f"Evidence import expected HTTP {expected}, got {code}: {body[:300]!r}")
    return code, json.loads(body)


def add_replay_configuration(project: Path) -> None:
    with (project / "build.gradle").open("a") as handle:
        handle.write("""

dcgCompatibility {
  remoteServiceUrl = System.getenv('DCG_DEMO_SERVICE_URL')
  remoteAuthorization = System.getenv('DCG_DEMO_AUTHORIZATION')
  evidenceFile = file(System.getenv('DCG_DEMO_EVIDENCE_FILE'))
  remoteTimeoutSeconds = 5
  remoteMaxAttempts = 1
}
""")


def run(args: argparse.Namespace, evidence: Path) -> dict:
    gradle_result = json.loads((args.gradle_evidence / "results.json").read_text())
    require(gradle_result.get("result") == "PASS", "Gradle evidence rehearsal did not pass")
    compatible = gradle_result["scenarios"]["compatible"]
    source_report = Path(compatible["report"]).resolve()
    source_project = source_report.parents[3]
    for path in (source_report, source_project / "build.gradle",
                 Path(compatible["baseSchema"]), Path(compatible["candidateSchema"])):
        require(path.is_file(), f"Required Gradle artifact is missing: {path}")
    project = evidence / "replay-project"
    shutil.copytree(source_project, project)
    report_path = project / "build/reports/dcg/compatibility.json"
    base_schema = project / "contracts/v1.json"
    candidate_schema = project / "contracts/v2.json"
    report_bytes = report_path.read_bytes()
    report = json.loads(report_bytes)
    require(report.get("localStatus") == "PASS", "Only compatible PASS evidence is imported")

    validated = select_and_validate(args.dcg_home, required_capabilities=PHASE1_CAPABILITIES)
    package = Path(validated["path"])
    package_before = inventory(package)
    require(not rust_processes(), "Stop the Rust advisory process before this deterministic rehearsal")
    runtime = evidence / "runtime"
    (runtime / "contracts").mkdir(parents=True, mode=0o700)
    shutil.copyfile(package / "contracts/policy-packs.json", runtime / "contracts/policy-packs.json")
    registered = runtime / "contracts/iems.enrollment"
    registered.mkdir(mode=0o700)
    shutil.copyfile(base_schema, registered / "v1.json")
    shutil.copyfile(candidate_schema, registered / "v2.json")
    (registered / "metadata.yaml").write_text(
        "ownerTeam: iems\ndomain: education\ncompatibilityMode: BACKWARD\npolicyPack: baseline\n")
    port = free_port()
    base = f"http://127.0.0.1:{port}"
    username, password = "iems-demo", secrets.token_hex(32)
    credentials = username + ":" + password
    process = None
    try:
        process, _ = start_service(
            package, runtime, port, username, password, evidence / "service.log",
            extra_args=("--app.security.evidence-auth.mode=BASIC",
                        "--app.security.evidence-auth.allow-basic=true",
                        "--checks.evidence.rate-limit.enabled=false"),
        )
        _, versions = request(base, credentials, "GET", "/contracts/iems.enrollment/versions")
        require(versions == ["v1", "v2"], "Exact-byte registered schemas are unavailable")

        first_code, first = raw_post(base, credentials, report_bytes, 202)
        require(first.get("importStatus") == "VERIFIED" and not first.get("duplicate"),
                "First import was not a new VERIFIED record")

        add_replay_configuration(project)
        auth = "Basic " + base64.b64encode(credentials.encode()).decode()
        replay_env = {**os.environ, "DCG_DEMO_SERVICE_URL": base,
                      "DCG_DEMO_AUTHORIZATION": auth, "DCG_DEMO_EVIDENCE_FILE": str(report_path),
                      "DCG_AI_ENABLED": "false", "SHADOW_INFERENCE_ENABLED": "false"}
        replay = subprocess.run([str(args.gradle), "--no-daemon", "-p", str(project), "dcgReplayEvidence"],
                                env=replay_env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, timeout=180)
        (evidence / "gradle-replay.log").write_text(replay.stdout)
        require(replay.returncode == 0 and "DCG evidence replay accepted" in replay.stdout,
                "Official Gradle evidence replay was not accepted")
        replay_code, replay_response = raw_post(base, credentials, report_bytes, 200)
        require(replay_response.get("duplicate") is True,
                "Exact evidence was not retained idempotently after Gradle replay")

        conflicting = dict(report)
        conflicting["ciIdentity"] = "controlled-conflict"
        conflict_code, conflict = raw_post(
            base, credentials, (json.dumps(conflicting) + "\n").encode(), 409)
        _, listed = request(base, credentials, "GET",
                            "/checks/evidence?contractId=iems.enrollment&importStatus=VERIFIED")
        require(len(listed) == 1, f"Expected one idempotent evidence row, found {len(listed)}")
        require(listed[0].get("authenticationScheme") == "BASIC", "Local Basic provenance was not recorded")
        write_private(evidence / "import-response.json", first)
        write_private(evidence / "conflict-response.json", conflict)
        write_private(evidence / "listed-evidence.json", listed)
        return {
            "result": "PASS", "aiEnabled": False, "authentication": "local-demo BASIC",
            "productionAuthentication": "OIDC required", "sourceEvidence": str(source_report),
            "replayedCopy": str(report_path), "sourceEvidenceSha256": sha(source_report),
            "firstImport": {"http": first_code, **first},
            "exactReplay": {"http": replay_code, "duplicate": replay_response["duplicate"],
                            "runner": "official Gradle dcgReplayEvidence",
                            "verifiedByExactFollowUp": True},
            "controlledConflict": {"http": conflict_code, "code": conflict.get("code")},
            "storedVerifiedRows": len(listed), "privateEvidence": True,
        }
    finally:
        if process is not None:
            stop_owned(process)
        require(wait_port_released(port), "Owned service port was not released")
        require(package_before == inventory(package), "Selected package changed during evidence replay")
        require(not rust_processes(), "Rust advisory process appeared during no-AI evidence replay")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence", required=True, type=Path)
    parser.add_argument("--gradle-evidence", required=True, type=Path)
    parser.add_argument("--dcg-home", required=True, type=Path)
    parser.add_argument("--gradle", type=Path, default=ROOT / ".dcg/tools/gradle-8.10/bin/gradle")
    args = parser.parse_args()
    os.umask(0o077)
    evidence = prepare(args.evidence)
    try:
        result = run(args, evidence)
        write_private(evidence / "results.json", result)
        print("PASS:", evidence / "results.json")
        print("first import: HTTP 202 VERIFIED")
        print("exact Gradle replay: HTTP 200 duplicate")
        print("changed bytes with same key: HTTP 409 conflict")
    except BaseException as error:
        write_private(evidence / "failure.json", {"result": "INCOMPLETE", "error": str(error)})
        raise


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print("Evidence-replay rehearsal failed:", error, file=sys.stderr)
        raise SystemExit(1)
