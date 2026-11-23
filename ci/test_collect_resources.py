import contextlib
import importlib.util
import io
import tempfile
import unittest
from pathlib import Path


spec = importlib.util.spec_from_file_location("collect_resources", str(Path(__file__).with_name("collect-resources.py")))
collector = importlib.util.module_from_spec(spec)
spec.loader.exec_module(collector)


def unit(name, kernel=None, state="routed", value=10):
    return dict(compute_unit=name, kernel=kernel or name, design_state=state, LUT=value, REG=value, BRAM=value,
                DSP=0, URAM=None)


def slr_row(name, slr, used):
    return dict(compute_unit=name, slr=slr, resource="LUT", used=used, available=1000)


METADATA = {"system_diagram_metadata": {"xclbin": {"user_regions": [{"available_resources": {
    "LUT": "1000", "REG": "2000", "BRAM": "30", "DSP": "40", "URAM": "",
    "by_SLR": [{"name": "SLR0", "URAM": "320"}, {"name": "SLR1", "URAM": "320"}]}}]}}}


def report(units, slr_rows=()):
    return {"0": {"system diagram compute units": units, "system diagram slr resources": list(slr_rows)}}


HIERARCHY = """\
| Tool Version : Vivado v.2023.2 (lin64) Build 4029153 Fri Oct 13 20:13:54 MDT 2023
| Design State : Routed
---------------------------------------------------------------------------------------------------

1. Utilization by Hierarchy
---------------------------

+-----------------------------+------------------+------------+------------+---------+------+-------+--------+--------+------+------------+
|           Instance          |      Module      | Total LUTs | Logic LUTs | LUTRAMs | SRLs |  FFs  | RAMB36 | RAMB18 | URAM | DSP Blocks |
+-----------------------------+------------------+------------+------------+---------+------+-------+--------+--------+------+------------+
| level0_i/ulp/eth_0/inst     |  ethernet_flow_0 |       7000 |       6000 |     900 |  100 | 43000 |     40 |      6 |    0 |          0 |
|   (inst)                    |  ethernet_flow_0 |        100 |        100 |       0 |    0 |  1000 |      0 |      0 |    0 |          0 |
|   ethernet_flow_io_0        | ethernet_flow_io |       2900 |       2000 |     900 |    0 | 12000 |     40 |      2 |    0 |          0 |
|     (ethernet_flow_io_0)    | ethernet_flow_io |        400 |        400 |       0 |    0 |  2000 |      0 |      0 |    0 |          0 |
|     rx_fifo                 |    xpm_fifo_axis |       2500 |       1600 |     900 |    0 | 10000 |     40 |      2 |    0 |          0 |
|   cmac_usplus_0             |    cmac_usplus_0 |       4000 |       3900 |       0 |  100 | 30000 |      0 |      4 |    0 |          0 |
+-----------------------------+------------------+------------+------------+---------+------+-------+--------+--------+------+------------+
"""


class HierarchyTests(unittest.TestCase):
    def test_every_cell_keeps_its_path_depth_and_resources(self):
        rows = collector.hierarchy(HIERARCHY)
        self.assertEqual([(row["path"], row["depth"], row["own"]) for row in rows],
                         [("", 0, False), ("", 1, True), ("ethernet_flow_io_0", 1, False),
                          ("ethernet_flow_io_0", 2, True), ("ethernet_flow_io_0/rx_fifo", 2, False),
                          ("cmac_usplus_0", 1, False)])
        self.assertEqual(rows[2]["module"], "ethernet_flow_io")
        self.assertEqual(rows[4]["resources"], {"LUT": 2500, "REG": 10000, "URAM": 0, "BRAM": 41, "DSP": 0})

    def test_a_report_without_the_hierarchy_table_is_rejected(self):
        with self.assertRaises(ValueError):
            collector.hierarchy(HIERARCHY.replace("Instance", "Name"))

    def test_the_hierarchy_of_a_compute_unit_joins_its_routed_totals(self):
        result = collector.kernel_resources(report([unit("ethernet_flow_0"), unit("eth_send_0", "eth_send")]), METADATA,
                                            {"ethernet_flow_0": {"hierarchy": collector.hierarchy(HIERARCHY)}})
        self.assertEqual(len(result["compute_units"][1]["hierarchy"]), 6)
        self.assertNotIn("hierarchy", result["compute_units"][0])


TIMING = """\
clock\tethernet_flow_0\tkernel\tclk_kernel\t3.333
clock\tethernet_flow_0\tmac_tx\ttxoutclk_out[0]\t3.103
path\tethernet_flow_0\tinside\tsetup\tclk_kernel\tclk_kernel\t3.333\t0.412\t4\tcore/monitor/a_reg/C\tcore/monitor/b_reg/D
path\tethernet_flow_0\ttx_axis\thold\tclk_kernel\tclk_kernel\t0.000\t0.010\t0\tsend/out_reg/C\tcore/tx_slice/m_data_reg[0]/D
"""

CROSSINGS = """\
CDC Report

Table of Contents
-----------------
1. Summary

1. Summary
----------

Severity  Source Clock     Destination Clock  CDC Type         Exceptions            Endpoints  Safe  Unknown  No ASYNC_REG
--------  ---------------  -----------------  ---------------  --------------------  ---------  ----  -------  ------------
Info      clk_kernel       txoutclk_out[0]    Safe             Max Delay Datap Only        120   120        0             0
Warning   txoutclk_out[0]  clk_kernel         No Common Clock  Asynch Clock Groups           2     0        2             0

"""


class TimingTests(unittest.TestCase):
    def test_the_timing_table_keeps_the_clocks_and_the_worst_paths(self):
        result = collector.timing(TIMING)
        self.assertEqual(result["clocks"][1], {"role": "mac_tx", "clock": "txoutclk_out[0]", "period_ns": 3.103})
        self.assertEqual([(path["scope"], path["check"], path["slack_ns"], path["logic_levels"]) for path in result["paths"]],
                         [("inside", "setup", 0.412, 4), ("tx_axis", "hold", 0.01, 0)])
        self.assertEqual(result["paths"][1]["endpoint"], "core/tx_slice/m_data_reg[0]/D")

    def test_an_unknown_timing_row_is_rejected(self):
        with self.assertRaises(ValueError):
            collector.timing("route\tethernet_flow_0\n")


class CrossingTests(unittest.TestCase):
    def test_the_crossing_summary_counts_the_endpoints_per_clock_pair(self):
        rows = collector.crossings(CROSSINGS)
        self.assertEqual([(row["severity"], row["source_clock"], row["destination_clock"], row["endpoints"]) for row in rows],
                         [("Info", "clk_kernel", "txoutclk_out[0]", 120), ("Warning", "txoutclk_out[0]", "clk_kernel", 2)])
        self.assertEqual((rows[1]["type"], rows[1]["exceptions"]), ("No Common Clock", "Asynch Clock Groups"))

    def test_a_report_without_the_summary_table_is_rejected(self):
        with self.assertRaises(ValueError):
            collector.crossings(CROSSINGS.replace("Severity", "Level"))


class CoreReportTests(unittest.TestCase):
    def test_every_report_of_a_core_joins_its_compute_unit(self):
        with tempfile.TemporaryDirectory() as temporary:
            reports = Path(temporary) / "_x_link" / "link" / "impl_1"
            reports.mkdir(parents=True)
            (reports / "ethernet_flow_0_hierarchy_util_routed.rpt").write_text(HIERARCHY)
            (reports / "ethernet_flow_0_timing_routed.tsv").write_text(TIMING)
            (reports / "ethernet_flow_0_cdc_routed.rpt").write_text(CROSSINGS)
            (reports / "ethernet_flow_0_cdc_findings_routed.rpt").write_text("findings")
            cores = collector.core_reports(Path(temporary))
        self.assertEqual(sorted(cores), ["ethernet_flow_0"])
        self.assertEqual(sorted(cores["ethernet_flow_0"]), ["crossings", "hierarchy", "timing"])
        result = collector.kernel_resources(report([unit("ethernet_flow_0")]), METADATA, cores)
        self.assertEqual(len(result["compute_units"][0]["timing"]["paths"]), 2)

    def test_an_unreadable_crossing_summary_loses_only_its_table(self):
        with tempfile.TemporaryDirectory() as temporary:
            reports = Path(temporary) / "_x_link"
            reports.mkdir()
            (reports / "ethernet_flow_1_timing_routed.tsv").write_text(TIMING)
            (reports / "ethernet_flow_1_cdc_routed.rpt").write_text("CDC Report\n")
            with contextlib.redirect_stdout(io.StringIO()):
                cores = collector.core_reports(Path(temporary))
        self.assertEqual(sorted(cores["ethernet_flow_1"]), ["timing"])

    def test_an_unreadable_timing_table_is_rejected(self):
        with tempfile.TemporaryDirectory() as temporary:
            reports = Path(temporary) / "_x_link"
            reports.mkdir()
            (reports / "ethernet_flow_0_timing_routed.tsv").write_text("route\n")
            with self.assertRaises(ValueError):
                collector.core_reports(Path(temporary))


class KernelResourcesTests(unittest.TestCase):
    def test_every_routed_compute_unit_is_listed_with_its_slr(self):
        result = collector.kernel_resources(report(
            [unit("ethernet_flow_0"), unit("ethernet_flow_0", state="synthesized", value=100),
             unit("eth_send_0", "eth_send", value=12)],
            [slr_row("ethernet_flow_0", "SLR2", 7), slr_row("ethernet_flow_0", "SLR0", 0), slr_row("eth_send_0", "SLR2", 3)]),
            METADATA)
        self.assertEqual([cu["name"] for cu in result["compute_units"]], ["eth_send_0", "ethernet_flow_0"])
        self.assertEqual([cu["resources"]["LUT"] for cu in result["compute_units"]], [12, 10])
        self.assertEqual([cu["slr"] for cu in result["compute_units"]], ["SLR2", "SLR2"])
        self.assertEqual(result["compute_units"][1]["resources"]["URAM"], 0)

    def test_available_uram_adds_up_the_slrs_when_the_region_lacks_it(self):
        available = collector.available_resources(METADATA)
        self.assertEqual(available, {"LUT": 1000, "REG": 2000, "BRAM": 30, "DSP": 40, "URAM": 640})

    def test_an_image_without_ethernet_flow_cores_is_rejected(self):
        with self.assertRaises(ValueError):
            collector.kernel_resources(report([unit("eth_send_0", "eth_send")]), METADATA)

    def test_a_compute_unit_cannot_be_counted_twice(self):
        with self.assertRaises(ValueError):
            collector.kernel_resources(report([unit("ethernet_flow_0"), unit("ethernet_flow_0")]), METADATA)

    def test_appended_reports_cannot_reuse_stale_measurements(self):
        with self.assertRaises(ValueError):
            collector.kernel_resources({"0": {}, "1": {}}, METADATA)


if __name__ == "__main__":
    unittest.main()
