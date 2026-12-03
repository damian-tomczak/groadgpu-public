#!/usr/bin/env python3
"""Require one exact PCIe BAR parameter in an XML or JSON Vivado XCI."""

import argparse
import json
from pathlib import Path
import sys
import xml.etree.ElementTree as ET


class XciError(ValueError):
    """The requested configuration cannot be determined unambiguously."""


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise XciError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


def reject_constant(value):
    raise XciError(f"invalid JSON constant {value!r}")


def json_value(source, parameter_group, parameter_name):
    value = json.loads(source, object_pairs_hook=unique_object,
                       parse_constant=reject_constant)
    path = []
    for key in ("ip_inst", "parameters", parameter_group, parameter_name):
        path.append(key)
        if not isinstance(value, dict):
            raise XciError(f"expected JSON object before {'.'.join(path)}")
        if key not in value:
            raise XciError(f"missing JSON field {'.'.join(path)}")
        value = value[key]
    location = '.'.join(path)
    if not isinstance(value, list) or len(value) != 1:
        raise XciError(f"{location} must contain exactly one parameter record; "
                       f"actual {value!r}")
    record = value[0]
    if not isinstance(record, dict) or "value" not in record:
        raise XciError(f"missing JSON field {location}[0].value")
    if not isinstance(record["value"], str):
        raise XciError(f"{location}[0].value must be a string; "
                       f"actual {record['value']!r}")
    return record["value"]


def local_name(name):
    return name.rsplit("}", 1)[-1]


def xml_value(source, reference_id):
    root = ET.fromstring(source)
    matches = []
    for element in root.iter():
        if local_name(element.tag) not in ("configElement", "configurableElementValue"):
            continue
        references = [value for key, value in element.attrib.items()
                      if local_name(key) == "referenceId"]
        if reference_id not in references:
            continue
        if len(references) != 1:
            raise XciError(f"ambiguous XML referenceId attributes for {reference_id}")
        if len(element):
            raise XciError(f"{reference_id} has nested XML instead of a text value")
        matches.append(element.text or "")
    if len(matches) != 1:
        raise XciError(f"expected exactly one XML entry for {reference_id}; "
                       f"actual {matches!r}")
    return matches[0]


def read_value(path, reference_id):
    prefix, separator, parameter_name = reference_id.partition(".")
    groups = {"PARAM_VALUE": "component_parameters",
              "MODELPARAM_VALUE": "model_parameters"}
    if prefix not in groups or not separator or not parameter_name:
        raise XciError(f"unsupported parameter reference {reference_id!r}")
    source = path.read_text(encoding="utf-8-sig")
    if source.lstrip().startswith("<"):
        return xml_value(source, reference_id)
    return json_value(source, groups[prefix], parameter_name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("xci_path", type=Path)
    parser.add_argument("label")
    parser.add_argument("reference_id")
    parser.add_argument("expected")
    args = parser.parse_args()

    try:
        actual = read_value(args.xci_path, args.reference_id)
        if actual == args.expected:
            return 0
        detail = f"Actual value: {actual!r}."
    except (OSError, UnicodeError, ValueError, ET.ParseError, RecursionError) as error:
        detail = f"Actual value unavailable: {error}."
    print(f"ERROR: generated {args.label} configuration has an invalid PCIe BAR map.",
          file=sys.stderr)
    print(f"       XCI: {args.xci_path}", file=sys.stderr)
    print(f"       Expected {args.reference_id}={args.expected!r}.", file=sys.stderr)
    print(f"       {detail}", file=sys.stderr)
    print("       Refusing to build a bitstream that the XDMA driver cannot probe.",
          file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
