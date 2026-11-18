import importlib.util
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
