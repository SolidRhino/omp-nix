"""Exercise the actual release updater with deterministic fake network/Nix tools."""

import base64
import copy
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
REPO = "https://github.com/can1357/oh-my-pi/releases"
NAMES = ("omp-linux-x64", "omp-linux-arm64", "omp-darwin-x64", "omp-darwin-arm64")
KEYS = (("linux", "x86_64"), ("linux", "aarch64"), ("darwin", "x86_64"), ("darwin", "aarch64"))


def release(tag="v19.8.15"):
    return {
        "tag_name": tag, "draft": False, "prerelease": False,
        "html_url": f"{REPO}/tag/{tag}",
        "assets": [{"name": name, "browser_download_url": f"{REPO}/download/{tag}/{name}",
                    "digest": "sha256:" + f"{i + 1:02x}" * 32}
                   for i, name in enumerate(NAMES)],
    }


class UpdateTest(unittest.TestCase):
    def run_update(self, payload, old_version="19.8.14"):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            scripts = repo / "scripts"
            scripts.mkdir()
            shutil.copyfile(ROOT / "scripts/update.sh", scripts / "update.sh")
            previous = json.dumps({"ompVersions": {"version": old_version, "urls": {}}})
            (repo / "versions.json").write_text(previous)
            (repo / "release.json").write_text(json.dumps(payload))
            bindir = repo / "bin"
            bindir.mkdir()
            commands = {
                "curl": '#!/bin/sh\ncat "$FIXTURE_DIR/release.json"\n',
                "nix-prefetch-url": '#!/bin/sh\necho "$*" >> "$FIXTURE_DIR/prefetch.log"\nprintf "%064d\\n" 0\n',
                "nix": '#!/usr/bin/env python3\nimport sys, base64\nprint("sha256-" + base64.b64encode(bytes.fromhex(sys.argv[-1])).decode())\n',
            }
            for name, content in commands.items():
                path = bindir / name
                path.write_text(content)
                path.chmod(0o755)
            env = dict(os.environ, PATH=f"{bindir}:{os.environ['PATH']}", FIXTURE_DIR=tmp,
                       GITHUB_OUTPUT=str(repo / "output"), GITHUB_TOKEN="")
            result = subprocess.run(["bash", str(scripts / "update.sh")], cwd=repo, env=env,
                                    capture_output=True, text=True)
            manifest = (repo / "versions.json").read_text()
            output = (repo / "output").read_text() if (repo / "output").exists() else ""
            prefetch = (repo / "prefetch.log").read_text() if (repo / "prefetch.log").exists() else ""
            return result, manifest, previous, prefetch, output

    def test_digest_assets_no_download(self):
        data = release()
        result, manifest, _, prefetch, output = self.run_update(data)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(prefetch, "")
        actual = json.loads(manifest)["ompVersions"]
        self.assertEqual(actual["version"], "19.8.15")
        for (osname, arch), asset in zip(KEYS, data["assets"]):
            expected = "sha256-" + base64.b64encode(bytes.fromhex(asset["digest"][7:])).decode()
            self.assertEqual(actual["urls"][osname][arch], {"url": asset["browser_download_url"], "hash": expected})
        self.assertIn(f"release_url={REPO}/tag/v19.8.15", output)

    def test_missing_digest_prefetches_only_missing_asset(self):
        data = release("19.8.15")
        del data["assets"][2]["digest"]
        result, manifest, _, prefetch, output = self.run_update(data)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(prefetch.splitlines()), 1)
        self.assertIn("omp-darwin-x64", prefetch)
        self.assertIn(f"release_url={REPO}/tag/19.8.15", output)
        self.assertEqual(json.loads(manifest)["ompVersions"]["urls"]["darwin"]["x86_64"]["hash"],
                         "sha256-" + base64.b64encode(bytes(32)).decode())

    def test_same_version_noop(self):
        result, manifest, previous, prefetch, _ = self.run_update(release("v19.8.14"))
        self.assertEqual(result.returncode, 0)
        self.assertEqual(manifest, previous)
        self.assertEqual(prefetch, "")

    def test_missing_asset_is_retryable_and_atomic(self):
        data = release()
        data["assets"].pop()
        result, manifest, previous, _, _ = self.run_update(data)
        self.assertEqual(result.returncode, 3)
        self.assertEqual(manifest, previous)

    def test_bad_release_or_assets_fail_closed(self):
        variants = []
        for key, value in (("draft", True), ("prerelease", True), ("tag_name", "main"), ("html_url", "https://evil.invalid")):
            data = release(); data[key] = value; variants.append(data)
        for value in ("sha256:bad", "sha512:" + "a" * 64, 42):
            data = release(); data["assets"][0]["digest"] = value; variants.append(data)
        data = release(); data["assets"].append(copy.deepcopy(data["assets"][0])); variants.append(data)
        data = release(); data["assets"][0]["browser_download_url"] = "https://evil.invalid/omp"; variants.append(data)
        for data in variants:
            with self.subTest(data=data):
                result, manifest, previous, _, _ = self.run_update(data)
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertEqual(manifest, previous)


if __name__ == "__main__":
    unittest.main()
