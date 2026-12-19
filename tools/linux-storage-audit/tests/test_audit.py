"""Controlled storage trees in a minimal chroot. No host tree scans."""
import hashlib
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile
import unittest

TOOL = Path(__file__).resolve().parents[1]
SCRIPT = TOOL / "linux-storage-audit.sh"
FIXTURES = TOOL / "tests" / "fixtures"


def run(*args, **kwargs):
    return subprocess.run(
        [str(arg) for arg in args], capture_output=True, text=True, timeout=90, **kwargs
    )


class CliTests(unittest.TestCase):
    def test_syntax_and_argument_contract(self):
        for command in (("dash",), ("bash", "--posix"), ("busybox", "ash")):
            if shutil.which(command[0]):
                with self.subTest(shell=command):
                    run(*command, "-n", SCRIPT, check=True)
                    self.assertEqual(run(*command, SCRIPT, "--version", check=True).stdout.strip(), "0.2.1")
        self.assertIn("--output PATH", run("sh", SCRIPT, "--help", check=True).stdout)
        for args in (("--format", "yaml"), ("--mount",), ("--all-filesystems", "--mount", "/"),
                     ("--wrong",), ("--mount", "/there-is-no-such-fixture-mount")):
            with self.subTest(args=args):
                self.assertNotEqual(run("sh", SCRIPT, *args, "--output", "-").returncode, 0)


class FixtureTests(unittest.TestCase):
    def setUp(self):
        busybox = shutil.which("busybox")
        self.chroot = shutil.which("chroot", path=os.environ["PATH"] + ":/usr/sbin:/sbin")
        if not busybox or not self.chroot or not shutil.which("unshare") or run("unshare", "-Ur", "true").returncode:
            self.skipTest("BusyBox, chroot or user namespaces unavailable")
        temporary = tempfile.TemporaryDirectory(prefix="storage-audit-fixture-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        for directory in ("bin", "etc", "dev", "proc/self", "alias", "persist", "net", "run",
                          "image", "mount space", "results"):
            (self.root / directory).mkdir(parents=True)
        self.write("dev/null", "")
        self.copy_binary(busybox, "busybox")
        for applet in ("ash", "awk", "cat", "chmod", "date", "df", "du", "find", "id", "mkdir",
                       "readlink", "sed", "sh", "stat", "timeout", "tr", "uname"):
            (self.root / "bin" / applet).symlink_to("busybox")
        shutil.copyfile(SCRIPT, self.root / "audit.sh")
        shutil.copyfile(FIXTURES / "mountinfo", self.root / "proc/self/mountinfo")
        self.write("etc/os-release", 'ID=fixture\nPRETTY_NAME="Fixture OS"\n')

    def copy_binary(self, executable, name):
        destination = self.root / "bin" / name
        if destination.is_symlink():
            destination.unlink()
        shutil.copyfile(executable, destination)
        destination.chmod(0o755)
        libraries = run("ldd", executable)
        for path in re.findall(r"(?:=>\s+|^\s*)(/\S+)", libraries.stdout, re.M):
            target = self.root / path.lstrip("/")
            target.parent.mkdir(parents=True, exist_ok=True)
            if not target.exists():
                shutil.copy(path, target)

    def write(self, name, content):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, str):
            path.write_text(content)
        else:
            path.write_bytes(content)
        return path

    def command(self, name, content):
        target = self.root / "bin" / name
        if target.is_symlink():
            target.unlink()
        self.write(f"bin/{name}", "#!/bin/sh\n" + content).chmod(0o755)

    def native_tools(self):
        for source, target in (("du", "du"), ("find", "find"), ("gawk", "awk")):
            binary = shutil.which(source)
            if not binary:
                self.skipTest(f"{source} unavailable")
            self.copy_binary(binary, target)

    def invoke(self, *args, shell="sh"):
        return run("unshare", "-Ur", self.chroot, self.root, "/bin/busybox", "env",
                   "PATH=/bin", "LC_ALL=C", "TMPDIR=/missing/unwritable-directory", f"/bin/{shell}", "/audit.sh",
                   *args)

    def report(self, *args, shell="sh"):
        result = self.invoke("--format", "json", "--output", "-", *args, shell=shell)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        data = json.loads(result.stdout)
        self.assertEqual(data["schema_version"], 2)
        self.assertEqual(data["script_version"], "0.2.1")
        self.assertRegex(data["finished_utc"], r"^\d{8}T\d{6}Z$")
        return data

    def test_debian_mount_boundaries_hardlinks_and_odd_names(self):
        self.write("etc/os-release", 'ID=debian\nVERSION_ID=13\nPRETTY_NAME="Debian Fixture"\n')
        cache = self.write("var/cache/apt/archives/ordinary.deb", b"x" * 8192)
        shared = self.write("var/cache/apt/archives/hardlinked.deb", b"y" * 8192)
        os.link(shared, shared.with_name("second-hardlink.deb"))
        (self.root / "var/tmp").mkdir(parents=True)
        os.link(shared, self.root / "var/tmp/archive-link")
        self.write("var/lib/apt/lists/packages", "index")
        eligible_index = self.write("var/lib/apt/lists/fixture_dists_trixie_binary-amd64_Packages.lz4", b"p" * 8192)
        self.write("var/lib/apt/lists/fixture_dists_trixie_InRelease", b"r" * 8192)
        self.write("var/log/journal/machine/system@fixture.journal", b"a" * 4096)
        self.write("var/log/journal/machine/system.journal", b"b" * 4096)
        self.write("var/log/syslog.1", b"c" * 4096)
        unusual = self.write("many/odd\tline\nfile%.bin", b"d" * (1024 * 1024))
        for location in ("alias", "net", "proc", "persist"):
            self.write(f"{location}/should-not-see.backup", b"x" * (1024 * 1024))
        self.write("boot/initrd.img-fixture", b"x" * 4096)
        self.write("boot/vmlinuz-6.1.0-amd64", b"x" * 4096)
        self.write("usr/lib/modules/6.1.0-amd64/sample.ko", b"y" * 8192)
        self.command("uname", 'case "$1" in -r) printf "fixture\\n";; -n) printf "private-host\\n";; esac\n')
        self.command("dpkg-query", """[ "$1" = -W ] || exit 90
printf '%s\\n' 'ii \\tlinux-image-fixture\\t1.0\\t128' 'ii \\tfixture-app\\t1.2\\t1024' \\
 'ii \\tlinux-image-amd64\\t6.1\\t8' 'ii \\tlinux-image-6.1.0-amd64\\t6.1\\t64' | busybox awk '{gsub(/\\\\t/,"\\t"); print}'
""")
        self.command("apt-get", """[ "$1" = --simulate ] && [ "$2" = --no-download ] || exit 91
for arg do last=$arg; done
[ "$last" = autoremove ] || exit 92
printf '%s\\n' 'Remv fixture-app [1.2]' 'Remv linux-image-fixture [1.0]'
""")
        before = {path.relative_to(self.root): (path.stat().st_mode, path.stat().st_ino,
                  hashlib.sha256(path.read_bytes()).digest()) for path in
                  (cache, shared, unusual, self.root / "var/log/syslog.1")}
        report = self.report("--mount", "/", "--quick")
        self.assertEqual(report["system"]["distribution_id"], "debian")
        self.assertEqual({r["mount"] for r in report["filesystems"]}, {"/"})
        root = report["filesystems"][0]
        self.assertGreater(root["capacity_bytes"], 0)
        self.assertIsNotNone(root["inodes_used"])
        self.assertEqual(report["scanner"], "stat")
        self.assertEqual(report["accounting_backend"], "find_fallback")
        self.assertEqual(report["du_capability"], "insufficient_options")
        candidates = {c["category"]: c for c in report["cleanup_candidates"]}
        self.assertEqual(candidates["apt_archives"]["classified_observed_bytes"],
                         (cache.stat().st_blocks + shared.stat().st_blocks) * 512)
        self.assertEqual(candidates["apt_archives"]["estimated_recoverable_bytes"], cache.stat().st_blocks * 512)
        self.assertEqual(candidates["apt_archives"]["identification_confidence"], "HIGH")
        self.assertEqual(candidates["apt_archives"]["size_confidence"], "HIGH")
        self.assertEqual(candidates["apt_lists"]["risk"], "REVIEW")
        self.assertEqual(candidates["apt_lists"]["estimated_recoverable_bytes"], eligible_index.stat().st_blocks * 512)
        self.assertEqual(candidates["journal_archive"]["allocated_bytes"], 4096)
        self.assertEqual(candidates["running_kernel"]["risk"], "HIGH")
        self.assertEqual(candidates["apt_autoremove"]["estimated_recoverable_bytes"], None)
        self.assertEqual(report["installed_kernel_packages"][0]["assessment"], "running_match")
        packages = {r["name"]: r for r in report["installed_kernel_packages"]}
        self.assertEqual(packages["linux-image-amd64"]["package_kind"], "metapackage")
        self.assertIsNone(packages["linux-image-amd64"]["kernel_release"])
        groups = {r["release"]: r for r in report["kernel_groups"]}
        self.assertEqual(groups["fixture"]["assessment"], "running_protected")
        self.assertEqual(groups["6.1.0-amd64"]["assessment"], "potential_fallback")
        self.assertEqual(groups["6.1.0-amd64"]["filesystem_allocations"][0]["allocated_bytes"], 12288)
        self.assertIn("running_match", {r["assessment"] for r in report["apt_simulated_removals"]})
        self.assertTrue(any("odd%09line%0Afile%25.bin" in r["path"] for r in report["largest_consumers"]))
        self.assertFalse(any("should-not-see" in r["path"] for r in report["largest_consumers"]))
        self.assertTrue(all(r["mount_id"] == root["id"] for r in report["scans"]))
        after = {rel: (p.stat().st_mode, p.stat().st_ino, hashlib.sha256(p.read_bytes()).digest())
                 for rel in before for p in (self.root / rel,)}
        self.assertEqual(before, after)
        self.assertEqual(list((self.root / "results").iterdir()), [])

    def test_accounting_beyond_file_limit_rolls_up_nested_scopes(self):
        apt = self.root / "var/cache/apt/archives"
        apt.mkdir(parents=True)
        limited = (self.root / "audit.sh").read_text().replace("FILE_LIMIT=12000", "FILE_LIMIT=128")
        self.write("audit.sh", limited)
        busy = self.root / "var/cache/busy"
        busy.mkdir()
        # Cross both bounded file discovery and the independent APT evidence pass.
        for i in range(1024):
            (apt / f"a-{i:06}.deb").touch()
            (busy / f"b-{i:06}").touch()
        payload = self.write("var/cache/apt/archives/late.deb", b"x" * 8192)
        sparse = apt / "sparse.deb"
        with sparse.open("wb") as stream:
            stream.seek(8 * 1024 * 1024)
            stream.write(b"x")
        link = apt / "late-alias.deb"
        os.link(payload, link)
        self.native_tools()
        report = self.report("--mount", "/", "--quick")
        self.assertEqual(report["accounting_backend"], "native_du")
        self.assertEqual(report["filesystems"][0]["walk_coverage"], "targeted")
        scan = next(r for r in report["scans"] if r["path"] == "/var/cache/apt/archives")
        self.assertEqual(scan["status"], "complete")
        self.assertGreater(scan["entries"], 1024)
        bounded = next(r for r in report["scans"] if r["path"] == "/var/cache")
        self.assertEqual(bounded["status"], "entry_limit")
        self.assertEqual(bounded["entries"], 128)
        self.assertIsNone(bounded["exclusive_allocated_bytes"])
        self.assertTrue(bounded["file_discovery_limited"])
        row = next(r for r in report["cleanup_candidates"] if r["category"] == "apt_archives")
        self.assertEqual(row["classified_observed_bytes"], (payload.stat().st_blocks + sparse.stat().st_blocks) * 512)
        self.assertEqual(row["estimated_recoverable_bytes"], sparse.stat().st_blocks * 512)
        directories = {r["path"]: r for r in report["largest_consumers"] if r["kind"] == "directory"}
        measured = int(run("du", "-s", "-B1", apt, check=True).stdout.split()[0])
        self.assertEqual(directories["/var/cache/apt/archives"]["allocated_bytes"], measured)
        self.assertEqual(row["allocated_bytes"], measured)
        self.assertEqual(directories["/var/cache/apt/archives"]["measurement_status"], "complete_visible")
        cache = directories["/var/cache"]
        self.assertEqual(cache["exclusive_attributed_bytes"], cache["allocated_bytes"] - measured)
        self.assertIsNone(report["filesystems"][0]["unaccounted_bytes"])

    def test_partial_accounting_never_claims_recovery(self):
        self.write("var/cache/apt/archives/fixture.deb", b"x" * 8192)
        self.command("find", """case "$1" in
    /var/cache/apt/archives)
        /bin/busybox find "$@"
        printf 'find: archive subtree: Permission denied\n' >&2
        exit 1;;
    *) exec /bin/busybox find "$@";;
esac
""")
        report = self.report("--mount", "/", "--deep")
        row = next(r for r in report["cleanup_candidates"] if r["category"] == "apt_archives")
        self.assertEqual(row["measurement_status"], "partial")
        self.assertEqual(row["size_confidence"], "LOW")
        self.assertIsNone(row["estimated_recoverable_bytes"])
        self.assertIsNone(report["filesystems"][0]["unaccounted_bytes"])

    def test_native_apt_eligibility_failure_keeps_directory_measurement_complete(self):
        self.native_tools()
        apt = self.write("var/cache/apt/archives/package.deb", b"package" * 2048).parent
        (self.root / "bin/find").rename(self.root / "bin/find-real")
        self.command("find", """case "$1" in
    /var/cache/apt/archives)
        /bin/find-real "$@"
        printf 'find: archive subtree: Permission denied\n' >&2
        exit 1;;
    *) exec /bin/find-real "$@";;
esac
""")
        report = self.report("--mount", "/", "--deep")
        row = next(r for r in report["cleanup_candidates"] if r["category"] == "apt_archives")
        measured = int(run("du", "-s", "-B1", apt, check=True).stdout.split()[0])
        self.assertEqual(row["allocated_bytes"], measured)
        self.assertEqual(row["measurement_status"], "measured")
        self.assertEqual(row["classified_measurement_status"], "partial")
        self.assertIsNone(row["estimated_recoverable_bytes"])

    def test_native_deep_matches_du_across_builds_and_mount_boundaries(self):
        self.native_tools()
        limited = (self.root / "audit.sh").read_text().replace("hardlink_count>=150000", "hardlink_count>=2")
        self.write("audit.sh", limited)
        with (self.root / "proc/self/mountinfo").open("a") as out:
            out.write("20 12 8:2 /projects /persist/masked[1] rw - ext4 /dev/fixture-data rw\n")
            out.write("21 12 0:80 / /persist/overlay/merged rw - overlay overlay rw,upperdir=/persist/upper\n")
        for path in ("masked[1]/blob", "overlay/merged/blob", ".ssh/private"):
            self.write(f"persist/{path}", b"hidden" * 100000)
        self.write("persist/unrelated/data", b"unrelated" * 100000)
        for name in ("old", "active"):
            self.write(f"persist/projects/{name}/conf/local.conf",
                       'DL_DIR = "/persist/shared/downloads"\nSSTATE_DIR = "/persist/shared/sstate"\n')
        self.write("persist/projects/active/bitbake.lock", "")
        inode = self.write("persist/projects/old/tmp/work/task/data", b"x" * 65536)
        os.link(inode, inode.with_name("same-tree"))
        active_work = self.root / "persist/projects/active/tmp/work"
        active_work.mkdir(parents=True)
        os.link(inode, active_work / "other-tree")
        for i in range(5):
            small = self.write(f"persist/projects/old/tmp/work/task/small-{i}", b"x" * 8192)
            os.link(small, active_work / small.name)
        sparse = self.write("persist/projects/old/tmp/work/sparse.bin", b"")
        with sparse.open("wb") as stream:
            stream.seek(24 * 1024 * 1024)
            stream.write(b"x")
        self.write("persist/projects/old/tmp/deploy/firmware.raucb", b"safe" * 512)
        self.write("persist/shared/downloads/source.tar", b"source" * 2048)
        self.write("persist/shared/sstate/task", b"cache" * 2048)
        self.write("persist/upper/file", b"upper" * 2048)
        result = self.report("--mount", "/persist", "--deep", "--project-dir", "/persist/projects")
        self.assertEqual(result["accounting_backend"], "native_du")
        self.assertEqual([x["path"] for x in result["accounting_operands"]], ["/persist"])
        self.assertEqual(result["filesystems"][0]["accounting_status"], "ok")
        expected = run("unshare", "-Ur", self.chroot, self.root, "/bin/du", "-x", "-B1", "-d", "6",
                       "--exclude=/persist/masked\\[1\\]", "--exclude=/persist/overlay/merged",
                       "--exclude=.ssh", "--", "/persist", check=True)
        totals = {path: int(size) for size, path in (line.split("\t", 1) for line in expected.stdout.splitlines())}
        self.assertEqual(result["filesystems"][0]["observed_allocated_bytes"], totals["/persist"])
        builds = {row["path"]: row for row in result["build_environments"]}
        candidates = {(row["category"], row["resource"]): row for row in result["cleanup_candidates"]}
        for name in ("old", "active"):
            path = f"/persist/projects/{name}"
            build = builds[path]
            row = candidates["build_environment", path]
            self.assertEqual(row["allocated_bytes"], totals[path])
            self.assertEqual(build["allocated_bytes"], totals[path])
            self.assertEqual(build["exclusive_attributed_bytes"], totals[path] - totals[path + "/tmp"])
            self.assertIsNone(row["estimated_recoverable_bytes"])
        self.assertEqual(builds["/persist/projects/old"]["conditional_review_ceiling_bytes"],
                         totals["/persist/projects/old"] - totals["/persist/projects/old/tmp/deploy"])
        self.assertIsNone(builds["/persist/projects/active"]["conditional_review_ceiling_bytes"])
        self.assertIn("external hard links", builds["/persist/projects/old"]["review_conditions"])
        for kind in ("DL_DIR", "SSTATE_DIR"):
            locations = [row for row in result["build_locations"] if row["kind"] == kind]
            self.assertEqual(len(locations), 1)
            self.assertEqual(set(locations[0]["associated_builds"]), set(builds))
        top = {r["path"] for r in result["largest_consumers"] if r["top_level"]}
        self.assertIn("/persist/unrelated", top)
        self.assertNotIn("/persist/masked[1]", top)
        files = {r["path"]: r for r in result["largest_consumers"] if r["kind"] == "file"}
        self.assertFalse(any("masked[1]" in path or "/merged/" in path or "/.ssh/" in path for path in files))
        measured = files["/persist/projects/old/tmp/work/sparse.bin"]
        self.assertEqual(measured["allocated_bytes"], sparse.stat().st_blocks * 512)
        self.assertEqual(measured["apparent_bytes"], sparse.stat().st_size)
        self.assertLessEqual(sum(r["allocated_bytes"] == inode.stat().st_size for r in files.values()), 1)

    def test_native_failure_timeout_and_incomplete_totals(self):
        self.native_tools()
        native_du = self.root / "bin/du"
        native_du.rename(self.root / "bin/du-real")
        payload = self.write("persist/ordinary/data", b"data" * 8192)
        for exit_code, diagnostic, status in (
            (1, "Permission denied", "insufficient_permissions"),
            (2, "read error", "command_failure"),
            (124, "", "timeout"),
            (137, "", "killed"),
            (143, "", "interrupted"),
            (0, "", "missing_totals"),
        ):
            with self.subTest(status=status):
                self.command("du", f'''
for arg do last=$arg; done
if [ "$last" != /persist ]; then exec /bin/du-real "$@"; fi
printf '{payload.stat().st_blocks * 512}\\t/persist/ordinary\\000'
if [ -n '{diagnostic}' ]; then printf '%s\\n' '{diagnostic}' >&2; fi
exit {exit_code}
''')
                result = self.report("--deep", "--mount", "/persist")
                mount = result["filesystems"][0]
                self.assertEqual(mount["accounting_status"], status)
                self.assertEqual(mount["accounting_exit_code"], exit_code)
                self.assertIsNone(mount["unaccounted_bytes"])
                self.assertEqual(result["largest_consumers"][0]["measurement_status"], "partial")

    def test_consolidated_log_and_cache_findings(self):
        self.native_tools()
        for i in range(32):
            self.write(f"var/log/test.{i}.gz", b"log" * 1400)
            self.write(f"var/cache/app/data.{i}", b"cache" * 1000)
        self.write("var/log/test.log", b"live" * 3000)
        result = self.report("--deep", "--mount", "/")
        for category, directory in (("rotated_logs", "var/log"), ("application_cache", "var/cache/app")):
            rows = [r for r in result["cleanup_candidates"] if r["category"] == category]
            self.assertEqual([r["resource"] for r in rows], ["/" + directory])
            self.assertEqual(rows[0]["allocation_scope"], "inclusive_directory")
            expected = run("du", "-B1", "-s", self.root / directory, check=True).stdout.split()[0]
            self.assertEqual(rows[0]["allocated_bytes"], int(expected))
        log = next(r for r in result["cleanup_candidates"] if r["category"] == "rotated_logs")
        self.assertLess(log["classified_observed_bytes"], log["allocated_bytes"])

    def test_yocto_overlay_external_cache_and_nested_build_ownership(self):
        mountinfo = self.root / "proc/self/mountinfo"
        mountinfo.write_text(mountinfo.read_text().replace(
            "10 1 8:1 / / rw,relatime - ext4 /dev/fixture-root rw",
            "10 1 0:50 / / rw - overlay overlay rw,lowerdir=/lower,upperdir=/persist/upper,workdir=/persist/workdir",
        ))
        self.write("etc/os-release", 'ID=vendor\nCPE_NAME="cpe:/o:openembedded:sample:1"\n')
        self.write("etc/rauc/system.conf", "[slot.rootfs.0]\ndevice=/dev/mmcblk0p2\n[slot.rootfs.1]\ndevice=/dev/mmcblk0p3\n")
        self.write("workspace/build dir/conf/local.conf",
                   'TMPDIR = "${TOPDIR}/custom-temp"\nDL_DIR = "/persist/shared downloads"\n'
                   'SSTATE_DIR = "/persist/sstate"\nDEPLOY_DIR = "${TMPDIR}/deploy"\n'
                   'BUILDHISTORY_DIR = "/persist/history"\n'
                   'DEPLOY_DIR_IMAGE = "${UNKNOWN}/images"\n'
                   'include code-never-executed.conf\n')
        self.write("workspace/build dir/conf/code-never-executed.conf", 'SSTATE_DIR = "/net/unrelated"\n')
        self.write("workspace/validation-run/conf/local.conf",
                   'TMPDIR = "${TOPDIR}/tmp"\nDL_DIR = "/persist/shared downloads"\n'
                   'SSTATE_DIR = "/persist/sstate"\n')
        self.write("workspace/validation-run/tmp/work/task/data", b"a" * 8192)
        self.write("workspace/build dir/bitbake.lock", "")
        self.write("workspace/build dir/custom-temp/work/task/temp/log.do_compile", b"w" * 4096)
        self.write("workspace/build dir/custom-temp/deploy/card.raucb", b"d" * 8192)
        self.write("workspace/build dir/custom-temp/sysroots-components/component/file", b"s" * 4096)
        self.write("persist/shared downloads/download.tar", b"l" * 8192)
        self.write("persist/sstate/cache", b"c" * 8192)
        self.write("persist/upper/writable", b"u" * 4096)
        self.write("persist/history/record", b"h" * 4096)
        self.write("var/lib/docker/volumes/database/_data/store", b"v" * 8192)
        self.write("var/lib/docker/overlay2/image-layer/file", b"i" * 4096)
        self.write("var/lib/docker/buildkit/cache", b"b" * 4096)
        report = self.report("--project-dir", "/workspace", "--build-dir", "/workspace/build dir")
        self.assertTrue(report["build_host"])
        self.assertEqual(report["system"]["build_system"], "openembedded")
        mounts = {r["mount"]: r for r in report["filesystems"]}
        self.assertEqual(mounts["/"]["overlay_upper"], "/persist/upper")
        self.assertEqual(mounts["/"]["overlay_upper_mount_id"], mounts["/persist"]["id"])
        self.assertEqual(mounts["/run"]["view"], "capacity_only")
        self.assertNotIn("/net", mounts)
        self.assertEqual(len(report["protected_partition_evidence"]), 2)
        locations = {(r["kind"], r["path"]): r["status"] for r in report["build_locations"]}
        self.assertEqual(locations["DL_DIR", "/persist/shared downloads"], "declared_path")
        self.assertEqual(locations["DEPLOY_DIR", "/workspace/build dir/custom-temp/deploy"], "declared_path")
        self.assertEqual(locations["DEPLOY_DIR_IMAGE", "-"], "unresolved")
        self.assertNotIn(("SSTATE_DIR", "/net/unrelated"), locations)
        matches = [r for r in report["cleanup_candidates"] if r["category"] == "build_downloads"]
        self.assertEqual(len(matches), 1)
        self.assertEqual(matches[0]["classified_observed_bytes"], 8192)
        self.assertIsNone(matches[0]["estimated_recoverable_bytes"])
        self.assertTrue(any(r["category"] == "firmware" and r["risk"] == "HIGH" for r in report["cleanup_candidates"]))
        container = {r["category"]: r for r in report["cleanup_candidates"] if r["category"].startswith("container_")}
        self.assertIn("container_layers", container)
        self.assertIn("container_build_cache", container)
        self.assertEqual(container["container_volumes"]["risk"], "HIGH")
        self.assertIsNone(container["container_volumes"]["estimated_recoverable_bytes"])
        scopes = [r["path"] for r in report["scans"]]
        self.assertEqual(scopes.count("/workspace/build dir/custom-temp/deploy"), 1)
        builds = {r["path"]: r for r in report["build_environments"]}
        self.assertEqual(set(builds), {"/workspace/build dir", "/workspace/validation-run"})
        self.assertEqual(builds["/workspace/build dir"]["lock_file"], "present")
        self.assertGreater(builds["/workspace/build dir"]["allocated_bytes"], 8192)
        self.assertEqual(builds["/workspace/validation-run"]["measurement_status"], "complete_visible")
        shared_paths = [r for r in report["build_locations"] if r["path"] == "/persist/shared downloads"]
        self.assertEqual(len(shared_paths), 1)
        self.assertEqual(set(shared_paths[0]["associated_builds"]), set(builds))
        self.assertEqual(scopes.count("/persist/shared downloads"), 1)

    def test_deep_scans_beyond_quick_depth_with_gnu_tools_and_bash(self):
        for source, target in (("bash", "bash"), ("find", "find"), ("gawk", "awk")):
            binary = shutil.which(source)
            if not binary:
                self.skipTest(f"{source} unavailable")
            self.copy_binary(binary, target)
        self.write("many/a/b/c/d/e/f/g/h/deep-file.bin", b"z" * (2 * 1024 * 1024))
        quick = self.report("--mount", "/", shell="bash")
        deep = self.report("--deep", "--mount", "/", shell="bash")
        self.assertEqual(deep["scanner"], "gnu")
        self.assertFalse(any(r["path"].endswith("deep-file.bin") for r in quick["largest_consumers"]))
        self.assertTrue(any(r["path"].endswith("deep-file.bin") for r in deep["largest_consumers"]))
        self.assertTrue(any(r["status"] == "depth_limited" for r in quick["scans"]))
        self.assertEqual(deep["mode"], "deep")
        self.assertEqual(deep["filesystems"][0]["walk_coverage"], "complete_visible")
        self.assertIsInstance(deep["filesystems"][0]["unaccounted_bytes"], int)
        spaced = self.report("--mount", "/mount space")
        self.assertEqual(spaced["filesystems"][0]["mount"], "/mount space")
        everything = self.report("--all-filesystems")
        self.assertEqual({r["mount"]: r["view"] for r in everything["filesystems"]}["/run"], "selected")

    def test_deleted_open_allocation_is_unique_and_not_a_cleanup_estimate(self):
        for number in (3, 4):
            path = self.root / f"proc/42/fd/{number}"
            path.parent.mkdir(parents=True, exist_ok=True)
            path.symlink_to("/old-file (deleted)")
        device = self.root.stat().st_dev
        self.command("stat", f"""case "$*" in
    *'/proc/42/fd/'*) printf '%s\\n' '{device} 19999 0 16 512 8192 81a4';;
    *) exec /bin/busybox stat "$@";;
esac
""")
        data = self.report("--mount", "/")
        self.assertEqual(len(data["deleted_open_files"]), 1)
        self.assertEqual(data["deleted_open_files"][0]["allocated_bytes"], 8192)
        candidates = [r for r in data["cleanup_candidates"] if r["category"] == "deleted_open"]
        self.assertEqual(len(candidates), 1)
        self.assertEqual(candidates[0]["risk"], "HIGH")
        self.assertIsNone(candidates[0]["estimated_recoverable_bytes"])

    def test_missing_commands_and_failed_capacity_remain_visible(self):
        (self.root / "bin" / "find").unlink()
        (self.root / "bin" / "stat").unlink()
        self.command("df", """case "$*" in
    *'/persist') printf 'df: /persist: Permission denied\\n' >&2; exit 1;;
    *'-iP'*) printf '%s\\n' 'Filesystem Inodes IUsed IFree IUse% Mounted on' '/dev/root 500 450 50 90% /';;
    *) printf '%s\\n' 'Filesystem 1024-blocks Used Available Capacity Mounted on' '/dev/root 1024 512 480 52% /';;
esac
""")
        data = self.report("--mount", "/", "--mount", "/persist")
        probes = {r["name"]: r["status"] for r in data["probes"]}
        self.assertEqual(probes["file_traversal"], "missing_capability")
        self.assertEqual(probes["deleted_open"], "missing_command")
        by_mount = {r["mount"]: r for r in data["filesystems"]}
        self.assertEqual(by_mount["/"]["capacity_bytes"], 1024 * 1024)
        self.assertEqual(by_mount["/"]["inode_used_percent"], 90)
        self.assertIsNone(by_mount["/persist"]["capacity_bytes"])
        self.assertEqual(probes["capacity:12"], "insufficient_permissions")

    def test_docker_manager_and_merged_overlay_backing(self):
        table = self.root / "proc/self/mountinfo"
        with table.open("a") as out:
            out.write("20 12 0:80 / /persist/docker/overlay2/layer/merged rw - overlay overlay rw,upperdir=/persist/docker/overlay2/layer/diff,workdir=/persist/docker/work\n")
        self.write("persist/docker/overlay2/layer/merged/not-counted", b"hidden" * 1024)
        self.write("persist/docker/overlay2/layer/diff/core.44", b"core" * 2048)
        log = self.write("persist/docker/containers/demo/demo-json.log", b"\0")
        with log.open("r+b") as stream:
            stream.truncate(80 * 1024 * 1024)
        # A regular fixture marker stands in for socket availability. The
        # copied script still exercises daemon visibility and local CLI args.
        script = (self.root / "audit.sh").read_text()
        self.assertIn('manager_socket() { [ -S "$1" ]; }', script)
        self.write("audit.sh", script.replace('manager_socket() { [ -S "$1" ]; }',
                                             'manager_socket() { [ -f "$1" ]; }'))
        self.write("run/docker.sock", "")
        self.write("proc/44/comm", "dockerd\n")
        self.write("run/containerd/containerd.sock", "")
        self.write("proc/45/comm", "containerd\n")
        self.write("etc/containerd/config.toml", 'root = "/persist/containerd"\n')
        (self.root / "persist/containerd").mkdir()
        self.command("ctr", """[ "$1" = --address ] && [ "$2" = /run/containerd/containerd.sock ] || exit 91
shift 2
if [ "$1:$2" = namespaces:list ]; then printf 'default\\n'; exit 0; fi
[ "$1:$2" = --namespace:default ] || exit 92
shift 2
case "$1:$2" in
    containers:list) printf 'active\\nstopped\\n';;
    tasks:list) printf 'TASK PID STATUS\\nactive 55 RUNNING\\n';;
    images:list) printf 'example:test\\n';;
    *) exit 93;;
esac
""")
        self.command("docker", '''[ "$1" = --config ] && [ "$2" = /proc/self/fdinfo ] && [ "$3" = --host ] &&
    [ "$4" = unix:///run/docker.sock ] || exit 91
shift 4
case "$1:$2" in
    info:--format) printf '/persist/docker\n';;
    system:df)
        if [ "$3" = --help ]; then printf '%s\n' '      --format string'; exit 0; fi
        if [ "$3" = --format ]; then printf 'fixture formatter unavailable\n' >&2; exit 1; fi
        printf 'TYPE TOTAL ACTIVE SIZE RECLAIMABLE\nImages 2 1 1.2GB 800MB (66%%)\nBuild Cache 1 0 50MB 50MB (100%%)\n'
        printf 'fixture warning\n' >&2;;
    image:ls) printf 'example:test\taabb\t900MB\n';;
    volume:ls) printf 'persistent_data\n';;
    container:ls) printf 'ab12ab12\n';;
    container:inspect)
        printf '/demo\texample:test\texited\t"/persist/docker/containers/demo/demo-json.log"\t"/persist/docker/overlay2/layer/diff"\tjson-file\t10m\t4\n';;
    *) exit 92;;
esac
''')
        data = self.report("--mount", "/persist")
        storage = data["container_storage"]
        self.assertEqual(storage["docker_space"][0]["manager_reported_reclaimable_bytes"], 800000000)
        status = {p["name"]: p["status"] for p in data["probes"]}
        self.assertEqual(status["docker_space_format"], "command_failure")
        self.assertEqual(status["docker_space"], "warning")
        self.assertTrue(all(r["estimated_bytes"] is None for r in data["estimated_recovery_by_filesystem_and_risk"]))
        summary = self.invoke("--mount", "/persist", "--output", "-").stdout.split("3. Ranked cleanup")[0]
        self.assertIn("800MB (66%) reclaimable", summary)
        unrelated = self.report("--mount", "/mount space")
        self.assertFalse(any(p["name"].startswith(("docker", "containerd")) for p in unrelated["probes"]))
        self.assertEqual(storage["containers"][0]["log_rotation_max_size"], "10m")
        self.assertEqual(storage["containers"][0]["state"], "exited")
        self.assertEqual(storage["volumes"], ["persistent_data"])
        containerd = {r["name"]: r["task_state"] for r in storage["containerd_objects"] if r["kind"] == "container"}
        self.assertEqual(containerd, {"active": "running", "stopped": "no_task_observed"})
        self.assertTrue(any(row["category"] == "container_core" and row["container"] == "demo"
                            for row in data["cleanup_candidates"]))
        self.assertTrue(any(row["category"] == "container_log" for row in data["cleanup_candidates"]))
        self.assertEqual(storage["merged_views_by_backing_filesystem"], [
            {"backing_mount_id": "12", "excluded_views": 1}
        ])
        self.assertFalse(any("not-counted" in row["path"] for row in data["largest_consumers"]))
        (self.root / "proc/44/comm").unlink()
        fallback = self.report("--mount", "/persist")
        self.assertIn("daemon_not_visible", {p["status"] for p in fallback["probes"]})
        self.assertEqual(fallback["container_storage"]["docker_space"], [])

    def test_ext_reserve_and_focused_package_filter(self):
        self.write("etc/os-release", 'ID=debian\nPRETTY_NAME="Fixture Debian"\n')
        archive = self.write("persist/package archives/fixture.deb", b"x" * 8192)
        self.command("apt-config", """[ "$1" = shell ] || exit 99
printf "ARCHIVES='/persist/package archives/'\\nLISTS='/var/lib/apt/lists/'\\n"
""")
        self.command("stat", """if [ "$*" = '-L -c %t:%T %F /dev/fixture-data' ]; then
    printf '8:2 block special file\n'
else
    exec /bin/busybox stat "$@"
fi
""")
        self.command("tune2fs", """[ "$*" = '-l /dev/fixture-data' ] || exit 99
printf 'Block count: 10000\nReserved block count: 500\nBlock size: 4096\n'
""")
        data = self.report("--mount", "/persist")
        self.assertEqual(data["filesystems"][0]["ext_configured_reserve_bytes"], 500 * 4096)
        self.assertFalse(any(p["name"] in ("apt_simulation", "installed_packages") for p in data["probes"]))
        row = next(r for r in data["cleanup_candidates"] if r["category"] == "apt_archives")
        self.assertEqual(row["resource"], "/persist/package archives")
        self.assertEqual(row["estimated_recoverable_bytes"], archive.stat().st_blocks * 512)

    def test_mawk_and_concurrent_default_reports(self):
        mawk = shutil.which("mawk")
        if not mawk:
            self.skipTest("Mawk unavailable")
        self.copy_binary(mawk, "awk")
        self.command("date", 'case "$*" in "-u +%Y%m%dT%H%M%SZ") printf "20261218T161231Z\\n";; *) exec /bin/busybox date "$@";; esac\n')
        self.command("uname", 'case "$1" in -n) printf "host.example\\n";; -r) printf "fixture\\n";; esac\n')
        with ThreadPoolExecutor(max_workers=2) as pool:
            runs = list(pool.map(lambda _: self.invoke("--mount", "/", "--format", "json"), range(2)))
        for result in runs:
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, "")
        reports = list((self.root / "results").glob("storage-audit-20261218T161231Z.host.example*.json"))
        self.assertEqual(len(reports), 2)
        for report in reports:
            self.assertEqual(json.loads(report.read_text())["scanner"], "stat")

    def test_redaction_private_output_and_no_overwrite(self):
        self.command("uname", 'case "$1" in -n) printf "private-host\\n";; -r) printf "fixture\\n";; esac\n')
        self.write("home/private-user/.cache/private-archive.zip", b"secret-looking file")
        self.write("var/tmp/sensitive-stem", b"x" * 8192)
        result = self.invoke("--redact", "--mount", "/", "--format", "json", "--output", "/results/report.json")
        self.assertEqual(result.returncode, 0, result.stderr)
        report = self.root / "results/report.json"
        contents = report.read_text()
        data = json.loads(contents)
        self.assertEqual(data["system"]["hostname"], "anonymous")
        self.assertIsNone(data["system"]["uid"])
        self.assertNotIn("private-host", contents)
        self.assertNotIn("private-user", contents)
        self.assertNotIn("sensitive-stem", contents)
        self.assertEqual(stat.S_IMODE(report.stat().st_mode), 0o600)
        refusal = self.invoke("--output", "/results/report.json")
        self.assertNotEqual(refusal.returncode, 0)
        self.assertEqual(report.read_text(), contents)
        text = self.invoke("--mount", "/", "--output", "-")
        self.assertEqual(text.returncode, 0, text.stderr)
        self.assertIn("Largest directory consumers", text.stdout)


if __name__ == "__main__":
    unittest.main()
