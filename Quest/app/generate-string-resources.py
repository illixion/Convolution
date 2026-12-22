#!/usr/bin/env python3
"""Generate Android string resources from the Quest localization catalogs.

Each file in the catalog directory belongs to one owner, and its keys carry that
owner's prefix, so two screens never edit the same file or take the same name.
"""

import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

PLACEHOLDER = re.compile(r"\{[A-Za-z_][A-Za-z0-9_]*\}")
PREFIXES = {
    "common": ("common_",),
    "shell": ("shell_",),
    "library": ("library_",),
    "detail": ("detail_",),
    "pictures": ("pictures_",),
    "viewer": ("viewer_",),
    "player": ("player_",),
    "settings": ("settings_", "signin_"),
}
# Named by the manifest, so it keeps Android's usual name.
UNPREFIXED = {"common": {"app_name"}}


def unique(pairs):
    keys = [key for key, _ in pairs]
    repeated = {key for key in keys if keys.count(key) > 1}
    if repeated:
        raise ValueError(f"Duplicate keys in one catalog: {sorted(repeated)}")
    return dict(pairs)


def load(directory: Path) -> dict:
    catalogs = sorted(directory.glob("*.json"))
    if not catalogs:
        raise ValueError(f"No string catalogs in {directory}")
    entries, owners = {}, {}
    for catalog in catalogs:
        prefixes = PREFIXES.get(catalog.stem)
        if prefixes is None:
            raise ValueError(f"Unknown catalog {catalog.name}: give its prefix in PREFIXES")
        content = json.loads(catalog.read_text(encoding="utf-8"), object_pairs_hook=unique)
        for key, entry in content.items():
            if key in owners:
                raise ValueError(f"Duplicate key {key!r} in {owners[key]} and {catalog.name}")
            if not (key.startswith(prefixes) or key in UNPREFIXED.get(catalog.stem, ())):
                raise ValueError(f"{catalog.name}: {key!r} must start with {' or '.join(prefixes)}")
            owners[key] = catalog.name
            entries[key] = entry
    return entries


def generate(directory: Path, destination: Path) -> None:
    entries = load(directory)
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
