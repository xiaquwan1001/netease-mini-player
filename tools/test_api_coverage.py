"""覆盖报告须保留原始差集，不能把新漏接的接口也当成已废弃。"""

import json
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("api-coverage.sh")


class ApiCoverageTest(unittest.TestCase):
    def test_unused_classification(self):
        with tempfile.TemporaryDirectory() as tmp:
            vendor = Path(tmp) / "core/vendor/ncm-api/src/api"
            service = Path(tmp) / "core/crates/ncm-service/src/lib.rs"
            vendor.mkdir(parents=True)
            service.parent.mkdir(parents=True)
            for name in ("signin_progress", "vip_sign_info", "new_endpoint"):
                (vendor / f"{name}.rs").touch()

            def report(flag):
                return subprocess.check_output(["bash", SCRIPT, "--root", tmp, flag], text=True)

            service.write_text("client.signin_progress();")
            current = json.loads(report("--json"))
            self.assertEqual(current["service_used"], 1)
            self.assertEqual(current["unused"], ["new_endpoint", "vip_sign_info"])
            self.assertEqual(current["unclassified_unused"], ["new_endpoint"])
            self.assertIn("signin_progress", current["intentional_unused"]["vip_sign_info"])
            listing = report("--list")
            self.assertRegex(listing, r"vip_sign_info .*有意未接入.*signin_progress")
            self.assertRegex(listing, r"new_endpoint .*待审计")

            # 回放仍在调用旧接口的版本时，不应凭当前例外清单虚构未接入项。
            service.write_text("client.vip_sign_info();")
            old = json.loads(report("--json"))
            self.assertEqual(old["intentional_unused"], {})
            self.assertEqual(old["unclassified_unused"], ["new_endpoint", "signin_progress"])


if __name__ == "__main__":
    unittest.main()
