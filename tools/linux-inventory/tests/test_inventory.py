#!/usr/bin/env python3
"""Integration checks. Uses the standard library and local Linux utilities."""
import csv
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import resource
import shutil
import stat
import subprocess
import tarfile
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
SCRIPT = REPO / "linux-inventory.sh"
LEGACY_REFERENCES = Path(os.environ.get("INVENTORY_LEGACY_REFERENCE_DIR", REPO / "results"))
VERDIN = LEGACY_REFERENCES / "linux-inventory-20261218T113856Z.pGltrJ"


def run(*args, **kwargs):
    return subprocess.run(
        [str(arg) for arg in args], text=True, capture_output=True, timeout=120, **kwargs
    )


def inventory(result, parent=None):
    if result.returncode:
        raise AssertionError(f"{result.stdout}\n{result.stderr}")
    reported = re.search(r"^Inventory: (.+)$", result.stdout, re.M)
    if not reported:
        raise AssertionError(result.stdout)
    directory = Path(reported[1])
    return directory if parent is None else parent / directory.relative_to("/")


def tsv(path):
    with path.open() as stream:
        return list(csv.DictReader(stream, delimiter="\t"))


def manifest(path):
    return {entry["path"]: entry for entry in tsv(path / "manifest.tsv")}


class InventoryTestCase(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="inventory-tests-")
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)

    def verify_schema(self, target):
        data = json.loads((target / "inventory.json").read_text())
        self.assertEqual(data["schema_version"], 3)
        self.assertEqual(data["script_version"], "0.4.1")
        self.assertEqual(stat.S_IMODE(target.stat().st_mode), 0o700)
        rows = manifest(target)
        self.assertEqual(len(rows), len(data["evidence"]))
        for entry in data["evidence"]:
            row = rows[entry["path"]]
            self.assertEqual(entry["status"], row["status"])
            self.assertEqual(entry["source"], row["source"])
            if entry["exit_code"] is not None:
                self.assertTrue((target / entry["path"]).is_file(), entry)
                self.assertGreaterEqual(entry["duration_seconds"], 0)
            if entry["stderr"]:
                self.assertGreater((target / entry["stderr"]).stat().st_size, 0)
        for file in ("summary.md", "summary.tsv", "collection.log"):
            self.assertTrue((target / file).is_file())
            self.assertEqual(stat.S_IMODE((target / file).stat().st_mode), 0o600)
        return data, rows


class InventoryTests(InventoryTestCase):
    def naming_env(self, hostname=r"printf 'example.lab\n'"):
        tools = self.directory / "commands"
        tools.mkdir(exist_ok=True)
        for name, body in (
            ("date", 'if [ "$1" = -u ]; then printf "20261218T124749Z\\n"; else exec /bin/date "$@"; fi'),
            ("uname", f'if [ "$1" = -n ]; then {hostname}; else exec /bin/uname "$@"; fi'),
        ):
            command = tools / name
            command.write_text(f"#!/bin/sh\n{body}\n")
            command.chmod(0o700)
        return dict(os.environ, PATH=f"{tools}:{os.environ['PATH']}")

    def test_default_and_explicit_output_locations(self):
        elsewhere = self.directory / "elsewhere"
        elsewhere.mkdir()
        env = self.naming_env()
        for cwd in (self.directory, elsewhere):
            with self.subTest(cwd=cwd):
                target = inventory(run("sh", SCRIPT, "--basic", cwd=cwd, env=env))
                self.assertEqual(target, cwd / "results/inventory.20261218T124749Z.example.lab")
                info, _ = self.verify_schema(target)
                self.assertEqual(info["collected_utc"], "20261218T124749Z")
        for override in ("relative path/with spaces", str(elsewhere / "absolute path")):
            target = inventory(run("sh", SCRIPT, "--basic", "--output", override,
                                   cwd=self.directory, env=env))
            self.assertEqual(target.parent, self.directory / override)
        occupied = self.directory / "ordinary file"
        occupied.write_text("sentinel")
        failure = run("sh", SCRIPT, "--basic", "--output", occupied / "nested")
        self.assertNotEqual(failure.returncode, 0)
        self.assertIn("cannot create output directory", failure.stderr)
        denied = self.directory / "unwritable"
        denied.mkdir(mode=0o500)
        try:
            if not os.access(denied, os.W_OK):
                failure = run("sh", SCRIPT, "--basic", "--output", denied)
                self.assertNotEqual(failure.returncode, 0)
                self.assertIn("cannot write to output directory", failure.stderr)
        finally:
            denied.chmod(0o700)
        ignored = run("git", "-C", REPO.parents[1], "check-ignore", "--no-index",
                      "results/20261218T124749Z.example.lab/inventory.json",
                      "tools/linux-inventory/results/dingle2.tar.xz", check=True)
        self.assertEqual(len(ignored.stdout.splitlines()), 2)

    def test_unsafe_missing_and_anonymous_hostnames(self):
        for hostname, options, expected in (
            ("exit 1", (), "unknown-host"),
            ("true", (), "unknown-host.2"),
            (r"printf '../../bad host/$name\n'", (), "bad_host__name"),
            (r"printf 'private-host\n'", ("--sanitize",), "anonymous"),
        ):
            with self.subTest(hostname=hostname, options=options):
                target = inventory(run("sh", SCRIPT, "--basic", *options,
                                       cwd=self.directory, env=self.naming_env(hostname)))
                self.assertEqual(target, self.directory / f"results/inventory.20261218T124749Z.{expected}")
        real = inventory(run("sh", SCRIPT, "--basic", "--sanitize", "--output", self.directory))
        self.assertRegex(real.name, r"^inventory\.\d{8}T\d{6}Z\.anonymous$")

    def test_concurrent_names_preserve_directories_and_standalone_archives(self):
        output = self.directory / "results"
        output.mkdir()
        base = "inventory.20261218T124749Z.example.lab"
        original = output / base
        original.mkdir()
        (original / "marker").write_text("prior inventory")
        standalone = output / f"{base}.2.tar.gz"
        standalone.write_bytes(b"prior archive")
        env = self.naming_env()

        def collect(_):
            return inventory(run("sh", SCRIPT, "--basic", "--archive", cwd=self.directory, env=env))

        with ThreadPoolExecutor(max_workers=3) as executor:
            targets = list(executor.map(collect, range(3)))
        self.assertEqual({target.name for target in targets}, {f"{base}.{i}" for i in (3, 4, 5)})
        for target in targets:
            self.verify_schema(target)
            archive = target.with_name(target.name + ".tar.gz")
            with tarfile.open(archive) as recorded:
                self.assertIn(f"{target.name}/inventory.json", recorded.getnames())
        self.assertEqual((original / "marker").read_text(), "prior inventory")
        self.assertEqual(standalone.read_bytes(), b"prior archive")

    def test_sanitized_archive_and_comparison(self):
        target = inventory(run("sh", SCRIPT, "--full", "--sanitize", "--runtime",
                               "--archive", "--output", self.directory))
        info, rows = self.verify_schema(target)
        self.assertTrue(info["options"]["reduced_collection"])
        for path in ("storage/mounts.txt", "storage/uuid-duplicates.tsv",
                     "boot/uboot-env.txt", "performance/processes.txt",
                     "updates/status.txt", "kernel/cmdline.txt"):
            self.assertEqual(rows[path]["status"], "omitted", path)
            self.assertFalse((target / path).exists())
        self.assertFalse((target / "logs").exists())
        archive = Path(str(target) + ".tar.gz")
        self.assertEqual(stat.S_IMODE(archive.stat().st_mode), 0o600)
        with tarfile.open(archive) as tar:
            self.assertIn(f"{target.name}/inventory.json", tar.getnames())
        match = run("sh", SCRIPT, "--compare", target, target, check=True)
        self.assertEqual(match.stdout, "")
        changed = self.directory / "changed"
        shutil.copytree(target, changed)
        with (changed / "summary.tsv").open("a") as out:
            out.write("fixture_only\tbefore only\n")
        original = (changed / "summary.tsv").read_text()
        original = re.sub(r"^kernel_release\t.*$", "kernel_release\tfixture-kernel",
                          original, flags=re.M)
        (changed / "summary.tsv").write_text(original)
        (changed / "collection.log").write_text("different timestamp\n")
        diff = run("sh", SCRIPT, "--compare", target, changed, check=True).stdout
        self.assertIn("+kernel_release\tfixture-kernel", diff)
        self.assertNotIn("fixture_only", diff)
        self.assertNotIn("timestamp", diff)
        reports = self.directory / "comparison reports"
        result = run("sh", SCRIPT, "--compare", "--output", reports, target, changed, check=True)
        saved = Path(result.stdout.strip().removeprefix("Comparison: "))
        self.assertEqual(saved.parent, reports)
        self.assertIn("fixture-kernel", (saved / "comparison.md").read_text())
        data = json.loads((saved / "comparison.json").read_text())
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual([change["evidence"] for change in data["changes"]], ["summary.tsv"])
        self.assertEqual(stat.S_IMODE((saved / "comparison.json").stat().st_mode), 0o600)

    def test_failures_preserve_partial_output(self):
        command = self.directory / "hostname"
        command.write_text("#!/bin/sh\nprintf 'partial stdout\\n'\nprintf 'diagnostic\\n' >&2\nexit 42\n")
        command.chmod(0o700)
        env = dict(os.environ, PATH=f"{self.directory}:{os.environ['PATH']}")
        target = inventory(run("sh", SCRIPT, "--basic", "--output", self.directory, env=env))
        _, rows = self.verify_schema(target)
        row = rows["system/hostname.txt"]
        self.assertEqual((row["status"], row["exit_code"]), ("command_failure", "42"))
        self.assertEqual((target / row["path"]).read_text(), "partial stdout\n")
        self.assertEqual((target / row["stderr"]).read_text(), "diagnostic\n")
        self.assertNotEqual(run("sh", SCRIPT, "--sanitize", "--boot-env").returncode, 0)
        self.assertNotEqual(run("sh", SCRIPT, "--timeout", "0").returncode, 0)

    def test_timeout_and_truncation(self):
        if not shutil.which("timeout"):
            self.skipTest("timeout is unavailable")
        command = self.directory / "hostname"
        command.write_text("#!/bin/sh\nprintf 'partial before timeout\\n'\nexec sleep 10\n")
        command.chmod(0o700)
        env = dict(os.environ, PATH=f"{self.directory}:{os.environ['PATH']}")
        target = inventory(run("sh", SCRIPT, "--basic", "--timeout", "1",
                               "--output", self.directory, env=env))
        row = manifest(target)["system/hostname.txt"]
        self.assertEqual(row["status"], "timeout")
        self.assertGreaterEqual(int(row["duration_seconds"]), 1)
        self.assertIn("partial before timeout", (target / row["path"]).read_text())
        command.write_text("#!/bin/sh\nprintf 'Permission denied\\n' >&2\nexit 1\n")
        target = inventory(run("sh", SCRIPT, "--basic", "--output", self.directory, env=env))
        self.assertEqual(manifest(target)["system/hostname.txt"]["status"], "insufficient_permissions")
        command.write_text("#!/bin/sh\nexec dd if=/dev/zero bs=1024 count=10000\n")
        target = inventory(run("sh", SCRIPT, "--basic", "--output", self.directory, env=env))
        row = manifest(target)["system/hostname.txt"]
        self.assertEqual(row["status"], "truncated")
        self.assertGreater((target / row["path"]).stat().st_size, 0)

    def test_build_host_preserves_smaller_inherited_file_size_limit(self):
        helper = self.directory / "hostname"
        helper.write_text("#!/bin/sh\nexec dd if=/dev/zero bs=1024 count=10000\n")
        helper.chmod(0o700)
        env = dict(os.environ, PATH=f"{self.directory}:{os.environ['PATH']}")
        target = inventory(run("dash", "-c", 'ulimit -S -f 2048 || exit; exec "$@"', "limit",
                               "dash", SCRIPT, "--basic", "--build-host", "--output",
                               self.directory, env=env))
        value = re.search(r"^Max file size\s+(\d+)", (target / "build-host/process-limits.txt").read_text(), re.M)
        self.assertLess(int(value[1]), 4 * 1024 * 1024)
        self.assertEqual((target / "system/hostname.txt").stat().st_size, int(value[1]))
        self.assertEqual(manifest(target)["system/hostname.txt"]["status"], "truncated")

    def test_build_host_and_runtime_comparison(self):
        project = self.directory / "fixture build"
        (project / "conf").mkdir(parents=True)
        (project / "downloads").mkdir()
        (project / "conf/local.conf").write_text(
            'MACHINE = "fixture"\nDL_DIR = "${TOPDIR}/downloads"\n'
            'BB_NUMBER_THREADS = "4"\nSECRET = "fixture-secret"\n'
        )
        target = inventory(run("bash", "--posix", SCRIPT, "--basic", "--build-host",
                               "--build-dir", project, "--project-dir", project, "--build-usage",
                               "--output", self.directory))
        info, rows = self.verify_schema(target)
        self.assertTrue(info["options"]["build_host"])
        self.assertTrue(info["options"]["build_usage"])
        limits = (target / "build-host/process-limits.txt").read_text()
        limit = re.search(r"^Max file size\s+(\S+)\s+(\S+)", limits, re.M)
        inherited = tuple("unlimited" if value == resource.RLIM_INFINITY else str(value)
                          for value in resource.getrlimit(resource.RLIMIT_FSIZE))
        self.assertEqual(limit.groups(), inherited)
        settings = (target / "build-host/project-config.tsv").read_text()
        self.assertIn("BB_NUMBER_THREADS", settings)
        self.assertNotIn("fixture-secret", settings)
        self.assertEqual(rows["build-host/cache-kib.txt"]["status"], "ok")
        self.assertIn("/downloads", (target / "build-host/cache-kib.txt").read_text())
        changed = self.directory / "changed"
        shutil.copytree(target, changed)
        for directory, status in ((target, "fixture-state-old"), (changed, "fixture-state-new")):
            (directory / "services").mkdir(exist_ok=True)
            (directory / "services/running.txt").write_text(status + "\n")
            with (directory / "manifest.tsv").open("a") as out:
                out.write("services/running.txt\tok\t0\tfixture\t0\t-\n")
        default = run("sh", SCRIPT, "--compare", target, changed, check=True).stdout
        runtime = run("sh", SCRIPT, "--compare", "--runtime", target, changed, check=True).stdout
        self.assertNotIn("fixture-state", default)
        self.assertIn("+fixture-state-new", runtime)

    def test_build_host_kas_and_existing_configuration(self):
        if not shutil.which("git") or run("python3", "-I", "-c", "import yaml").returncode:
            self.skipTest("Git or PyYAML unavailable")
        project = self.directory / "fixture project"
        project.mkdir()
        build = self.directory / "existing build"
        (build / "conf").mkdir(parents=True)
        poky = project / "sources/poky"
        layer = poky / "meta"
        (layer / "conf").mkdir(parents=True)
        extra_layer = poky / "meta-extra"
        (extra_layer / "conf").mkdir(parents=True)
        (extra_layer / "conf/layer.conf").write_text('LAYERDEPENDS_extra = "core"\n')
        (layer / "conf/layer.conf").write_text(
            'BBFILE_COLLECTIONS += "core"\nLAYERSERIES_CORENAMES = "scarthgap"\n'
            'LAYERDEPENDS_core = "base"\n'
        )
        (project / ".gitattributes").write_text("README filter=fixture\n")
        for repo, files in ((project, ("README", ".gitattributes")),
                            (poky, ("README", "meta/conf/layer.conf", "meta-extra/conf/layer.conf"))):
            (repo / "README").write_text("fixture\n")
            run("git", "-C", repo, "init", "-q", check=True)
            run("git", "-C", repo, "add", *files, check=True)
            run("git", "-C", repo, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                "commit", "-qm", "fixture", check=True)
        (project / "common.yml").write_text("header: {version: 14}\ndistro: poky\n")
        (project / "build-a.yml").write_text(
            "header: {version: 14, includes: [common.yml]}\nmachine: qemux86-64\n"
            "target: [core-image-minimal, core-image-base]\nrepos:\n  poky:\n"
            "    url: https://user:fixture-secret@example.invalid/poky?auth=fixture-token\n"
            "    path: sources/poky\n    branch: scarthgap\n    layers: {meta: {}, meta-extra: {}}\n"
            "  nested:\n    path: sources/poky/meta\n"
        )
        (project / "build-b.yml").write_text("header: {version: 14}\nmachine: qemuarm64\n")
        (build / "conf/local.conf").write_text(
            'MACHINE = "qemux86-64"\nDISTRO ?= "poky"\nPACKAGE_CLASSES = "package_deb"\n'
            'BB_NUMBER_THREADS = "4"\nPARALLEL_MAKE = "-j 4"\n'
            'TMPDIR = "${TOPDIR}/custom-temp"\n'
            'DEPLOY_DIR_IMAGE = "${TOPDIR}/release bundle"\n'
            'SSTATE_DIR = "${SOME_UNRESOLVED_VAR}/cache"\n'
        )
        # A separate no-space layer path also exercises multiline BBLAYERS parsing.
        layer_link = self.directory / "layer-path"
        checkout_alias = self.directory / "checkout-alias"
        checkout_alias.symlink_to(poky, target_is_directory=True)
        (layer_link / "conf").mkdir(parents=True)
        (layer_link / "conf/layer.conf").write_text('LAYERDEPENDS_fixture = "core"\n')
        (build / "conf/bblayers.conf").write_text(
            f'BBLAYERS = " \\\n  {layer_link} \\\n'
            f'  {checkout_alias}/meta/../meta \\\n  {checkout_alias}/meta-extra \\\n"\n'
        )
        deploy = build / "release bundle"
        deploy.mkdir()
        (deploy / "fixture.manifest").write_text("fixture all 1.0\n")
        (deploy / "fixture.spdx.json").write_text("{}\n")
        tools = self.directory / "bin"
        tools.mkdir()
        sentinel = self.directory / "bitbake-was-run"
        filter_sentinel = self.directory / "git-filter-was-run"
        run("git", "-C", project, "config", "filter.fixture.clean",
            f"touch '{filter_sentinel}'; cat", check=True)
        (project / "README").write_text("fixture changed\n")
        bitbake = tools / "bitbake"
        bitbake.write_text(f"#!/bin/sh\ntouch '{sentinel}'\nexit 42\n")
        bitbake.chmod(0o700)
        env = dict(os.environ, PATH=f"{tools}:{os.environ['PATH']}")
        args = ("--basic", "--build-host", "--project-dir", project, "--build-dir", build,
                "--output", self.directory)
        target = inventory(run("dash", SCRIPT, *args, env=env))
        info, rows = self.verify_schema(target)
        kas_rows = tsv(target / "build-host/kas-config.tsv")
        self.assertIn(("setting", "machine", "qemux86-64"), {(r["kind"], r["key"], r["value"]) for r in kas_rows})
        self.assertTrue(any(r["value"] == "qemuarm64" for r in kas_rows))
        self.assertTrue(any(r["kind"] == "include" and r["value"].endswith("common.yml") for r in kas_rows))
        self.assertNotIn("fixture-secret", (target / "build-host/kas-config.tsv").read_text())
        self.assertNotIn("fixture-token", (target / "build-host/kas-config.tsv").read_text())
        checkouts = tsv(target / "build-host/project-git.tsv")
        git_rows = {r["checkout"]: r for r in checkouts}
        self.assertEqual(len(checkouts), 2)
        self.assertEqual(git_rows[str(project)]["working_tree"], "dirty")
        self.assertEqual(git_rows[str(poky)]["working_tree"], "clean")
        settings = {r["setting"]: r for r in tsv(target / "build-host/build-settings.tsv")}
        self.assertEqual(settings["DEPLOY_DIR_IMAGE"]["resolved_value"], str(deploy))
        self.assertEqual(settings["SSTATE_DIR"]["state"], "expression")
        self.assertEqual(settings["PACKAGE_CLASSES"]["value"], "package_deb")
        self.assertEqual(settings["PARALLEL_MAKE"]["value"], "-j 4")
        self.assertIn("LAYERDEPENDS_fixture", (target / "build-host/layers.tsv").read_text())
        self.assertIn("LAYERDEPENDS_core", (target / "build-host/layers.tsv").read_text())
        layer_rows = tsv(target / "build-host/layers.tsv")
        self.assertEqual({r["layer"] for r in layer_rows}, {str(layer), str(extra_layer), str(layer_link)})
        self.assertEqual(sum(r["setting"] == "LAYERDEPENDS_core" for r in layer_rows), 1)
        discovery = tsv(target / "build-host/layer-discovery.tsv")
        self.assertEqual({r["source"] for r in discovery if r["layer"] == str(layer)}, {"kas", "bblayers"})
        discovery = tsv(target / "build-host/repository-discovery.tsv")
        self.assertTrue({"kas", "bblayers"} <= {r["source"] for r in discovery if r["checkout"] == str(poky)})
        self.assertEqual({r["value"] for r in info["project"] if r["field"] == "repository"}, set(git_rows))
        json_layers = [r["value"] for r in info["project"] if r["field"] == "layer"]
        self.assertCountEqual(json_layers, [str(layer), str(extra_layer), str(layer_link)])
        for path in ("build-host/project-config.tsv", "build-host/layers.tsv"):
            self.assertEqual(rows[path]["status"], "ok", path)
            self.assertEqual(rows[path]["stderr"], "-")
        self.assertIn("scarthgap", (target / "build-host/yocto-prerequisites.tsv").read_text())
        artifacts = (target / "yocto/artifacts.tsv").read_text()
        self.assertIn("release bundle/fixture.manifest", artifacts)
        self.assertIn("release bundle/fixture.spdx.json", artifacts)
        self.assertIn("configured_build\tmachine\tqemux86-64", (target / "system/build-correlation.tsv").read_text())
        self.assertEqual(rows["build-host/cache-kib.txt"]["status"], "omitted")
        summary = (target / "summary.md").read_text()
        self.assertIn("Inherited resource limits", summary)
        self.assertIn("Development tools", summary)
        self.assertIn("Yocto host prerequisites", summary)
        self.assertIn("Effective BitBake configuration: unavailable", summary)
        for path in ("build-host/repository-discovery.tsv", "build-host/layer-discovery.tsv",
                     "build-host/build-settings.tsv", "yocto/artifact-search.tsv"):
            self.assertIn(f"]({path})", summary)
            self.assertTrue((target / path).is_file())
        layer_info = next(r for r in info["project"] if r["field"] == "layer" and r["value"] == str(layer))
        self.assertCountEqual(layer_info["sources"], ["bblayers", "kas"])
        self.assertEqual(summary.count(f"    layer  {layer}  ["), 1)
        self.assertEqual(summary.count(f"    repository  {poky}  "), 1)
        self.assertFalse(sentinel.exists())
        self.assertFalse(filter_sentinel.exists())
        selected = inventory(run("dash", SCRIPT, *args, "--kas-config", "build-a.yml", env=env))
        selection = (selected / "build-host/kas-config.tsv").read_text()
        self.assertIn("qemux86-64", selection)
        self.assertIn("common.yml", selection)
        self.assertNotIn("qemuarm64", selection)

    def test_build_host_reduced(self):
        engine = ("busybox", "ash") if shutil.which("busybox") else ("dash",)
        redacted = inventory(run(*engine, SCRIPT, "--basic", "--sanitize", "--build-host",
                                 "--output", self.directory))
        data, rows = self.verify_schema(redacted)
        self.assertTrue(data["options"]["build_host"])
        self.assertTrue(data["options"]["reduced_collection"])
        self.assertEqual(rows["build-host/process-limits.txt"]["status"], "ok")
        self.assertNotIn("build-host/host-identity.tsv", rows)
        self.assertIn("Inherited resource limits", (redacted / "summary.md").read_text())

    def test_artifact_search_explains_empty_missing_unresolved_and_denied_paths(self):
        build = self.directory / "fixture-build"
        (build / "conf").mkdir(parents=True)
        (build / "empty").mkdir()
        denied = build / "denied"
        denied.mkdir()
        denied.chmod(0)
        self.addCleanup(denied.chmod, 0o700)
        (build / "conf/local.conf").write_text(
            'TMPDIR = "${TOPDIR}/missing"\n'
            'DEPLOY_DIR = "${DEPLOY_ROOT}/images"\n'
            'DEPLOY_DIR_IMAGE = "${TOPDIR}/empty"\n'
            'DEPLOY_DIR_IMAGE = "${TOPDIR}/denied"\n'
        )
        target = inventory(run("dash", SCRIPT, "--basic", "--build-host", "--build-dir",
                               build, "--output", self.directory))
        _, manifest_rows = self.verify_schema(target)
        reports = {r["path"]: r["status"] for r in tsv(target / "yocto/artifact-search.tsv")}
        self.assertEqual(reports[str(build / "empty")], "empty")
        self.assertEqual(reports[str(build / "missing")], "missing_directory")
        self.assertEqual(reports["${DEPLOY_ROOT}/images"], "unresolved")
        if os.geteuid() != 0:
            self.assertEqual(reports[str(denied)], "insufficient_permissions")
            self.assertIn("Permission denied", (target / manifest_rows["yocto/artifacts.tsv"]["stderr"]).read_text())
        self.assertNotIn(str(build / "empty"), (target / "yocto/artifacts.tsv").read_text())

    def test_namespaced_root_on_read_only_mount(self):
        if run("unshare", "-Ur", "true").returncode:
            self.skipTest("user namespaces unavailable")
        root_mode = next(line.split()[5] for line in Path("/proc/self/mountinfo").read_text().splitlines()
                         if line.split()[4] == "/")
        if "ro" not in root_mode.split(","):
            self.skipTest("live root mount is writable")
        target = inventory(run("unshare", "-Ur", "sh", SCRIPT, "--basic", "--sanitize",
                               "--output", self.directory))
        info, _ = self.verify_schema(target)
        self.assertEqual(info["system"]["privileged"], "yes")


class BusyBoxFixtureTests(InventoryTestCase):
    def setUp(self):
        super().setUp()
        busybox = shutil.which("busybox")
        self.chroot = shutil.which("chroot", path=os.environ["PATH"] + ":/usr/sbin:/sbin")
        if not busybox or not self.chroot or run("unshare", "-Ur", "true").returncode:
            self.skipTest("BusyBox, chroot or user namespaces unavailable")
        self.root = self.directory / "root"
        for directory in ("bin", "sbin", "etc", "tmp", "out", "dev", "proc/1", "proc/self",
                          "proc/sys/kernel", "sys/class/block", "run/udev/data"):
            (self.root / directory).mkdir(parents=True, exist_ok=True)
        (self.root / "dev/null").touch()
        shutil.copy(busybox, self.root / "bin/busybox")
        # A dynamically linked BusyBox needs its existing host loader and libraries.
        libs = run("ldd", busybox)
        for path in re.findall(r"(?:=>\s+|^\s*)(/\S+)", libs.stdout, re.M):
            dest = self.root / path.lstrip("/")
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(path, dest)
        applets = run(busybox, "--list", check=True).stdout.splitlines()
        for applet in applets:
            if applet not in (
                "busybox", "ip", "ifconfig", "route", "dmesg", "mount", "dpkg", "dpkg-deb",
                "rpm", "rpm2cpio",
            ):
                (self.root / "bin" / applet).symlink_to("busybox")
        shutil.copyfile(SCRIPT, self.root / "inventory.sh")
        self.write("proc/1/comm", "init\n")
        self.write("proc/self/mountinfo", "10 1 179:2 / / ro - ext4 /dev/mmcblk0p2 ro\n")
        self.write("proc/filesystems", "ext4\nnodev\toverlay\n")
        self.write("proc/sys/kernel/tainted", "0\n")
        # No kernel or package databases are inherited from the host fixture.
        (self.root / "sbin/rauc").write_text(
            "#!/bin/sh\ncase \"$*\" in\n"
            "'--version') printf 'rauc 1.12\\n';;\n"
            "'status --detailed') printf 'Booted from: rootfs.1\\n';;\n"
            "*) exit 42;;\nesac\n"
        )
        (self.root / "sbin/rauc").chmod(0o700)

        self.write("sbin/busctl", """#!/bin/sh
[ "$1" = --system ] && [ "$2" = --auto-start=no ] || exit 42
case "$*" in
    *GetSlotStatus) printf '%s\n' 'a(sa{sv}) 1 "rootfs.1" 3 "state" s "booted" "bootname" s "B" "boot-status" s "good"';;
    *BootSlot) printf '%s\n' 's "B"';;
    *GetPrimary) printf '%s\n' 's "rootfs.1"';;
    *) exit 42;;
esac
""")
        (self.root / "sbin/busctl").chmod(0o700)

    def write(self, name, contents):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents)

    def command(self, name, body, replace_applet=False):
        if replace_applet:
            (self.root / "bin" / name).unlink()
        self.write(f"sbin/{name}", "#!/bin/sh\n" + body)
        (self.root / "sbin" / name).chmod(0o700)

    def test_storage_health_opt_in_without_device_endpoints(self):
        ordinary = self.collect("--basic")
        requested = self.collect("--basic", "--storage-health")
        self.assertEqual(manifest(ordinary)["storage/device-health.txt"]["status"], "omitted")
        data, rows = self.verify_schema(requested)
        self.assertTrue(data["options"]["storage_health"])
        self.assertNotIn("storage/device-health.txt", rows)

    def test_artifacts_can_be_absent_without_collection_failure(self):
        self.write("build/conf/local.conf", 'DEPLOY_DIR_IMAGE = "${TOPDIR}/deploy/images/board"\n')
        (self.root / "build/deploy/images/board").mkdir(parents=True)
        target = self.collect("--basic", "--build-host", "--build-dir", "/build")
        _, rows = self.verify_schema(target)
        self.assertEqual(rows["yocto/artifacts.tsv"]["status"], "empty")
        self.assertEqual(rows["yocto/artifacts.tsv"]["stderr"], "-")
        self.assertEqual(tsv(target / "yocto/artifact-search.tsv")[0]["status"], "empty")

    def collect(self, *args):
        return inventory(run("unshare", "-Ur", self.chroot, self.root, "/bin/env",
                             "PATH=/bin", "/bin/sh", "/inventory.sh", "--output",
                             "/out", *args), self.root)

    def test_lvm_reporting_uses_read_only_options(self):
        for field, value in (("dev", "8:1"), ("size", "20000"), ("partition", "1")):
            self.write(f"sys/class/block/sda1/{field}", value + "\n")
        self.write("run/udev/data/b8:1", "E:ID_FS_TYPE=LVM2_member\n")
        for tool in ("pvs", "vgs", "lvs"):
            self.write(f"sbin/{tool}", """#!/bin/sh
[ "$1" = --readonly ] && [ "$2" = --nohints ] && [ -d "$LVM_SYSTEM_DIR" ] || exit 42
printf 'fixture-vg\t123456\n'
""")
            (self.root / f"sbin/{tool}").chmod(0o700)
        target = self.collect("--full")
        for report in ("pvs", "vgs", "lvs"):
            name = f"storage/lvm-{report}.tsv"
            self.assertEqual(manifest(target)[name]["status"], "ok", name)
            self.assertIn("fixture-vg", (target / name).read_text())
        self.assertFalse(any(target.glob(".lvm.*")))

    def test_lvm_zero_exit_with_denied_partial_and_valid_empty_results(self):
        self.write("sys/class/block/dm-0/dm/uuid", "LVM-fixture\n")
        self.write("sys/class/block/dm-0/dm/name", "fixture-root\n")
        self.write("sys/class/block/dm-0/dev", "253:0\n")
        self.write("sys/class/block/dm-0/size", "20000\n")
        denied = """printf '%s\n' 'WARNING: Running as a non-root user.' \
    '/dev/mapper/control: open failed: Permission denied' >&2
"""
        self.command("pvs", "printf 'PV\tVG\tPSize\n'\n" + denied)
        self.command("vgs", "printf 'VG\tVSize\nfixture-vg\t1000\n'\n" + denied)
        self.command("lvs", "printf 'VG\tLV\tLSize\n'\n")
        target = self.collect("--full")
        rows = manifest(target)
        for tool, status in (("pvs", "insufficient_permissions"), ("vgs", "partial"), ("lvs", "empty")):
            self.assertEqual(rows[f"storage/lvm-{tool}.tsv"]["status"], status)
            self.assertEqual(rows[f"storage/lvm-{tool}.tsv"]["exit_code"], "0")
        self.assertIn("fixture-vg", (target / "storage/lvm-vgs.tsv").read_text())
        self.assertIn("LVM-fixture", (target / "storage/device-mapper.tsv").read_text())
        self.assertIn("Privileged execution may be required", (target / "summary.md").read_text())

    def test_dts_status_and_fallback(self):
        self.write("sys/firmware/devicetree/base/model", "Fixture board\0")
        self.write("sys/firmware/devicetree/base/aliases/serial0", "/soc/uart\0")
        self.write("sys/firmware/fdt", "boot DTB fixture")
        complete = "printf '/dts-v1/;\\n\\n/ {\\n\\tmodel = \"Fixture\";\\n};\\n'\n"
        warning = "printf '<stdout>: Warning (fixture): example\\n' >&2\n"
        for body, expected in (
            (complete, "ok"),
            (complete + warning, "warning"),
            ("printf '/dts-v1/;\\n/ {\\n'\n" + warning, "partial"),
            ("printf '/dts-v1/;\\n/ {\\n'\nexit 1\n", "partial"),
            ("printf 'FATAL ERROR\\n' >&2\nexit 1\n", "command_failure"),
            ("exec awk 'BEGIN {for (i=0;i<10000;i++) printf \"%01024d\\n\",i}'\n", "truncated"),
        ):
            with self.subTest(expected=expected, body=body):
                self.command("dtc", body)
                target = self.collect("--basic", "--device-tree")
                row = manifest(target)["devicetree/live.dts"]
                self.assertEqual(row["status"], expected)
                self.assertEqual((target / "devicetree/live-properties.tar").exists(),
                                 expected not in ("ok", "warning"))
                if expected == "warning":
                    self.assertTrue((target / row["path"]).read_text().endswith("};\n"))
                    self.assertIn("Warning", (target / row["stderr"]).read_text())
                self.assertTrue((target / "devicetree/boot.dtb").is_file())
                self.assertIn("serial0", (target / "devicetree/aliases.tsv").read_text())

    def test_diagnostic_status_and_individual_sysfs_reads(self):
        self.command("readlink", """if [ "$*" = '-v /proc/self/exe' ]; then exit 0; fi
if [ "$*" = '-v /proc/1/exe' ]; then
    printf 'readlink: /proc/1/exe: Permission denied\n' >&2
    exit 1
fi
exec /bin/busybox readlink "$@"
""", replace_applet=True)
        self.command("cat", """case "$1" in
    /sys/class/net/fixture/carrier) printf 'cat: Invalid argument\n' >&2; exit 1;;
    /sys/class/net/fixture/operstate) printf 'cat: Permission denied\n' >&2; exit 1;;
esac
exec /bin/busybox cat "$@"
""", replace_applet=True)
        self.command("gpioinfo", "printf 'gpioinfo: Operation not permitted\\n' >&2\nexit 1\n")
        self.command("dpkg-query", "printf 'cannot open /var/lib/dpkg/status: Permission denied\\n' >&2\nexit 0\n")
        self.command("ssh", "printf 'OpenSSH_fixture\\n' >&2\n")
        for attribute in ("carrier", "operstate", "mtu"):
            self.write(f"sys/class/net/fixture/{attribute}", "1500\n")
        target = self.collect("--full")
        rows = manifest(target)
        for path in ("system/init-executable.txt", "hardware/gpio.txt", "software/dpkg.txt"):
            self.assertEqual(rows[path]["status"], "insufficient_permissions", path)
        peripheral = rows["hardware/peripherals.tsv"]
        self.assertEqual(peripheral["status"], "partial")
        self.assertIn("fixture\tmtu\t1500", (target / peripheral["path"]).read_text())
        diagnostics = (target / peripheral["stderr"]).read_text()
        self.assertIn("Unsupported attribute /sys/class/net/fixture/carrier", diagnostics)
        self.assertIn("/sys/class/net/fixture/operstate: cat: Permission denied", diagnostics)
        summary = (target / "summary.md").read_text()
        self.assertIn("OpenSSH_fixture", summary)
        self.assertIn("hardware/gpio.txt  insufficient_permissions", summary)
        self.assertIn("software/dpkg.txt  insufficient_permissions", summary)
        for heading in ("## LVM", "## Overlay filesystem architecture", "## Important findings"):
            self.assertNotIn(heading, summary)
        self.assertEqual(rows["storage/lvm-vgs.tsv"]["status"], "not_applicable")

    def test_summary_capacity_context_and_evidence_links(self):
        self.write("proc/self/mountinfo",
                   "10 1 179:2 / / ro - ext4 /dev/mmcblk0p2 ro\n"
                   "11 10 179:3 / /data rw - ext4 /dev/mmcblk0p3 rw\n"
                   "12 10 179:4 / /opt ro - ext4 /dev/mmcblk0p4 ro\n")
        (self.root / "data").mkdir()
        (self.root / "opt").mkdir()
        for part, size in ((2, 200000), (3, 5500000), (4, 131072)):
            for name, value in (("partition", part), ("dev", f"179:{part}"), ("size", size)):
                self.write(f"sys/class/block/mmcblk0p{part}/{name}", f"{value}\n")
        self.command("df", """printf '%s\n' 'Filesystem 1024-blocks Used Available Capacity Mounted on' \
    '/dev/mmcblk0p2 99500 93700 2960 97% /' \
    '/dev/mmcblk0p3 1677722 1650000 0 100% /data' \
    '/dev/mmcblk0p4 56037 46 51405 1% /opt'
""", replace_applet=True)
        target = self.collect("--basic")
        summary = (target / "summary.md").read_text()
        self.assertIn("[informational] / (ext4, read_only) is 97% used", summary)
        self.assertIn("Limited spare capacity in the mounted image", summary)
        self.assertIn("[critical] /data (ext4, writable) is 100% used", summary)
        self.assertIn("Low free space can cause writes", summary)
        self.assertIn("[advisory] /data", summary)
        self.assertIn("Inspect filesystem geometry", summary)
        self.assertIn("Normal ext filesystem overhead", summary)
        self.assertEqual(re.findall(r"\[Evidence\]\((.+?)\)", summary),
                         ["storage/filesystem-capacity.tsv"])

    def test_partial_df_and_device_tree_archive(self):
        self.write("sys/firmware/devicetree/base/model", "Fixture board\0")
        self.write("sys/firmware/devicetree/base/soc/device/status", "okay\0")
        self.write("sys/firmware/devicetree/base/soc/status", "disabled\0")
        self.write("proc/self/mountinfo", "10 1 179:2 / / ro - ext4 /dev/mmcblk0p2 ro\n"
                   "11 10 0:23 / /unreachable-overlay rw - overlay overlay rw,lowerdir=/lower\n")
        (self.root / "bin/df").unlink()
        self.write("sbin/df", "#!/bin/sh\nprintf '%s\\n' 'Filesystem 1024-blocks Used Available Capacity Mounted on' '/dev/root 1000 500 450 53% /'\n")
        (self.root / "sbin/df").chmod(0o700)
        target = self.collect("--full")
        _, rows = self.verify_schema(target)
        self.assertEqual(rows["storage/filesystem-usage.txt"]["status"], "partial")
        self.assertIn("unreachable-overlay", (target / "storage/filesystem-usage.txt.stderr").read_text())
        self.assertIn("/dev/root", (target / "storage/filesystem-usage.txt").read_text())
        states = {row["node"]: row for row in tsv(target / "devicetree/effective-status.tsv")}
        self.assertEqual(states["/soc/device"]["effective_status"], "disabled_by_ancestor")
        with tarfile.open(target / "devicetree/live-properties.tar") as archive:
            self.assertIn("./model", archive.getnames())
        reduced = self.collect("--sanitize")
        self.assertFalse((reduced / "devicetree/live-properties.tar").exists())

    def test_yocto_unmanaged_busybox(self):
        self.write("etc/os-release", 'NAME="My appliance"\nID=appliance\n')
        self.write("etc/build", 'DISTRO="appliance"\nMACHINE="sample-board"\nIMAGE_BASENAME="example-image"\n')
        self.write("usr/share/example-image.manifest", "busybox cortexa53 1.37\n")
        for directory in ("etc/credstore", "etc/ssl/private", "etc/app/conf", "etc/lvm/backup",
                          "usr/share/unrelated", "build/private"):
            self.write(f"{directory}/private.manifest", "private-package 1.0\n")
        self.write("build/tmp/deploy/images/board/custom.manifest", "build-package board 2.0\n")
        self.write("build/tmp/deploy/spdx/board/custom.spdx.json", "{}\n")
        self.write("build/buildhistory/metadata-revs", "meta-fixture = example:1234\n")
        self.write("build/kas.yml", "header: {version: 14}\nmachine: fixture\n")
        (self.root / "usr/share/sbom").symlink_to("/etc/credstore")
        self.write("etc/credstore/deploy/images/board/secret.manifest", "secret-package 1.0\n")
        (self.root / "build/tmp-secret").symlink_to("/etc/credstore")
        target = self.collect("--full", "--build-host", "--build-dir", "/build", "--project-dir", "/build")
        info, rows = self.verify_schema(target)
        self.assertEqual(info["system"]["yocto_evidence"], "detected")
        self.assertEqual(rows["software/packages.txt"]["status"], "not_applicable")
        self.assertEqual(rows["services/systemd.txt"]["status"], "not_applicable")
        self.assertEqual(rows["boot/efi-platform-size.txt"]["status"], "missing_file")
        self.assertEqual(rows["updates/rauc-path.txt"]["status"], "ok")
        self.assertIn("/sbin/rauc", (target / "updates/rauc-path.txt").read_text())
        self.assertIn("MACHINE", (target / "yocto/build.tsv").read_text())
        paths = (target / "yocto/artifacts.tsv").read_text()
        published = (target / "yocto/published-metadata.tsv").read_text()
        self.assertIn("busybox", published)
        self.assertIn("build-package", published)
        self.assertIn("custom.spdx.json", paths)
        self.assertIn("/build/buildhistory", paths)
        self.assertNotIn("private.manifest", paths)
        self.assertNotIn("secret.manifest", paths)
        self.assertNotIn("private-package", published)
        self.assertFalse((target / "yocto/artifacts.tsv.stderr").exists())
        self.assertIn("/build/kas.yml", (target / "build-host/project-config.tsv").read_text())
        self.assertEqual(rows["build-host/kas-config.tsv"]["status"], "missing_command")

    def test_debian_cache_metadata_and_secret_omission(self):
        self.write("etc/os-release", 'NAME="Vendor Linux"\nID=vendor\nID_LIKE="debian"\n')
        self.write("etc/debian_version", "13.4\n")
        self.write("etc/apt/sources.list", "deb [signed-by=/etc/apt/keyrings/vendor.gpg] "
                   "https://user:testcredential@vendor.invalid/suite stable main\n")
        self.write("etc/apt/auth.conf", "machine vendor.invalid login user password auth-secret\n")
        self.write("var/cache/debconf/templates.dat", "Name: vendor/example\nType: password\n"
                   "Default: secret-default\n")
        self.write("var/cache/debconf/config.dat", "Name: vendor/example\nValue: secret-value\n")
        self.write("sbin/dpkg-query", """#!/bin/sh
case "$*" in
    *Conffiles*) exit 0;;
    *Description*) printf 'vendor-app details\n';;
    *Status-Abbrev*) printf 'vendor-app\t1\tall\tii \ndebian-app\t2\tamd64\tii \nunknown-app\t3\tall\tii \n';;
    -L*) printf '/usr/lib/systemd/system/vendor-app.service\n';;
    *) exit 1;;
esac
""")
        self.write("sbin/apt-cache", """#!/bin/sh
case "$*" in
  *vendor-app*)
    printf 'vendor-app:\n  Installed: 1\n *** 1 800\n        800 https://vendor.invalid/suite stable/main amd64 Packages\n'
    printf 'debian-app:\n  Installed: 2\n *** 2 500\n        500 http://deb.debian.org/debian stable/main amd64 Packages\n'
    printf 'unknown-app:\n  Installed: 3\n *** 3 100\n        100 /var/lib/dpkg/status\n';;
  *)
    printf ' 800 https://vendor.invalid/suite stable/main amd64 Packages\n     release o=Vendor Linux,l=Vendor Linux\n'
    printf ' 500 http://deb.debian.org/debian stable/main amd64 Packages\n     release o=Debian,l=Debian\n';;
esac
""")
        for command in ("dpkg-query", "apt-cache"):
            (self.root / "sbin" / command).chmod(0o700)
        target = self.collect("--full")
        self.verify_schema(target)
        origins = {row["package"]: row["classification"] for row in
                   tsv(target / "software/package-origins.tsv")}
        self.assertEqual(origins, {"vendor-app": "vendor", "debian-app": "base_debian",
                                   "unknown-app": "unknown_or_local"})
        self.assertIn("vendor-app.service", (target / "software/vendor-files.txt").read_text())
        self.assertEqual((target / "software/debconf-templates.tsv").read_text(),
                         "vendor/example\tpassword\n")
        self.assertIn("https://vendor.invalid/suite", (target / "software/apt-sources.txt").read_text())
        for file in target.rglob("*"):
            if file.is_file():
                for secret in (b"testcredential", b"auth-secret", b"secret-default", b"secret-value"):
                    self.assertNotIn(secret, file.read_bytes(), str(file))

    def test_systemd_collection_and_opt_in_boot_environment(self):
        self.write("proc/1/comm", "systemd\n")
        self.write("etc/systemd/system/fixture-failed.service", "[Unit]\nAfter=network.target\n"
                   "[Service]\nExecStart=/usr/bin/fixture --token private-argument\n"
                   "Environment=PASSWORD=private-env\n")
        self.write("sbin/systemctl", """#!/bin/sh
case "$*" in
    --version) printf 'systemd fixture\n';;
    'list-units --type=service --state=failed --no-pager --no-legend --plain')
        printf 'fixture-failed.service loaded failed failed Fixture\n';;
    list-unit-files*) printf 'fixture-failed.service enabled enabled\n';;
    show*) printf 'Id=rauc.service\nActiveState=active\n';;
    *) exit 0;;
esac
""")
        self.write("sbin/journalctl", """#!/bin/sh
case "$*" in
    '-b -u fixture-failed.service -n 50 --no-pager') printf 'bounded fixture output\n';;
    '-b -n 1000 --no-pager') printf 'bounded journal snapshot\n';;
    *) exit 42;;
esac
""")
        self.write("sbin/fw_printenv", "#!/bin/sh\nprintf 'bootcount=2\\n"
                   "BOOT_B_LEFT=3\\npassword=private-boot\\n'\n")
        for command in ("systemctl", "journalctl", "fw_printenv"):
            (self.root / "sbin" / command).chmod(0o700)
        ordinary = self.collect("--full")
        self.assertEqual(manifest(ordinary)["boot/uboot-env.txt"]["status"], "omitted")
        detailed = self.collect("--full", "--logs", "--boot-env")
        _, rows = self.verify_schema(detailed)
        self.assertEqual(rows["services/failed.txt"]["status"], "ok")
        self.assertIn("fixture-failed.service", (detailed / "services/enabled.tsv").read_text())
        self.assertIn("bounded fixture output", (detailed / "logs/failed-services.txt").read_text())
        self.assertIn("ActiveState=active", (detailed / "updates/services.tsv").read_text())
        self.assertEqual((detailed / "boot/attempts.tsv").read_text(), "bootcount\t2\nBOOT_B_LEFT\t3\n")
        for file in detailed.rglob("*"):
            if file.is_file():
                self.assertNotIn(b"private-", file.read_bytes(), str(file))

    def test_empty_failed_service_query(self):
        self.write("proc/1/comm", "systemd\n")
        self.write("sbin/systemctl", "#!/bin/sh\nexit 0\n")
        (self.root / "sbin/systemctl").chmod(0o700)
        target = self.collect("--full")
        self.assertEqual(manifest(target)["services/failed.txt"]["status"], "empty")
        self.assertIn("No failed services were found.", (target / "summary.md").read_text())

    def test_verdin_release_and_partition_reference(self):
        if not VERDIN.is_dir():
            self.skipTest("supplied Verdin inventory unavailable")
        for source, dest in (("os-release", "os-release"), ("debian-version", "debian_version")):
            shutil.copyfile(VERDIN / f"system/{source}.txt", self.root / "etc" / dest)
        for number, line in enumerate(
            (VERDIN / "storage/block-devices.txt").read_text().splitlines()[2:9], 1
        ):
            uuid, partuuid = re.findall(r"[0-9a-f]{8}(?:-[0-9a-f]+){4}", line)
            label = re.search(r"slot-\S+", line)
            dev = f"mmcblk0p{number}"
            base = f"sys/devices/mmcblk0/{dev}"
            for field, value in (("dev", f"179:{number}"), ("ro", "0"), ("size", "64"),
                                 ("start", str(2048 * number)), ("partition", str(number))):
                self.write(f"{base}/{field}", value + "\n")
            (self.root / f"sys/class/block/{dev}").symlink_to(f"../../devices/mmcblk0/{dev}")
            self.write(f"run/udev/data/b179:{number}",
                       f"E:ID_FS_TYPE=ext4\nE:ID_FS_UUID={uuid}\nE:ID_PART_ENTRY_UUID={partuuid}\n"
                       + (f"E:ID_PART_ENTRY_NAME={label[0]}\n" if label else ""))
        self.write("sys/devices/mmcblk0/queue/logical_block_size", "4096\n")
        self.write("sys/devices/mmcblk0/queue/physical_block_size", "4096\n")
        self.write("sys/devices/mmcblk0/dev", "179:0\n")
        self.write("sys/devices/mmcblk0/size", "32768\n")
        self.write("run/udev/data/b179:0", "E:ID_PART_TABLE_TYPE=gpt\n")
        (self.root / "sys/class/block/mmcblk0").symlink_to("../../devices/mmcblk0")
        self.write("etc/rauc/system.conf", "[system]\ncompatible=fixture-verdin\nbootloader=uboot\n"
                   "[slot.rootfs.1]\ntype=ext4\ndevice=/dev/mmcblk0p2\nbootname=B\n"
                   "[slot.appfs.1]\nparent=rootfs.1\n")
        target = self.collect("--full")
        info, rows = self.verify_schema(target)
        self.assertEqual(info["system"]["distribution_id"], "iris")
        self.assertEqual(info["system"]["base_distribution"], "debian")
        self.assertEqual(info["system"]["base_version"], "13.4")
        self.assertEqual(rows["software/dpkg-audit.txt"]["status"], "missing_command")
        duplicates = tsv(target / "storage/uuid-duplicates.tsv")
        self.assertEqual([row["kind"] for row in duplicates], ["filesystem"] * 3)
        root = next(row for row in tsv(target / "storage/layout.tsv") if row["mounts"] == "/")
        self.assertEqual((root["start_bytes"], root["length_bytes"], root["end_exclusive_bytes"],
                          root["logical_sector"]), ("2097152", "32768", "2129920", "4096"))
        self.assertEqual(len((target / "boot/redundancy.tsv").read_text().splitlines()), 3)
        self.assertIn("slot.appfs.1\tparent\trootfs.1",
                      (target / "updates/rauc-config.tsv").read_text())
        slot = next(row for row in tsv(target / "updates/rauc-slots.tsv") if row["slot"] == "rootfs.1")
        self.assertEqual((slot["booted"], slot["activated"], slot["health"]), ("yes", "yes", "good"))


if __name__ == "__main__":
    unittest.main()
