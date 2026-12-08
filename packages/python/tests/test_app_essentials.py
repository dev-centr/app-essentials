import tempfile
import unittest
from pathlib import Path

from devcentr_app_essentials import AppEssentialsConfig, AppEssentialsController, redact_text


class AppEssentialsPythonTests(unittest.TestCase):
    def test_redaction_and_export(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            ctrl = AppEssentialsController(
                AppEssentialsConfig(
                    app_id="demo-py",
                    app_name="DemoPy",
                    version="0.1.0",
                    repo_slug="Desktop-Tooling/demo",
                    logs_dir=str(Path(tmp) / "logs"),
                    config_dir=str(Path(tmp) / "config"),
                    data_dir=str(Path(tmp) / "data"),
                    extra_fields_provider=lambda: {"API_TOKEN": "ghp_1234567890abcdef", "Mode": "qt"},
                )
            )
            snap = ctrl.snapshot()
            self.assertIn("**API_TOKEN**: [REDACTED]", snap.debug_report_markdown)
            self.assertNotIn("ghp_1234567890abcdef", snap.debug_report_markdown)
            dump = ctrl.export_debug_dump()
            self.assertTrue(Path(dump).exists())
            self.assertNotIn("mysecret12345678", redact_text("Bearer mysecret12345678"))


if __name__ == "__main__":
    unittest.main()
