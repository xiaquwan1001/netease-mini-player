"""iOS 独立受保护环境发布就绪门测试。运行: python3 tools/test_release_ios.py"""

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
WORKFLOW = ROOT / ".github/workflows/apple-release-ios.yml"
GATES = ROOT / "tools/ci-gates.sh"
RELEASE_WORKFLOW = ROOT / ".github/workflows/release.yml"
APPLE_WORKFLOW = ROOT / ".github/workflows/apple.yml"
SHA = "a" * 40


class ReleaseIosWorkflowTest(unittest.TestCase):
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
        tmp = tempfile.TemporaryDirectory(prefix="apple ios release ")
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
            "APPROVE_IOS_READINESS": "true",
            "IOS_APPROVED_SHA": SHA,
            "IOS_M3": "pass",
            "IOS_ENV_AUTHORIZED": "1",
            "IOS_TEAM_ID": "SECRET_TEAM_VALUE",
            "IOS_SIGNING_CERT_P12": "SECRET_CERT_VALUE",
            "IOS_PROVISIONING_PROFILE": "SECRET_PROFILE_VALUE",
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
        for secret in ("SECRET_TEAM_VALUE", "SECRET_CERT_VALUE",
                       "SECRET_PROFILE_VALUE"):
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
        # 普通 Apple CI 与三端 Release 都不引用本文件/本环境，也不会被注入密钥。
        for path in (APPLE_WORKFLOW, RELEASE_WORKFLOW):
            text = path.read_text()
            self.assertNotIn("apple-release-ios", text)
            self.assertNotIn("apple-release-ios.yml", text)

    def test_independent_protected_environment_and_default_deny(self):
        self.assertEqual(self.job.get("environment"), "apple-release-ios")
        self.assertNotIn("macos", self.raw.lower())
        self.assertNotIn("--platform all", self.script)
        for flag in ("--m3-macos", "--env-authorized-macos", "--credentials-macos"):
            self.assertNotIn(flag, self.script)
        # 默认 deny：显式审批默认 false、M3 默认 missing，且 job 与 shell 都要求审批。
        inputs = self.on["workflow_dispatch"]["inputs"]
        self.assertIs(inputs["approve_ios_readiness"]["default"], False)
        self.assertEqual(inputs["m3_ios"]["default"], "missing")
        self.assertIn("missing", inputs["m3_ios"]["options"])
        self.assertTrue(inputs["approved_sha"]["required"])
        job_if = " ".join(str(self.job.get("if", "")).split())
        for fragment in ("github.ref_type == 'tag'",
                         "startsWith(github.ref, 'refs/tags/v')",
                         "inputs.approve_ios_readiness == true"):
            self.assertIn(fragment, job_if)
        # 受保护环境变量是独立授权；缺省为空即 0。
        self.assertEqual(step_env_value(self.step, "IOS_ENV_AUTHORIZED"),
                         "${{ vars.IOS_RELEASE_ENV_AUTHORIZED }}")
        self.assertEqual(step_env_value(self.step, "IOS_APPROVED_SHA"),
                         "${{ inputs.approved_sha }}")
        self.assertEqual(step_env_value(self.step, "APPROVE_IOS_READINESS"),
                         "${{ inputs.approve_ios_readiness }}")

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
        for arg in ("--platform ios", "--tag", "--sha", "--approved-sha",
                    "--env-authorized-ios", "--m3-ios", "--credentials-ios"):
            self.assertIn(arg, run_text)
        self.assertNotIn("echo", run_text.lower().replace(
            'echo "deny apple-release:', ""))
        # shell 语法可独立解析。
        cp = subprocess.run(["bash", "-n"], input=self.script,
                            capture_output=True, text=True)
        self.assertEqual(cp.returncode, 0, cp.stderr)

    def test_positive_readiness_does_not_require_other_platform(self):
        root, version = self.fixture()
        cp, output = self.run_step(root, version)
        self.assertEqual(cp.returncode, 0, output)
        self.assertIn("ALLOW apple-release readiness: ios", output)
        self.assertIn("no build/sign/upload", output)
        self.assertFalse((root / "dist").exists())

    def test_all_deny_cases_return_fixed_reasons_without_artifacts(self):
        root, version = self.fixture()
        before = sorted(str(p.relative_to(root)) for p in root.rglob("*"))
        cases = [
            ("no-approval", {"APPROVE_IOS_READINESS": "false"},
             "DENY apple-release: ios no-approval"),
            ("no-approval-unset", {"APPROVE_IOS_READINESS": None},
             "DENY apple-release: ios no-approval"),
            ("untrusted-branch-ref", {"GITHUB_REF": "refs/heads/main",
                                      "GITHUB_REF_NAME": "main"},
             "DENY apple-release: non-trusted-ref"),
            ("untrusted-tag-ref", {"GITHUB_REF": "refs/tags/not-a-version",
                                   "GITHUB_REF_NAME": "not-a-version"},
             "DENY apple-release: non-trusted-ref"),
            ("ref-name-mismatch", {"GITHUB_REF_NAME": "main"},
             "DENY apple-release: non-trusted-ref"),
            ("no-env-authorization", {"IOS_ENV_AUTHORIZED": None},
             "DENY apple-release: ios no-environment-authorization"),
            ("env-authorization-zero", {"IOS_ENV_AUTHORIZED": "0"},
             "DENY apple-release: ios no-environment-authorization"),
            ("no-m3", {"IOS_M3": "missing"},
             "DENY apple-release: ios m3-missing"),
            ("m3-unset", {"IOS_M3": None},
             "DENY apple-release: ios m3-missing"),
            ("missing-team-id", {"IOS_TEAM_ID": None},
             "DENY apple-release: ios credentials-missing"),
            ("missing-cert", {"IOS_SIGNING_CERT_P12": None},
             "DENY apple-release: ios credentials-missing"),
            ("missing-profile", {"IOS_PROVISIONING_PROFILE": None},
             "DENY apple-release: ios credentials-missing"),
            ("stale-approved-sha", {"IOS_APPROVED_SHA": "b" * 40},
             "DENY apple-release: sha-mismatch"),
            ("malformed-approved-sha", {"IOS_APPROVED_SHA": "abc"},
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
    def test_existing_release_workflow_keeps_three_platforms_without_ios(self):
        data = yaml.safe_load(RELEASE_WORKFLOW.read_text())
        on = data.get("on", data.get(True))
        self.assertEqual(set(on), {"push", "workflow_dispatch"})
        for name, job in data["jobs"].items():
            self.assertNotRegex(name.lower(), r"ios|apple")
            self.assertNotIn("environment", job, name)
        self.assertNotIn("apple-release", RELEASE_WORKFLOW.read_text().lower())


def step_env_value(step, key):
    value = step.get("env", {}).get(key)
    return str(value)


if __name__ == "__main__":
    unittest.main()
