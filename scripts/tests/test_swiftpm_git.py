import os
import json
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SHIM = ROOT / "scripts" / "swiftpm-git" / "git"


class SwiftPMGitTests(unittest.TestCase):
    def setUp(self):
        base = ROOT / "build"
        base.mkdir(parents=True, exist_ok=True)
        self.temporary = tempfile.TemporaryDirectory(prefix="SwiftPMGitTests-", dir=base)
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)
        self.assertTrue(SHIM.is_file(), "The scoped SwiftPM Git adapter is missing")

    def bare(self, path):
        path.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(
            ["/usr/bin/git", "init", "--quiet", "--bare", str(path)],
            check=True, capture_output=True,
        )
        return path

    def invoke(self, executable, path, explicit_cwd):
        command = [str(executable), "-c", "safe.bareRepository=explicit"]
        if explicit_cwd:
            command += ["-C", str(path)]
        command += ["rev-parse", "--is-bare-repository"]
        return subprocess.run(
            command, cwd=ROOT if explicit_cwd else path,
            capture_output=True, text=True, env=os.environ.copy(),
        )

    def test_approved_swiftpm_cache_uses_explicit_git_directory(self):
        path = self.bare(self.directory / "repositories" / "approved.git")
        for explicit_cwd in (False, True):
            with self.subTest(explicit_cwd=explicit_cwd):
                baseline = self.invoke("/usr/bin/git", path, explicit_cwd)
                self.assertNotEqual(baseline.returncode, 0)
                adapted = self.invoke(SHIM, path, explicit_cwd)
                self.assertEqual(adapted.returncode, 0, adapted.stderr)
                self.assertEqual(adapted.stdout.strip(), "true")

    def test_other_bare_repositories_remain_blocked(self):
        path = self.bare(self.directory / "unapproved.git")
        result = self.invoke(SHIM, path, True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("safe.bareRepository", result.stderr)

    def test_xcode_git_receives_references_only_for_locked_dependencies(self):
        preparation = ROOT / "scripts" / "prepare-swiftpm-cache.py"
        self.assertTrue(preparation.is_file(), "Xcode cache preparation is missing")
        approved = self.bare(self.directory / "repositories" / "approved.git")
        unrelated = self.bare(self.directory / "repositories" / "unrelated.git")
        url = "https://github.com/ml-explore/mlx-swift.git"
        subprocess.run(
            ["/usr/bin/git", f"--git-dir={approved}", "config", "remote.origin.url", url],
            check=True,
        )
        lockfile = self.directory / "Package.resolved"
        lockfile.write_text(json.dumps({"pins": [{"location": url}]}))
        subprocess.run(
            ["python3", str(preparation), str(self.directory), str(lockfile)], check=True
        )
        result = self.invoke("/usr/bin/git", approved, True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((approved / ".git").read_text(), "gitdir: .\n")
        self.assertFalse((unrelated / ".git").exists())
        self.assertNotEqual(self.invoke("/usr/bin/git", unrelated, True).returncode, 0)

    def test_explicit_custom_cache_root_does_not_authorize_its_siblings(self):
        with tempfile.TemporaryDirectory(prefix="BlurtCustomCache-") as temporary:
            cache = Path(temporary) / "SourcePackages" / "repositories"
            repository = self.bare(cache / "approved.git")
            environment = os.environ.copy()
            environment["BLURT_SWIFTPM_REPOSITORY_DIRECTORY"] = str(cache)
            result = subprocess.run(
                [str(SHIM), "-c", "safe.bareRepository=explicit", "-C", str(repository),
                 "rev-parse", "--is-bare-repository"],
                capture_output=True, text=True, env=environment,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            unrelated = self.bare(Path(temporary) / "unrelated.git")
            result = subprocess.run(
                [str(SHIM), "-c", "safe.bareRepository=explicit", "-C", str(unrelated),
                 "rev-parse", "--is-bare-repository"],
                capture_output=True, text=True, env=environment,
            )
            self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
