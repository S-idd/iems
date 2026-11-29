#!/usr/bin/env python3
"""Demonstrate baseline, strict, and relaxed DCG policy packs with one schema change."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys

from dcg_package import PHASE1_CAPABILITIES, select_and_validate
from multiple_contract_demo import inventory, rust_processes


ROOT = Path(__file__).resolve().parents[2]
REHEARSALS = ROOT / ".dcg/rehearsals"
POLICY_CONFIG = {
    "defaultPack": "baseline",
    "packs": {
        "baseline": {
            "description": "Enum additions are warnings",
            "rules": {"ENUM_VALUE_ADDED": "WARNING"},
        },
        "strict": {
            "description": "Enum additions are breaking",
            "rules": {"ENUM_VALUE_ADDED": "BREAKING"},
        },
        "relaxed": {
            "description": "Enum additions are ignored",
            "rules": {"ENUM_VALUE_ADDED": "IGNORE"},
        },
    },
}
BASE_SCHEMA = {
    "$schema": "https://json-schema.org/draft/2020-12/schema",
    "type": "object",
    "properties": {"status": {"type": "string", "enum": ["PENDING"]}},
    "required": ["status"],
    "additionalProperties": False,
}
CANDIDATE_SCHEMA = {
    "$schema": "https://json-schema.org/draft/2020-12/schema",
    "type": "object",
    "properties": {
        "status": {"type": "string", "enum": ["PENDING", "APPROVED"]}
    },
    "required": ["status"],
    "additionalProperties": False,
}
EXPECTED = {
    "baseline": {"exitCode": 0, "status": "PASS", "messageType": "warning"},
    "strict": {"exitCode": 1, "status": "FAIL", "messageType": "breaking"},
    "relaxed": {"exitCode": 0, "status": "PASS", "messageType": "ignored"},
}


def require(condition: bool, message: str) -> None:
    if not condition:
        raise RuntimeError(message)


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def write_json(path: Path, value: object) -> None:
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")
    path.chmod(0o600)


def prepare(evidence: Path) -> Path:
    REHEARSALS.mkdir(parents=True, mode=0o700, exist_ok=True)
    target = evidence.absolute()
    require(target.parent.resolve() == REHEARSALS.resolve(),
            "Evidence must be directly under .dcg/rehearsals")
    require(target.name.startswith("policy-pack-"),
            "Evidence directory name must start with policy-pack-")
    target.mkdir(mode=0o700, exist_ok=False)
    (target / ".policy-pack-demo-marker").write_text("DCG policy pack demo\n")
    (target / ".policy-pack-demo-marker").chmod(0o600)
    return target.resolve()


def write_contracts(evidence: Path) -> tuple[Path, Path, str, str]:
    contracts = evidence / "contracts"
    contracts.mkdir(mode=0o700)
    config = contracts / "policy-packs.json"
    write_json(config, POLICY_CONFIG)
    base_hash = candidate_hash = ""
    for pack in EXPECTED:
        contract = contracts / pack
        contract.mkdir(mode=0o700)
        base = contract / "v1.json"
        candidate = contract / "candidate.json"
        metadata = contract / "metadata.yaml"
        write_json(base, BASE_SCHEMA)
        write_json(candidate, CANDIDATE_SCHEMA)
        metadata.write_text(
            "ownerTeam: iems\n"
            "domain: education\n"
            "compatibilityMode: BACKWARD\n"
            f"policyPack: {pack}\n"
        )
        metadata.chmod(0o600)
        base_hash = sha256(base)
        candidate_hash = sha256(candidate)
    return config, contracts, base_hash, candidate_hash


def classify(pack: str, returncode: int, output: str) -> dict:
    expected = EXPECTED[pack]
    status_line = f"Schema compatibility: {expected['status']}"
    change = "Enum value added: status.APPROVED"
    require(returncode == expected["exitCode"],
            f"{pack} exited {returncode}, expected {expected['exitCode']}")
    require(status_line in output, f"{pack} did not report {expected['status']}")
    if expected["messageType"] == "warning":
        require("Warnings:" in output and change in output,
                "Baseline pack did not report the enum warning")
        require("Breaking changes:" not in output, "Baseline unexpectedly blocked the addition")
    elif expected["messageType"] == "breaking":
        require("Breaking changes:" in output and change in output,
                "Strict pack did not block the enum addition")
    else:
        require(change not in output and "Warnings:" not in output and "Breaking changes:" not in output,
                "Relaxed pack did not ignore the enum addition")
    require("Persistence: RECORDED" in output, f"{pack} result was not recorded")
    return {
        "policyPack": pack,
        "exitCode": returncode,
        "status": expected["status"],
        "enumAddition": expected["messageType"],
        "message": change if expected["messageType"] != "ignored" else "",
        "log": f"{pack}.log",
    }


def history_rows(database: Path) -> list[dict]:
    with sqlite3.connect(database) as connection:
        rows = connection.execute(
            "SELECT run_id, contract_id, status, breaking_changes, warnings "
            "FROM check_runs ORDER BY created_at, contract_id"
        ).fetchall()
    return [
        {
            "runId": run_id,
            "contractId": contract_id,
            "status": status,
            "breakingChanges": json.loads(breaking or "[]"),
            "warnings": json.loads(warnings or "[]"),
        }
        for run_id, contract_id, status, breaking, warnings in rows
    ]


def run(evidence: Path, package: Path, package_validation: dict) -> dict:
    package_before = inventory(package)
    rust_before = rust_processes()
    require(not rust_before, "Stop the Rust advisory process before the deterministic policy demo")
    config, contracts, base_hash, candidate_hash = write_contracts(evidence)
    database = evidence / "history.sqlite"
    scenarios = {}
    env = dict(os.environ, DCG_AI_ENABLED="false", SHADOW_INFERENCE_ENABLED="false")
    for pack in EXPECTED:
        contract = contracts / pack
        command = [
            str(package / "bin/dcg"), "check-compat",
            "--base", str(contract / "v1.json"),
            "--candidate", str(contract / "candidate.json"),
            "--mode", "BACKWARD",
            "--contract-id", f"iems.policy.{pack}",
            "--commit-sha", "policy-pack-demo",
            "--record-db", str(database),
        ]
        completed = subprocess.run(command, cwd=ROOT, env=env, capture_output=True, text=True, timeout=60)
        output = completed.stdout + completed.stderr
        log = evidence / f"{pack}.log"
        log.write_text(output)
        log.chmod(0o600)
        scenarios[pack] = classify(pack, completed.returncode, output)

    rows = history_rows(database)
    require(len(rows) == 3, f"Expected three recorded policy checks, found {len(rows)}")
    by_contract = {row["contractId"]: row for row in rows}
    require(by_contract["iems.policy.baseline"]["status"] == "PASS" and
            by_contract["iems.policy.baseline"]["warnings"] ==
            ["Enum value added: status.APPROVED"], "Baseline history mismatch")
    require(by_contract["iems.policy.strict"]["status"] == "FAIL" and
            by_contract["iems.policy.strict"]["breakingChanges"] ==
            ["Enum value added: status.APPROVED"], "Strict history mismatch")
    require(by_contract["iems.policy.relaxed"]["status"] == "PASS" and
            not by_contract["iems.policy.relaxed"]["warnings"] and
            not by_contract["iems.policy.relaxed"]["breakingChanges"], "Relaxed history mismatch")

    rust_after = rust_processes()
    report = {
        "result": "PASS",
        "aiEnabled": False,
        "authoritativeDecision": "deterministic DCG policy engine",
        "package": str(package),
        "packageValidation": package_validation,
        "policyPackConfig": str(config),
        "policyPackConfigSha256": sha256(config),
        "baseSchemaSha256": base_hash,
        "candidateSchemaSha256": candidate_hash,
        "change": "ENUM_VALUE_ADDED status.APPROVED",
        "scenarios": scenarios,
        "history": {"database": str(database), "rows": rows},
        "packageUnchanged": package_before == inventory(package),
        "rustProcessesBefore": rust_before,
        "rustProcessesAfter": rust_after,
    }
    require(report["packageUnchanged"], "Selected package changed during the demo")
    require(not rust_after, "Rust advisory process appeared during the deterministic policy demo")
    write_json(evidence / "results.json", report)
    for path in evidence.rglob("*"):
        path.chmod(0o700 if path.is_dir() else 0o600)
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence", required=True, type=Path)
    parser.add_argument("--dcg-home", type=Path,
                        help="Validated DCG package; overrides DCG_HOME")
    args = parser.parse_args()
    os.umask(0o077)
    evidence = prepare(args.evidence)
    try:
        validated = select_and_validate(args.dcg_home, required_capabilities=PHASE1_CAPABILITIES)
        report = run(evidence, Path(validated["path"]), validated)
        print("PASS:", evidence / "results.json")
        for pack in ("baseline", "strict", "relaxed"):
            row = report["scenarios"][pack]
            print(f"{pack}: {row['status']} ({row['enumAddition']})")
    except BaseException as error:
        write_json(evidence / "failure.json", {"result": "INCOMPLETE", "error": str(error)})
        raise


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print("Policy-pack rehearsal failed:", error, file=sys.stderr)
        raise SystemExit(1)
