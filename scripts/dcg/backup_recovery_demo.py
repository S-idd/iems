#!/usr/bin/env python3
"""Prove live SQLite backup and recovery of an isolated packaged DCG service."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import secrets
import shutil
import sqlite3
import sys

from dcg_package import PHASE1_CAPABILITIES, select_and_validate
from service_registry_demo import (free_port, inventory, poll_run, request, rust_processes,
                                   start_service, stop_owned, wait_port_released, write_private)


ROOT = Path(__file__).resolve().parents[2]
REHEARSALS = ROOT / ".dcg/rehearsals"


def require(value: object, message: str) -> None:
    if not value:
        raise RuntimeError(message)


def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def integrity(path: Path) -> str:
    with sqlite3.connect(path) as connection:
        return connection.execute("PRAGMA integrity_check").fetchone()[0]


def backup(source: Path, destination: Path) -> None:
    with sqlite3.connect(source) as source_db, sqlite3.connect(destination) as backup_db:
        source_db.backup(backup_db)


def prepare(path: Path) -> Path:
    REHEARSALS.mkdir(parents=True, exist_ok=True, mode=0o700)
    target = path.absolute()
    require(target.parent.resolve() == REHEARSALS.resolve(), "Evidence must be directly under .dcg/rehearsals")
    require(target.name.startswith("backup-recovery-"), "Evidence name must start with backup-recovery-")
    target.mkdir(mode=0o700, exist_ok=False)
    return target.resolve()


def run(package: Path, validated: dict, evidence: Path) -> dict:
    require(not rust_processes(), "Stop the Rust advisory process before this deterministic rehearsal")
    package_before = inventory(package)
    runtime = evidence / "runtime"
    runtime.mkdir(mode=0o700)
    shutil.copytree(package / "contracts", runtime / "contracts")
    quarantine = evidence / "quarantine"
    quarantine.mkdir(mode=0o700)
    database = runtime / "checks.db"
    backup_file = evidence / "checks-live-backup.db"
    username, password = "iems-demo", secrets.token_hex(32)
    credentials = username + ":" + password
    first_port, second_port = free_port(), free_port()
    while second_port == first_port:
        second_port = free_port()
    process = None
    run_id = None
    original = None
    try:
        first_base = f"http://127.0.0.1:{first_port}"
        process, _ = start_service(package, runtime, first_port, username, password,
                                   evidence / "service-before-backup.log")
        _, accepted = request(first_base, credentials, "POST", "/checks", {
            "contractId": "orders.created", "baseVersion": "v1", "candidateVersion": "v2",
            "mode": "BACKWARD", "commitSha": "backup-recovery-demo", "triggeredBy": "iems-demo",
        }, 202)
        run_id = accepted["runId"]
        original, states = poll_run(first_base, credentials, run_id)
        require(original["status"] in ("PASS", "FAIL"), "Check did not reach a deterministic terminal result")
        backup(database, backup_file)
        require(integrity(backup_file) == "ok", "Live SQLite backup failed integrity_check")
        backup_sha = sha(backup_file)
        stop_owned(process)
        process = None
        require(wait_port_released(first_port), "First owned service port was not released")

        lost = quarantine / "checks-before-restore.db"
        database.rename(lost)
        for suffix in ("-wal", "-shm"):
            sidecar = Path(str(database) + suffix)
            if sidecar.exists():
                sidecar.rename(quarantine / sidecar.name)
        shutil.copyfile(backup_file, database)
        require(integrity(database) == "ok", "Restored SQLite database failed integrity_check")

        second_base = f"http://127.0.0.1:{second_port}"
        process, _ = start_service(package, runtime, second_port, username, password,
                                   evidence / "service-after-restore.log")
        _, restored = request(second_base, credentials, "GET", "/checks/" + run_id)
        require(restored == original, "Restored service did not return the original check exactly")
        _, checks = request(second_base, credentials, "GET", "/checks?commitSha=backup-recovery-demo")
        require(len(checks) == 1 and checks[0]["runId"] == run_id,
                "Restored check history contains an unexpected row set")
        result = {
            "result": "PASS", "aiEnabled": False, "storage": "isolated SQLite",
            "runId": run_id, "deterministicStatus": original["status"], "states": states,
            "liveBackup": str(backup_file), "backupSha256": backup_sha,
            "backupIntegrity": integrity(backup_file), "restoredIntegrity": integrity(database),
            "restoredRunExact": restored == original, "restoredRowCount": len(checks),
            "quarantinedOriginal": str(lost), "normalIemsDataUsed": False,
            "package": str(package), "packageValidation": validated,
            "privateEvidence": True, "safeForLiveDemo": True,
        }
        return result
    finally:
        if process is not None:
            stop_owned(process)
        require(wait_port_released(first_port) and wait_port_released(second_port),
                "An owned service port was not released")
        require(package_before == inventory(package), "Selected package changed during recovery drill")
        require(not rust_processes(), "Rust advisory process appeared during no-AI recovery drill")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence", required=True, type=Path)
    parser.add_argument("--dcg-home", required=True, type=Path)
    args = parser.parse_args()
    os.umask(0o077)
    evidence = prepare(args.evidence)
    try:
        validated = select_and_validate(args.dcg_home, required_capabilities=PHASE1_CAPABILITIES)
        result = run(Path(validated["path"]), validated, evidence)
        write_private(evidence / "results.json", result)
        for path in evidence.rglob("*"):
            path.chmod(0o700 if path.is_dir() else 0o600)
        print("PASS:", evidence / "results.json")
        print("live backup integrity: ok")
        print("restored run:", result["runId"], result["deterministicStatus"])
    except BaseException as error:
        write_private(evidence / "failure.json", {"result": "INCOMPLETE", "error": str(error)})
        raise


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print("Backup/recovery rehearsal failed:", error, file=sys.stderr)
        raise SystemExit(1)
