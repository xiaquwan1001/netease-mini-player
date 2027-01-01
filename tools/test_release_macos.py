"""macOS 独立受保护环境发布就绪门测试。运行: python3 tools/test_release_macos.py"""

import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

try:
    import yaml
except ImportError:  # pragma: no cover
    yaml = None

ROOT = Path(__file__).resolve().parent.parent
WORKFLOW = ROOT / ".github/workflows/apple-release-macos.yml"
GATES = ROOT / "tools/ci-gates.sh"
RELEASE_WORKFLOW = ROOT / ".github/workflows/release.yml"
APPLE_WORKFLOW = ROOT / ".github/workflows/apple.yml"
CI_WORKFLOW = ROOT / ".github/workflows/ci.yml"
IOS_WORKFLOW = ROOT / ".github/workflows/apple-release-ios.yml"
SHA = "a" * 40
SENTINELS = (
    "SECRET_MACOS_TEAM_VALUE",
    "SECRET_MACOS_CERT_VALUE",
    "SECRET_MACOS_NOTARIZATION_VALUE",
    "OTHER_PLATFORM_TEAM_VALUE",
)


class ReleaseMacosWorkflowTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if yaml is None:
            raise unittest.SkipTest("需要 PyYAML 校验 workflow 语法")
        cls.raw = WORKFLOW.read_text()
        cls.data = yaml.safe_load(cls.raw)
        cls.on = cls.data.get("on", cls.data.get(True))
        cls.jobs = cls.data["jobs"]
        cls.job_name, cls.job = next(iter(cls.jobs.items()))
        cls.step = next(
            s for s in cls.job["steps"]
            if "apple-release-gate" in str(s.get("run", "")))
        cls.script = cls.step["run"]

    def fixture(self):
        tmp = tempfile.TemporaryDirectory(prefix="apple macos release ")
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        for rel in ("tools/ci-gates.sh", "ui/pubspec.yaml",
                    "ui/lib/src/app_meta.dart"):
            dest = root / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / rel, dest)
        version = re.search(
            r"^version: ([0-9.]+)\+", (ROOT / "ui/pubspec.yaml").read_text(),
            re.M).group(1)
        return root, version

    def run_step(self, root, version, **overrides):
        env = {
            "PATH": "/usr/bin:/bin",
            "CI": "1",
            "HOME": "/tmp",
            "GITHUB_REF": f"refs/tags/v{version}",
            "GITHUB_REF_NAME": f"v{version}",
            "GITHUB_SHA": SHA,
            "APPROVE_MACOS_READINESS": "true",
            "MACOS_APPROVED_SHA": SHA,
            "MACOS_M3": "pass",
            "MACOS_ENV_AUTHORIZED": "1",
            "MACOS_TEAM_ID": "SECRET_MACOS_TEAM_VALUE",
            "MACOS_SIGNING_CERT_P12": "SECRET_MACOS_CERT_VALUE",
            "MACOS_NOTARIZATION_PASSWORD": "SECRET_MACOS_NOTARIZATION_VALUE",
        }
        for key, value in overrides.items():
            if value is None:
                env.pop(key, None)
            else:
                env[key] = value
        cp = subprocess.run(
            ["bash", "-c", self.script], cwd=root, capture_output=True, text=True,
            env=env)
        output = cp.stdout + cp.stderr
        # 合成哨兵不得以任何形式回显到输出（正常或拒绝路径都不行）。
        for secret in SENTINELS:
            self.assertNotIn(secret, output)
        return cp, output

    def test_manual_dispatch_only_and_no_ordinary_ci_secret_access(self):
        self.assertEqual(set(self.on), {"workflow_dispatch"})
        for trigger in ("push", "pull_request", "pull_request_target",
                        "schedule", "release"):
            self.assertNotIn(trigger, self.on)
        self.assertEqual(self.data["permissions"], {"contents": "read"})
        # 工作流级 env 不夹带密钥；所有密钥引用只出现在受保护环境 job 的步骤 env 中。
        self.assertNotIn("secrets.", str(self.data.get("env", {})))
        secret_refs = re.findall(r"secrets\.([A-Za-z0-9_]+)", self.raw)
        self.assertTrue(secret_refs)
        step_env = self.step["env"]
        self.assertTrue(any(str(v).startswith("${{ secrets.")
                            for v in step_env.values()))
        for name in secret_refs:
            self.assertTrue(any(f"secrets.{name}" in str(v)
                                for v in step_env.values()), name)
        # 普通 CI / Apple CI / Release 不引用本文件或本环境，也不会被注入 macOS 密钥。
        forbidden_refs = (
            "apple-release-macos",
            "MACOS_RELEASE_ENV_AUTHORIZED",
            "MACOS_TEAM_ID",
            "MACOS_SIGNING_CERT_P12",
            "MACOS_NOTARIZATION_PASSWORD",
        )
        for path in (APPLE_WORKFLOW, RELEASE_WORKFLOW, CI_WORKFLOW,
                     IOS_WORKFLOW):
            text = path.read_text()
            for ref in forbidden_refs:
                self.assertNotIn(ref, text, f"{path.name}: {ref}")
        # 普通无签名 Apple CI 完全不读 secrets。
        self.assertNotIn("secrets.", APPLE_WORKFLOW.read_text())
        self.assertNotIn("secrets.", CI_WORKFLOW.read_text())

    def test_independent_protected_environment_and_default_deny(self):
        self.assertEqual(self.job.get("environment"), "apple-release-macos")
        self.assertNotIn("ios", self.raw.lower())
        self.assertNotIn("--platform all", self.script)
        for flag in ("--m3-ios", "--env-authorized-ios", "--credentials-ios"):
            self.assertNotIn(flag, self.script)
        # 默认 deny：显式审批默认 false、M3 默认 missing，且 job 与 shell 都要求审批。
        inputs = self.on["workflow_dispatch"]["inputs"]
        self.assertIs(inputs["approve_macos_readiness"]["default"], False)
        self.assertEqual(inputs["m3_macos"]["default"], "missing")
        self.assertIn("missing", inputs["m3_macos"]["options"])
        self.assertIn("pass", inputs["m3_macos"]["options"])
        self.assertTrue(inputs["approved_sha"]["required"])
        job_if = " ".join(str(self.job.get("if", "")).split())
        for fragment in ("github.ref_type == 'tag'",
                         "startsWith(github.ref, 'refs/tags/v')",
                         "inputs.approve_macos_readiness == true"):
            self.assertIn(fragment, job_if)
        # 受保护环境变量是独立授权；缺省为空即 0。
        self.assertEqual(step_env_value(self.step, "MACOS_ENV_AUTHORIZED"),
                         "${{ vars.MACOS_RELEASE_ENV_AUTHORIZED }}")
        self.assertEqual(step_env_value(self.step, "MACOS_APPROVED_SHA"),
                         "${{ inputs.approved_sha }}")
        self.assertEqual(step_env_value(self.step, "APPROVE_MACOS_READINESS"),
                         "${{ inputs.approve_macos_readiness }}")
        self.assertEqual(step_env_value(self.step, "MACOS_M3"),
                         "${{ inputs.m3_macos }}")

    def test_readiness_only_no_sign_upload_or_sensitive_output(self):
        forbidden = (
            "codesign", "notarytool", "altool", "testflight",
            "app_store_connect", "xcodebuild archive", "exportarchive",
            "upload-artifact", "action-gh-release", "gh release",
            "security import", "flutter build", "fastlane", "match adhoc",
            "archive", "exportoptions",
        )
        lower = self.raw.lower()
        for word in forbidden:
            self.assertNotIn(word, lower)
        run_text = self.script
        self.assertIn("bash tools/ci-gates.sh apple-release-gate", run_text)
        for arg in ("--platform macos", "--tag", "--sha", "--approved-sha",
                    "--env-authorized-macos", "--m3-macos",
                    "--credentials-macos"):
            self.assertIn(arg, run_text)
        self.assertNotIn("echo", run_text.lower().replace(
            'echo "deny apple-release:', ""))
        # 凭据只做非空检查，不落盘、不解析、不打印。
        self.assertNotIn("base64", run_text.lower())
        self.assertNotIn("printf", run_text.lower())
        # shell 语法可独立解析。
        cp = subprocess.run(["bash", "-n"], input=self.script,
                            capture_output=True, text=True)
        self.assertEqual(cp.returncode, 0, cp.stderr)

    def test_positive_readiness_does_not_require_other_platform(self):
        root, version = self.fixture()
        # 只提供 macOS 本端证据；完全不设置另一平台变量。
        cp, output = self.run_step(root, version)
        self.assertEqual(cp.returncode, 0, output)
        self.assertIn("ALLOW apple-release readiness: macos", output)
        self.assertIn("no build/sign/upload", output)
        self.assertFalse((root / "dist").exists())
        # 另一平台明确未就绪/未授权也不影响本端。
        cp, output = self.run_step(
            root, version,
            IOS_M3="missing",
            IOS_ENV_AUTHORIZED="0",
            IOS_APPROVED_SHA="b" * 40)
        self.assertEqual(cp.returncode, 0, output)
        self.assertIn("ALLOW apple-release readiness: macos", output)
        self.assertFalse((root / "dist").exists())

    def test_credentials_only_non_empty_check_and_never_echoed(self):
        root, version = self.fixture()
        # 合成哨兵不是真实凭据、格式也非真实值，非空即视为 present。
        cp, output = self.run_step(
            root, version,
            MACOS_TEAM_ID="SYNTHETIC-NOT-A-REAL-TEAM",
            MACOS_SIGNING_CERT_P12="SYNTHETIC-CERT-SENTINEL",
            MACOS_NOTARIZATION_PASSWORD="SYNTHETIC-NOTARY-SENTINEL")
        self.assertEqual(cp.returncode, 0, output)
        self.assertIn("ALLOW apple-release readiness: macos", output)
        for value in ("SYNTHETIC-NOT-A-REAL-TEAM", "SYNTHETIC-CERT-SENTINEL",
                      "SYNTHETIC-NOTARY-SENTINEL"):
            self.assertNotIn(value, output)

    def test_all_deny_cases_return_fixed_reasons_without_artifacts(self):
        root, version = self.fixture()
        before = sorted(str(p.relative_to(root)) for p in root.rglob("*"))
        cases = [
            ("no-approval", {"APPROVE_MACOS_READINESS": "false"},
             "DENY apple-release: macos no-approval"),
            ("no-approval-unset", {"APPROVE_MACOS_READINESS": None},
             "DENY apple-release: macos no-approval"),
            ("untrusted-branch-ref", {"GITHUB_REF": "refs/heads/main",
                                      "GITHUB_REF_NAME": "main"},
             "DENY apple-release: non-trusted-ref"),
            ("untrusted-tag-ref", {"GITHUB_REF": "refs/tags/not-a-version",
                                   "GITHUB_REF_NAME": "not-a-version"},
             "DENY apple-release: non-trusted-ref"),
            ("ref-name-mismatch", {"GITHUB_REF_NAME": "main"},
             "DENY apple-release: non-trusted-ref"),
            ("no-env-authorization", {"MACOS_ENV_AUTHORIZED": None},
             "DENY apple-release: macos no-environment-authorization"),
            ("env-authorization-zero", {"MACOS_ENV_AUTHORIZED": "0"},
             "DENY apple-release: macos no-environment-authorization"),
            ("no-m3", {"MACOS_M3": "missing"},
             "DENY apple-release: macos m3-missing"),
            ("m3-unset", {"MACOS_M3": None},
             "DENY apple-release: macos m3-missing"),
            ("m3-non-pass", {"MACOS_M3": "pending"},
             "DENY apple-release: macos m3-missing"),
            ("missing-team-id", {"MACOS_TEAM_ID": None},
             "DENY apple-release: macos credentials-missing"),
            ("missing-cert", {"MACOS_SIGNING_CERT_P12": None},
             "DENY apple-release: macos credentials-missing"),
            ("missing-notarization", {"MACOS_NOTARIZATION_PASSWORD": None},
             "DENY apple-release: macos credentials-missing"),
            ("other-platform-credential-does-not-satisfy",
             {"MACOS_TEAM_ID": None,
              "IOS_TEAM_ID": "OTHER_PLATFORM_TEAM_VALUE"},
             "DENY apple-release: macos credentials-missing"),
            ("stale-approved-sha", {"MACOS_APPROVED_SHA": "b" * 40},
             "DENY apple-release: sha-mismatch"),
            ("malformed-approved-sha", {"MACOS_APPROVED_SHA": "abc"},
             "DENY apple-release: sha-mismatch"),
            ("malformed-run-sha", {"GITHUB_SHA": "xyz"},
             "DENY apple-release: sha-mismatch"),
            ("version-mismatch", {"GITHUB_REF": "refs/tags/v999.999.999",
                                  "GITHUB_REF_NAME": "v999.999.999"},
             "DENY apple-release: version-mismatch"),
        ]
        for name, overrides, expected in cases:
            with self.subTest(case=name):
                cp, output = self.run_step(root, version, **overrides)
                self.assertNotEqual(cp.returncode, 0, output)
                self.assertIn(expected, output)
                self.assertNotIn("ALLOW apple-release readiness", output)
                self.assertFalse((root / "dist").exists())
        after = sorted(str(p.relative_to(root)) for p in root.rglob("*"))
        self.assertEqual(before, after)

    @unittest.skipIf(yaml is None, "需要 PyYAML 校验 workflow 语法")
    def test_existing_release_workflow_untouched_without_macos_release_job(self):
        data = yaml.safe_load(RELEASE_WORKFLOW.read_text())
        on = data.get("on", data.get(True))
        self.assertEqual(set(on), {"push", "workflow_dispatch"})
        for name, job in data["jobs"].items():
            self.assertNotRegex(name.lower(), r"macos|apple")
            self.assertNotIn("environment", job, name)
        self.assertNotIn("apple-release", RELEASE_WORKFLOW.read_text().lower())
        # 普通 Apple CI 仍只做无签名构建/检查，不新增签名或上传步骤。
        apple = yaml.safe_load(APPLE_WORKFLOW.read_text())
        apple_text = APPLE_WORKFLOW.read_text()
        self.assertNotIn("environment", str(apple))
        self.assertNotIn("sign", apple_text.lower().replace(
            "unsigned", "").replace("no codesign", "").replace(
            "--no-codesign", ""))


def step_env_value(step, key):
    value = step.get("env", {}).get(key)
    return str(value)


if __name__ == "__main__":
    unittest.main()
