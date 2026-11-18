#!/usr/bin/env python3
"""Extract the routed utilization of every compute unit of the collected hardware images."""

import argparse
import json
import os
import subprocess
import tempfile
from pathlib import Path

RESOURCES = ("LUT", "REG", "BRAM", "DSP", "URAM")
# The report parser of the AuroraFlow analysis at a fixed commit.
REPORT_PARSER = os.environ.get(
    "ETHERNET_FLOW_VITIS_REPORT_SPEC",
    "report-parser-vitis @ git+https://git.uni-paderborn.de/papeg/report-parser-vitis.git"
    "@071d4e4186c6bb5f8581c11b479df987812862b7")


def available_resources(metadata):
    """Resources the shell leaves to the kernels, the platform lists URAM only per SLR."""
    regions = metadata["system_diagram_metadata"]["xclbin"]["user_regions"]
    if len(regions) != 1:
        raise ValueError("expected one user region")
    available = regions[0]["available_resources"]
    return {key: float(available.get(key) or sum(float(slr.get(key) or 0) for slr in available.get("by_SLR", [])))
            for key in RESOURCES}


def kernel_resources(report, metadata):
    if set(report) != {"0"}:
        raise ValueError("expected one parsed report")
    report = report["0"]
    units = [unit for unit in report["system diagram compute units"] if unit["design_state"] == "routed"]
    names = [unit["compute_unit"] for unit in units]
    if len(set(names)) != len(names):
        raise ValueError("expected one routed utilization per compute unit")
    if not any(name.startswith("ethernet_flow_") for name in names):
        raise ValueError("expected the EthernetFlow cores")
    slrs = {}
    for row in report["system diagram slr resources"]:
        if row["used"]:
            slrs.setdefault(row["compute_unit"], set()).add(row["slr"])
    return {
        "schema_version": 1,
        "design_state": "routed",
        "available": available_resources(metadata),
        "compute_units": [{
            "name": unit["compute_unit"],
            "kernel": unit["kernel"],
            "slr": "+".join(sorted(slrs.get(unit["compute_unit"], ()))),
            "resources": {key: float(unit[key] or 0) for key in RESOURCES},
        } for unit in sorted(units, key=lambda unit: unit["compute_unit"])],
    }


def collect_resources(results_file):
    root = results_file.resolve().parent
    for result in json.loads(results_file.read_text())["results"]:
        local = result.get("local") or {}
        if result["job_name"] != "hw-build" or local.get("kind") != "success":
            continue
        directory = (root / local["result_path"]).resolve()
        if root not in directory.parents:
            raise ValueError("result directory escapes the collection")
        images = sorted(directory.glob("*.xclbin"))
        if len(images) != 1:
            raise ValueError("expected one hardware image in " + str(directory))
        with tempfile.TemporaryDirectory(prefix="kernel-resources-") as temporary:
            metadata = Path(temporary) / "system_diagram.json"
            subprocess.run(["xclbinutil", "--input", str(images[0]),
                            "--dump-section", "SYSTEM_METADATA:RAW:" + str(metadata)],
                           check=True, stdout=subprocess.DEVNULL)
            report = Path(temporary) / "vitis-report.json"
            subprocess.run(["uv", "tool", "run", "--python", "3.12", "--from", REPORT_PARSER,
                            "parse-vitis-report", str(metadata), "-o", str(report)],
                           check=True, stdout=subprocess.DEVNULL)
            summary = kernel_resources(json.loads(report.read_text()), json.loads(metadata.read_text()))
        (directory / "kernel-resources.json").write_text(json.dumps(summary, indent=2) + "\n")
        print("Collected routed kernel resources for " + result["combination_id"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("results_file", type=Path)
    collect_resources(parser.parse_args().results_file)
