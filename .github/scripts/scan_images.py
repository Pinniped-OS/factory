#!/usr/bin/env python3
"""Build the stable scan matrix and scan one tag on its listed architectures."""

import contextlib
import hashlib
import io
import json
import os
import subprocess
import sys
from pathlib import Path

import matrix


def scan_matrix():
    output = io.StringIO()
    with contextlib.redirect_stdout(output):
        matrix.main()
    merge = json.loads(output.getvalue().splitlines()[1].removeprefix("merge="))
    entries = [
        {**entry, "scan_tag": tag}
        for entry in merge["include"]
        for tag in (entry["tag"], entry["alias"])
    ]
    return {"include": entries}


def scan(ref, arches, directory, summary):
    inspected = subprocess.run(
        ["skopeo", "inspect", "--raw", f"docker://{ref}"],
        capture_output=True,
    )
    if inspected.returncode:
        error = inspected.stderr.decode(errors="replace").strip()
        if any(message in error.lower() for message in (
            "manifest unknown", "name unknown", "invalid status code from registry 403",
        )):
            print(f"::warning::{ref} is unavailable or access was denied; skipping: {error}")
            summary.write(f"### {ref}\n\nSkipped: tag unavailable or access denied.\n")
            return False
        raise RuntimeError(f"Unable to inspect {ref}: {error}")

    digest = hashlib.sha256(inspected.stdout).hexdigest()
    digest_ref = f"{ref.rsplit(':', 1)[0]}@sha256:{digest}"
    reports = []
    counts = []
    for arch in arches:
        platform = matrix.ARCHES[arch]["platform"]
        report_path = directory / f"{arch}.json"
        subprocess.run(
            ["trivy", "image", "--image-src", "remote", "--platform", platform,
             "--scanners", "vuln", "--exit-code", "0", "--format", "json",
             "--timeout", "30m", "--output", str(report_path), digest_ref],
            check=True,
        )
        report = json.loads(report_path.read_text())
        results = report.get("Results") or []
        counts.append((arch, sum(len(result.get("Vulnerabilities") or []) for result in results)))
        for result in results:
            result["Target"] = f"{arch}/{result['Target']}"
            for vulnerability in result.get("Vulnerabilities") or []:
                if vulnerability.get("PkgPath"):
                    vulnerability["PkgPath"] = f"{arch}/{vulnerability['PkgPath']}"
        reports.append(report)

    combined = reports[0]
    combined["Results"] = [result for report in reports for result in (report.get("Results") or [])]
    combined_path = directory / "combined.json"
    combined_path.write_text(json.dumps(combined))
    subprocess.run(
        ["trivy", "convert", "--format", "sarif", "--output", str(directory / "results.sarif"),
         str(combined_path)],
        check=True,
    )
    summary.write(f"### {ref}\n\n")
    for arch, count in counts:
        summary.write(f"- {arch}: {count} vulnerability findings\n")
    return True


def main():
    if sys.argv[1] == "matrix":
        entries = scan_matrix()
        print("matrix=" + json.dumps(entries))
        print(f"has_targets={str(bool(entries['include'])).lower()}")
    elif sys.argv[1] == "scan":
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
            scanned = scan(os.environ["IMAGE_REF"], os.environ["ARCHES"].split(),
                           Path(os.environ["RUNNER_TEMP"]), summary)
        with open(os.environ["GITHUB_OUTPUT"], "a") as output:
            print(f"scanned={str(scanned).lower()}", file=output)
    else:
        sys.exit("expected matrix or scan")


if __name__ == "__main__":
    main()
