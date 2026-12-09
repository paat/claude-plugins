#!/usr/bin/env python3

from __future__ import annotations

import importlib.util
import json
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).with_name("check-plugin-catalog.py")
SPEC = importlib.util.spec_from_file_location("check_plugin_catalog", SCRIPT)
assert SPEC and SPEC.loader
CHECKER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECKER)


class CodexManifestVersionTests(unittest.TestCase):
    def check_versions(
        self,
        claude_version: str,
        marketplace_version: str,
        codex_version: str | None,
        antigravity_version: str | None = None,
    ) -> list[str]:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            plugin = root / "plugins" / "fixture"
            claude_manifest = plugin / ".claude-plugin" / "plugin.json"
            marketplace = root / ".claude-plugin" / "marketplace.json"
            claude_manifest.parent.mkdir(parents=True)
            marketplace.parent.mkdir(parents=True)
            claude_manifest.write_text(json.dumps({"version": claude_version}), encoding="utf-8")
            marketplace.write_text(json.dumps({"plugins": []}), encoding="utf-8")
            if codex_version is not None:
                codex_manifest = plugin / ".codex-plugin" / "plugin.json"
                codex_manifest.parent.mkdir()
                codex_manifest.write_text(json.dumps({"version": codex_version}), encoding="utf-8")
            if antigravity_version is not None:
                agy_manifest = plugin / ".antigravity-plugin" / "plugin.json"
                agy_manifest.parent.mkdir()
                agy_manifest.write_text(
                    json.dumps({"version": antigravity_version}), encoding="utf-8"
                )

            errors: list[str] = []
            CHECKER.check_manifest_versions(
                "fixture",
                claude_manifest,
                {"version": claude_version},
                marketplace,
                {"version": marketplace_version},
                errors,
            )
            return errors

    def test_rejects_codex_manifest_version_drift(self) -> None:
        errors = self.check_versions("1.2.3", "1.2.3", "1.2.2")
        self.assertEqual(len(errors), 1)
        self.assertIn("fixture: version mismatch", errors[0])
        self.assertIn(".claude-plugin/plugin.json", errors[0])
        self.assertIn(".claude-plugin/marketplace.json", errors[0])
        self.assertIn(".codex-plugin/plugin.json", errors[0])
        self.assertIn("1.2.3", errors[0])
        self.assertIn("1.2.2", errors[0])

    def test_rejects_antigravity_manifest_version_drift(self) -> None:
        errors = self.check_versions("1.2.3", "1.2.3", "1.2.3", "1.2.1")
        self.assertEqual(len(errors), 1)
        self.assertIn(".antigravity-plugin/plugin.json", errors[0])
        self.assertIn("1.2.1", errors[0])

    def test_accepts_matching_four_manifest_versions(self) -> None:
        self.assertEqual(self.check_versions("1.2.3", "1.2.3", "1.2.3", "1.2.3"), [])

    def test_accepts_matching_three_manifest_versions(self) -> None:
        self.assertEqual(self.check_versions("1.2.3", "1.2.3", "1.2.3"), [])

    def test_skips_plugin_without_codex_manifest(self) -> None:
        self.assertEqual(self.check_versions("1.2.3", "1.2.3", None), [])


class TestEntrypointTests(unittest.TestCase):
    def run_check(self, create_runner: bool, mode: int = 0o755) -> list[str]:
        with tempfile.TemporaryDirectory() as directory:
            plugin = Path(directory) / "plugins" / "fixture"
            plugin.mkdir(parents=True)
            if create_runner:
                runner = plugin / "tests" / "run-tests.sh"
                runner.parent.mkdir(parents=True)
                runner.write_text("#!/usr/bin/env bash\nexit 0\n", encoding="utf-8")
                runner.chmod(mode)
            errors: list[str] = []
            CHECKER.check_test_entrypoint("fixture", plugin, errors)
            return errors

    def test_rejects_missing_test_entrypoint(self) -> None:
        errors = self.run_check(create_runner=False)
        self.assertEqual(len(errors), 1)
        self.assertIn("fixture: missing", errors[0])
        self.assertIn("tests/run-tests.sh", errors[0])

    def test_rejects_non_executable_test_entrypoint(self) -> None:
        errors = self.run_check(create_runner=True, mode=0o644)
        self.assertEqual(len(errors), 1)
        self.assertIn("fixture:", errors[0])
        self.assertIn("tests/run-tests.sh", errors[0])
        self.assertIn("executable", errors[0])

    def test_accepts_executable_test_entrypoint(self) -> None:
        self.assertEqual(self.run_check(create_runner=True, mode=0o755), [])


class SharedScriptCopiesTests(unittest.TestCase):
    LEFT = Path("plugins/multi-model-orchestrator/scripts/lib-vibe-price.sh")
    RIGHT = Path("plugins/tribunal-review/scripts/lib-vibe-price.sh")

    def run_check(self, setup) -> list[str]:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            setup(root)
            errors: list[str] = []
            CHECKER.check_shared_script_copies(root, errors, ((self.LEFT, self.RIGHT),))
            return errors

    def test_accepts_matching_regular_files(self) -> None:
        def setup(root: Path) -> None:
            payload = b"#!/usr/bin/env bash\necho same\n"
            for rel_path in (self.LEFT, self.RIGHT):
                path = root / rel_path
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(payload)

        self.assertEqual(self.run_check(setup), [])

    def test_rejects_drifted_bytes(self) -> None:
        def setup(root: Path) -> None:
            for rel_path, payload in ((self.LEFT, b"left\n"), (self.RIGHT, b"right\n")):
                path = root / rel_path
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(payload)

        errors = self.run_check(setup)
        self.assertEqual(len(errors), 1)
        self.assertIn(self.LEFT.as_posix(), errors[0])
        self.assertIn(self.RIGHT.as_posix(), errors[0])

    def test_rejects_missing_or_non_regular_file(self) -> None:
        def setup(root: Path) -> None:
            left = root / self.LEFT
            left.parent.mkdir(parents=True)
            left.write_bytes(b"only-left\n")
            missing_parent = root / self.RIGHT.parent
            missing_parent.mkdir(parents=True)
            (missing_parent / "not-a-file").mkdir()

        errors = self.run_check(setup)
        self.assertGreaterEqual(len(errors), 1)
        self.assertTrue(any(self.RIGHT.as_posix() in error for error in errors))

    def test_rejects_symlink(self) -> None:
        def setup(root: Path) -> None:
            left = root / self.LEFT
            left.parent.mkdir(parents=True)
            left.write_bytes(b"payload\n")
            right = root / self.RIGHT
            right.parent.mkdir(parents=True)
            right.symlink_to(left)

        errors = self.run_check(setup)
        self.assertGreaterEqual(len(errors), 1)
        self.assertTrue(any(self.RIGHT.as_posix() in error for error in errors))


if __name__ == "__main__":
    unittest.main()
