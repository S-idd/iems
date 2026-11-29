#!/usr/bin/env python3
"""Run the official DCG Gradle gate against compatible and breaking proposals."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[2]
REHEARSALS = ROOT / ".dcg/rehearsals"


def require(value: object, message: str) -> None:
    if not value:
        raise RuntimeError(message)


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def write_json(path: Path, value: object) -> None:
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")
    path.chmod(0o600)


def prepare(path: Path) -> Path:
    REHEARSALS.mkdir(parents=True, exist_ok=True, mode=0o700)
    target = path.absolute()
    require(target.parent.resolve() == REHEARSALS.resolve(), "Evidence must be directly under .dcg/rehearsals")
    require(target.name.startswith("gradle-gate-"), "Evidence name must start with gradle-gate-")
    target.mkdir(mode=0o700, exist_ok=False)
    return target.resolve()


def find_gradle(explicit: Path | None) -> Path:
    candidates = [explicit, ROOT / ".dcg/tools/gradle-8.10/bin/gradle"]
    on_path = shutil.which("gradle")
    if on_path:
        candidates.append(Path(on_path))
    for candidate in candidates:
        if candidate and candidate.is_file() and os.access(candidate, os.X_OK):
            return candidate.resolve()
    raise RuntimeError("Gradle 8.10 was not found; use --gradle or install it under .dcg/tools/gradle-8.10")


def build_file() -> str:
    return """buildscript {
  repositories { mavenLocal(); mavenCentral() }
  dependencies { classpath 'com.ideas.contracts:contract-gradle-plugin:4.0.0-rc.1' }
}
apply plugin: 'com.ideas.contracts.governance'

dcgCompatibility {
  baseSchema = file('contracts/v1.json')
  candidateSchema = file('contracts/v2.json')
  mode = 'BACKWARD'
  reportFile = file('build/reports/dcg/compatibility.json')
  remoteReportingMode = 'DISABLED'
  contractId = 'iems.enrollment'
  commitSha = 'gradle-gate-demo'
  triggeredBy = 'iems-gradle-demo'
  ciIdentity = 'local-presenter'
}
"""


def make_project(root: Path, candidate: Path) -> None:
    contracts = root / "contracts"
    contracts.mkdir(parents=True, mode=0o700)
    shutil.copyfile(ROOT / "contracts/iems.enrollment/v1.json", contracts / "v1.json")
    shutil.copyfile(candidate, contracts / "v2.json")
    (root / "settings.gradle").write_text("rootProject.name = 'iems-dcg-gradle-demo'\n")
    (root / "build.gradle").write_text(build_file())


def run_gate(gradle: Path, evidence: Path, label: str, candidate: Path, expected_exit: int, status: str) -> dict:
    project = evidence / label
    project.mkdir(mode=0o700)
    make_project(project, candidate)
    env = {**os.environ, "DCG_AI_ENABLED": "false", "SHADOW_INFERENCE_ENABLED": "false"}
    completed = subprocess.run(
        [str(gradle), "--no-daemon", "-p", str(project), "dcgCheckCompatibility"],
        cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=180,
    )
    log = project / "gradle.log"
    log.write_text(completed.stdout)
    report_path = project / "build/reports/dcg/compatibility.json"
    require(completed.returncode == expected_exit,
            f"{label} gate exited {completed.returncode}, expected {expected_exit}; inspect {log}")
    require(report_path.is_file(), f"{label} did not produce its evidence report")
    report = json.loads(report_path.read_text())
    require(report.get("localStatus") == status, f"{label} report status is not {status}")
    require(f"DCG local compatibility: {status}" in completed.stdout, f"{label} console status is missing")
    return {
        "exitCode": completed.returncode,
        "status": status,
        "report": str(report_path),
        "reportSha256": digest(report_path),
        "baseSchema": str(project / "contracts/v1.json"),
        "candidateSchema": str(project / "contracts/v2.json"),
        "breakingChanges": report.get("breakingChanges", []),
        "log": str(log),
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence", required=True, type=Path)
    parser.add_argument("--gradle", type=Path)
    args = parser.parse_args()
    os.umask(0o077)
    evidence = prepare(args.evidence)
    try:
        gradle = find_gradle(args.gradle)
        version = subprocess.run([str(gradle), "--version"], capture_output=True, text=True, timeout=30)
        require(version.returncode == 0 and "Gradle 8.10" in version.stdout, "This rehearsal requires verified Gradle 8.10")
        scenarios = {
            "compatible": run_gate(gradle, evidence, "compatible",
                                   ROOT / "scripts/dcg/fixtures/compatible.json", 0, "PASS"),
            "breaking": run_gate(gradle, evidence, "breaking",
                                 ROOT / "scripts/dcg/fixtures/breaking.json", 1, "FAIL"),
        }
        require(scenarios["breaking"]["breakingChanges"], "Breaking report has no breaking changes")
        result = {
            "result": "PASS", "integration": "official Gradle plugin 4.0.0-rc.1",
            "gradle": str(gradle), "gradleVersion": "8.10", "aiEnabled": False,
            "safeForLiveDemo": True, "privateEvidence": True, "scenarios": scenarios,
        }
        write_json(evidence / "results.json", result)
        for path in evidence.rglob("*"):
            path.chmod(0o700 if path.is_dir() else 0o600)
        print("PASS:", evidence / "results.json")
        print("compatible: PASS (exit 0)")
        print("breaking: FAIL (expected Gradle exit 1)")
    except BaseException as error:
        write_json(evidence / "failure.json", {"result": "INCOMPLETE", "error": str(error)})
        raise


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print("Gradle-gate rehearsal failed:", error, file=sys.stderr)
        raise SystemExit(1)
