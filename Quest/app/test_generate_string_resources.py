#!/usr/bin/env python3
"""python3 Quest/app/test_generate_string_resources.py"""

import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("generator", HERE / "generate-string-resources.py")
generator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(generator)


class CatalogTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.catalogs = Path(self.folder.name) / "strings"
        self.catalogs.mkdir()

    def catalog(self, name, content):
        (self.catalogs / name).write_text(content if isinstance(content, str) else json.dumps(content))

    def assert_refused(self, message):
        with self.assertRaisesRegex(ValueError, message):
            generator.load(self.catalogs)

    def test_the_apps_own_catalogs_are_valid(self):
        self.assertIn("app_name", generator.load(HERE / "strings"))

    def test_placeholders_become_positional_arguments(self):
        self.catalog("shell.json", {"shell_a": {"en": "{who} has 100% of \"{what}\""}})
        output = Path(self.folder.name) / "res"
        generator.generate(self.catalogs, output)
        self.assertIn('%1$s has 100%% of \\"%2$s\\"', (output / "values" / "strings.xml").read_text())

    def test_the_same_key_in_two_catalogs_is_refused(self):
        self.catalog("settings.json", {"signin_title": {"en": "a"}})
        self.catalog("shell.json", {"signin_title": {"en": "b"}})
        self.assert_refused("Duplicate key|must start with")

    def test_the_same_key_twice_in_one_catalog_is_refused(self):
        self.catalog("shell.json", '{"shell_a": {"en": "a"}, "shell_a": {"en": "b"}}')
        self.assert_refused("Duplicate keys in one catalog")

    def test_a_key_without_its_owners_prefix_is_refused(self):
        self.catalog("viewer.json", {"common_close": {"en": "a"}})
        self.assert_refused("must start with")

    def test_an_unknown_catalog_is_refused(self):
        self.catalog("extra.json", {"extra_a": {"en": "a"}})
        self.assert_refused("Unknown catalog")


if __name__ == "__main__":
    unittest.main()
