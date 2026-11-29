#!/usr/bin/env python3
"""Generate Android string resources from the Quest localization catalog."""

import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

PLACEHOLDER = re.compile(r"\{[A-Za-z_][A-Za-z0-9_]*\}")


def generate(catalog: Path, destination: Path) -> None:
    entries = json.loads(catalog.read_text(encoding="utf-8"))
    languages = sorted({lang for entry in entries.values() for lang in entry.get("translations", {})})
    for lang in ["en", *languages]:
        resources = ET.Element("resources")
        for key, entry in sorted(entries.items()):
            if not re.fullmatch(r"[a-z][a-z_0-9]*", key):
                raise ValueError(f"Invalid Android resource name: {key!r}")
            translation = entry.get("translations", {}).get(lang)
            if lang != "en" and translation is None:
                continue  # Android falls back to the default resource.
            text = entry["en"] if lang == "en" else translation["value"]
            arguments = list(dict.fromkeys(PLACEHOLDER.findall(entry["en"])))
            if sorted(PLACEHOLDER.findall(text)) != sorted(PLACEHOLDER.findall(entry["en"])):
                raise ValueError(f"{key} ({lang}): placeholders differ from English")
            if arguments:
                text = text.replace("%", "%%")
                text = PLACEHOLDER.sub(lambda match: f"%{arguments.index(match[0]) + 1}$s", text)
            element = ET.SubElement(resources, "string", {"name": key})
            element.text = '"' + text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'
        folder = destination / ("values" if lang == "en" else f"values-{lang}")
        folder.mkdir(parents=True, exist_ok=True)
        ET.indent(resources, space="    ")
        ET.ElementTree(resources).write(folder / "strings.xml", encoding="utf-8", xml_declaration=True)


if __name__ == "__main__":
    generate(Path(sys.argv[1]), Path(sys.argv[2]))
