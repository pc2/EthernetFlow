#!/usr/bin/env python3
"""Extract the routed utilization of every compute unit and the timing of every EthernetFlow core of the collected hardware images."""

import argparse
import json
import os
import re
import subprocess
import tempfile
from pathlib import Path

RESOURCES = ("LUT", "REG", "BRAM", "DSP", "URAM")
# Columns of the hierarchical utilization report, a BRAM counts as one RAMB36 or two RAMB18.
HIERARCHY_COLUMNS = {"LUT": "Total LUTs", "REG": "FFs", "URAM": "URAM"}
HIERARCHY_REPORT = re.compile(r"^(ethernet_flow_[0-9]+)_hierarchy_util_routed\.rpt$")
TIMING_REPORT = re.compile(r"^(ethernet_flow_[0-9]+)_timing_routed\.tsv$")
CDC_REPORT = re.compile(r"^(ethernet_flow_[0-9]+)_cdc_routed\.rpt$")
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


def hierarchy(text):
    """Rows of a hierarchical utilization report, the depth counts the levels below the reported cell."""
    lines = text.splitlines()
    start = next((index for index, line in enumerate(lines)
                  if line.startswith("|") and line.split("|")[1].strip() == "Instance"), None)
    if start is None:
        raise ValueError("expected a utilization by hierarchy table")
    header = [cell.strip() for cell in lines[start].split("|")[1:-1]]
    dsp = next((name for name in ("DSP Blocks", "DSP48 Blocks") if name in header), None)
    missing = [name for name in ("Instance", "Module", "RAMB36", "RAMB18", *HIERARCHY_COLUMNS.values()) if name not in header]
    if dsp is None or missing:
        raise ValueError("unexpected hierarchy columns " + ", ".join(header))
    rows, path, margin = [], [], None
    for line in lines[start + 1:]:
        if line.startswith("+"):
            continue
        if not line.startswith("|"):
            break
        cells = line.split("|")[1:-1]
        instance = cells[0].rstrip()
        indent = len(instance) - len(instance.lstrip())
        margin = indent if margin is None else margin
        depth = (indent - margin) // 2
        name = instance.strip()
        # The report names the logic of a cell outside its children in parentheses.
        own = depth > 0 and name.startswith("(") and name.endswith(")")
        path = path[:depth] + [name]
        value = {column: float(cells[header.index(column)]) for column in ("RAMB36", "RAMB18", dsp, *HIERARCHY_COLUMNS.values())}
        resources = {key: value[column] for key, column in HIERARCHY_COLUMNS.items()}
        resources["BRAM"] = value["RAMB36"] + value["RAMB18"] / 2
        resources["DSP"] = value[dsp]
        rows.append({"path": "/".join(path[1:depth] if own else path[1:]), "module": cells[header.index("Module")].strip(),
                     "depth": depth, "own": own, "resources": resources})
    if not rows or rows[0]["depth"] != 0:
        raise ValueError("expected the reported cell in the first row")
    return rows


def number(text):
    """A number of a Vivado report, an empty field has none."""
    return float(text) if text.strip() else None


def timing(text):
    """Clocks and worst paths of a core from the timing table that the route hook writes."""
    clocks, paths = [], []
    for line in text.splitlines():
        if not line.strip():
            continue
        fields = line.split("\t")
        if fields[0] == "clock" and len(fields) == 5:
            clocks.append({"role": fields[2], "clock": fields[3], "period_ns": float(fields[4])})
        elif fields[0] == "path" and len(fields) == 11:
            paths.append({"scope": fields[2], "check": fields[3], "start_clock": fields[4], "end_clock": fields[5],
                          "requirement_ns": number(fields[6]), "slack_ns": number(fields[7]),
                          "logic_levels": int(fields[8]) if fields[8].strip() else None,
                          "startpoint": fields[9], "endpoint": fields[10]})
        else:
            raise ValueError("unexpected timing row " + line)
    return {"clocks": clocks, "paths": paths}


def crossings(text):
    """Endpoints per severity and clock pair from the summary of report_cdc, whose columns follow the dashes below the header."""
    lines = text.splitlines()
    start = next((index for index, line in enumerate(lines[:-1])
                  if line.split()[:1] == ["Severity"] and re.fullmatch(r"\s*-+(\s+-+)*\s*", lines[index + 1])), None)
    if start is None:
        raise ValueError("expected a clock domain crossing summary")
    spans = [match.span() for match in re.finditer(r"-+", lines[start + 1])]
    bounds = [(begin, spans[index + 1][0] if index + 1 < len(spans) else None) for index, (begin, _) in enumerate(spans)]
    header = [lines[start][begin:end].strip() for begin, end in bounds]
    missing = [name for name in ("Severity", "Source Clock", "Destination Clock", "CDC Type", "Exceptions", "Endpoints")
               if name not in header]
    if missing:
        raise ValueError("unexpected crossing columns " + ", ".join(header))
    rows = []
    for line in lines[start + 2:]:
        if not line.strip():
            break
        cells = [line[begin:end].strip() for begin, end in bounds]
        rows.append({"severity": cells[header.index("Severity")], "source_clock": cells[header.index("Source Clock")],
                     "destination_clock": cells[header.index("Destination Clock")], "type": cells[header.index("CDC Type")],
                     "exceptions": cells[header.index("Exceptions")], "endpoints": int(cells[header.index("Endpoints")])})
    return rows


def kernel_resources(report, metadata, cores=None):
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
            **(cores or {}).get(unit["compute_unit"], {}),
        } for unit in sorted(units, key=lambda unit: unit["compute_unit"])],
    }


def core_reports(directory):
    """Hierarchical utilization, timing and clock domain crossings of every EthernetFlow compute unit that the implementation reported."""
    cores = {}
    for key, pattern, parse in (("hierarchy", HIERARCHY_REPORT, hierarchy), ("timing", TIMING_REPORT, timing),
                                ("crossings", CDC_REPORT, crossings)):
        for path in sorted(directory.glob("_x_link/**/*")):
            match = pattern.match(path.name)
            if not match:
                continue
            core = cores.setdefault(match.group(1), {})
            if key in core:
                raise ValueError("expected one " + key + " report of " + match.group(1))
            try:
                core[key] = parse(path.read_text())
            except ValueError as error:
                # The crossing summary is the text report of Vivado, a changed layout loses only its table in the book.
                if key != "crossings":
                    raise
                print("WARNING: no crossing summary of " + match.group(1) + ": " + str(error))
    return cores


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
            summary = kernel_resources(json.loads(report.read_text()), json.loads(metadata.read_text()),
                                       core_reports(directory))
        (directory / "kernel-resources.json").write_text(json.dumps(summary, indent=2) + "\n")
        print("Collected routed kernel resources for " + result["combination_id"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("results_file", type=Path)
    collect_resources(parser.parse_args().results_file)
