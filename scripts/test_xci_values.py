#!/usr/bin/env python3
"""Exercise the XCI BAR gate with temporary files, without invoking Vivado."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


CHECKER = Path(__file__).with_name("check_xci_value.py")
SPIRIT = "http://www.spiritconsortium.org/XMLSchema/SPIRIT/1685-2009"
REFERENCE = "PARAM_VALUE.pf0_bar0_size"


def json_xci(component=None, model=None):
    return {"schema": "xilinx.com:schema:json_instance:1.0", "ip_inst": {
        "parameters": {"component_parameters": component or {},
                       "model_parameters": model or {}}}}


def xml_xci(entries):
    return (f'<spirit:design xmlns:spirit="{SPIRIT}">'
            '<spirit:componentInstances><spirit:componentInstance>'
            '<spirit:configurableElementValues>' + entries +
            '</spirit:configurableElementValues></spirit:componentInstance>'
            '</spirit:componentInstances></spirit:design>')


def xml_entry(reference, value, tag="configurableElementValue"):
    return f'<spirit:{tag} spirit:referenceId="{reference}">{value}</spirit:{tag}>'


class XciValues(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.path = Path(self.directory.name) / "generated BAR.xci"

    def check(self, source, reference=REFERENCE, expected="128", succeeds=True):
        if isinstance(source, dict):
            source = json.dumps(source)
        if source is not None:
            self.path.write_text(source, encoding="utf-8")
        result = subprocess.run(
            [sys.executable, str(CHECKER), str(self.path), "XDMA PCIe hard block",
             reference, expected], capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(result.returncode, 0 if succeeds else 1, result.stderr)
        self.assertEqual(result.stdout, "")
        if succeeds:
            self.assertEqual(result.stderr, "")
        else:
            self.assertIn("invalid PCIe BAR map", result.stderr)
            self.assertIn("XDMA PCIe hard block", result.stderr)
            self.assertIn(str(self.path), result.stderr)
            self.assertIn(f"Expected {reference}={expected!r}", result.stderr)
            self.assertIn("Actual value", result.stderr)
            self.assertNotIn("Traceback", result.stderr)
        return result

    def test_valid_xml_component_and_model_values(self):
        source = xml_xci(xml_entry(REFERENCE, "128") + xml_entry(
            "MODELPARAM_VALUE.PF0_BAR0_APERTURE_SIZE", "0x00A"))
        self.check(source)
        self.check(source, "MODELPARAM_VALUE.PF0_BAR0_APERTURE_SIZE", "0x00A")

    def test_xml_config_element_and_unqualified_reference(self):
        source = xml_xci(xml_entry(REFERENCE, "128", "configElement"))
        self.check(source)
        self.check(source.replace("spirit:referenceId", "referenceId"))

    def test_valid_json_component_and_model_values(self):
        source = json_xci({"pf0_bar0_size": [{"value": "128", "usage": "all"}],
                           "pf0_bar0_enabled": [{"value": "true"}]},
                          {"PF0_BAR0_APERTURE_SIZE": [{"value": "0x00A"}]})
        self.check(source)
        self.check(source, "PARAM_VALUE.pf0_bar0_enabled", "true")
        self.check(source, "MODELPARAM_VALUE.PF0_BAR0_APERTURE_SIZE", "0x00A")

    def test_parameter_namespaces_are_not_interchangeable(self):
        source = json_xci({"pf0_bar0_size": [{"value": "128"}]},
                          {"pf0_bar0_size": [{"value": "64"}]})
        self.check(source)
        self.check(source, "MODELPARAM_VALUE.pf0_bar0_size", "64")
        self.check(json_xci(model={"pf0_bar0_size": [{"value": "128"}]}),
                   succeeds=False)

    def test_incorrect_bar_size_rejected_in_both_formats(self):
        for source in (xml_xci(xml_entry(REFERENCE, "64")),
                       json_xci({"pf0_bar0_size": [{"value": "64"}]})):
            with self.subTest(source=source):
                self.assertIn("Actual value: '64'", self.check(
                    source, succeeds=False).stderr)

    def test_exact_comparison_has_no_numeric_or_whitespace_normalization(self):
        for value in ("0x080", "0128", "128.0", " 128", "128 "):
            for source in (xml_xci(xml_entry(REFERENCE, value)),
                           json_xci({"pf0_bar0_size": [{"value": value}]})):
                with self.subTest(value=value, source=source):
                    self.check(source, succeeds=False)
        self.check(json_xci(model={"PF0_BAR0_APERTURE_SIZE": [{"value": "0x0A"}]}),
                   "MODELPARAM_VALUE.PF0_BAR0_APERTURE_SIZE", "0x00A", False)

    def test_missing_file_is_rejected(self):
        self.check(None, succeeds=False)

    def test_missing_json_fields_are_rejected(self):
        for source in ({}, {"ip_inst": {}}, {"ip_inst": {"parameters": {}}},
                       json_xci(), json_xci({"pf0_bar0_size": [{}]})):
            with self.subTest(source=source):
                self.check(source, succeeds=False)

    def test_malformed_json_structures_are_rejected(self):
        for records in ([], [{"value": "128"}, {"value": "128"}],
                        [{"value": "128"}, {"value": "64"}],
                        {"value": "128"}, ["128"], [None],
                        [{"value": 128}], [{"value": True}],
                        [{"value": None}], [{"value": ["128"]}]):
            with self.subTest(records=records):
                self.check(json_xci({"pf0_bar0_size": records}), succeeds=False)
        for source in ('[]', '{"ip_inst": []}', '{"ip_inst": {"parameters": []}}'):
            with self.subTest(source=source):
                self.check(source, succeeds=False)

    def test_duplicate_json_keys_are_rejected(self):
        source = json.dumps(json_xci({"pf0_bar0_size": [{"value": "128"}]}))
        for duplicated in (source.replace('"value": "128"',
                                           '"value": "64", "value": "128"'),
                           source.replace('"pf0_bar0_size":',
                                           '"pf0_bar0_size": [], "pf0_bar0_size":'),
                           source.replace('"ip_inst":', '"ip_inst": {}, "ip_inst":')):
            with self.subTest(source=duplicated):
                result = self.check(duplicated, succeeds=False)
                self.assertIn("duplicate JSON key", result.stderr)

    def test_missing_and_duplicate_xml_values_are_rejected(self):
        for entries in ("", xml_entry("PARAM_VALUE.pf0_bar1_size", "128"),
                        xml_entry(REFERENCE, "128") * 2,
                        xml_entry(REFERENCE, "64") + xml_entry(REFERENCE, "128")):
            with self.subTest(entries=entries):
                self.check(xml_xci(entries), succeeds=False)

    def test_ambiguous_xml_reference_and_nested_value_are_rejected(self):
        source = xml_xci(xml_entry(REFERENCE, "128"))
        self.check(source.replace('spirit:referenceId=',
                                  'referenceId="PARAM_VALUE.other" spirit:referenceId='),
                   succeeds=False)
        self.check(xml_xci(xml_entry(REFERENCE, "128<child/>")), succeeds=False)

    def test_malformed_documents_are_rejected(self):
        for source in ("", "not an XCI", "{", "<broken>",
                       xml_xci(xml_entry(REFERENCE, "128")) + "trailing text",
                       json.dumps(json_xci({"pf0_bar0_size": [{"value": "128"}]})) + "{}",
                       '{"unused": NaN, "ip_inst": {}}'):
            with self.subTest(source=source):
                self.check(source, succeeds=False)

    def test_unknown_reference_is_rejected(self):
        for reference in ("pf0_bar0_size", "UNKNOWN.pf0_bar0_size", "PARAM_VALUE."):
            with self.subTest(reference=reference):
                self.check(json_xci(), reference=reference, succeeds=False)


if __name__ == "__main__":
    unittest.main()
