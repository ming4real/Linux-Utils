"""Replay selected private archive evidence without extracting entire archives."""
import csv
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import unittest

from test_inventory import LEGACY_REFERENCES, REPO, SCRIPT

REFERENCES = Path(os.environ.get("INVENTORY_REFERENCE_DIR", REPO / "results"))
COMPARISON_MEMBERS = (
    "inventory.json", "manifest.tsv", "summary.tsv", "storage/mounts.txt",
    "storage/mount-layout.tsv", "storage/layout.tsv", "storage/filesystem-capacity.tsv",
    "software/dpkg.txt", "storage/lvm-pvs.tsv", "storage/lvm-vgs.tsv", "storage/lvm-lvs.tsv",
    "storage/lvm-pvs.tsv.stderr", "storage/lvm-vgs.tsv.stderr", "storage/lvm-lvs.tsv.stderr",
)

def read_tsv(file):
    with file.open() as stream:
        return list(csv.DictReader(stream, delimiter="\t"))


def evidence(directory, archive, members):
    """Write only explicitly named evidence into a temporary directory."""
    if not archive.is_file():
        return False

    def write(name, data):
        target = directory / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)

    with tarfile.open(archive, "r|*") as bundle:
        for member in bundle:
            relative = member.name.removeprefix("./").partition("/")[2]
            if member.isfile() and relative in members:
                with bundle.extractfile(member) as item:
                    write(relative, item.read())
    return True


class ReferenceReplay(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="inventory-replay-")
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        self.inputs = self.directory / "evidence"
        self.inputs.mkdir()
        script = SCRIPT.read_text()
        start = script.index("# These transformations consume saved evidence.")
        end = script.index("printf '%s\\n' 'Collecting system", start)
        release_start = script.index("release_value() {")
        release_end = script.index("collect_debian() {", release_start)
        dts_start = script.index("dts_complete() {")
        dts_end = script.index("# One command per capture.", dts_start)
        self.functions = script[release_start:release_end] + script[dts_start:dts_end] + script[start:end]

    def replay(self, command, stamp="20261218T120000Z", shell=("dash",), engine=None):
        driver = self.directory / "driver.sh"
        driver.write_text(
            """#!/bin/sh
set -eu
LC_ALL=C
export LC_ALL
OUT=$1
STAMP=$2
FULLNESS=90
CAPACITY_GAP=10
capture() {
    dest=$1
    shift
    while [ "$#" -gt 0 ]; do
        case "$1" in --source) shift 2 ;; --partial-output|--stderr-output|--table) shift ;; *) break ;; esac
    done
    mkdir -p "$OUT/${dest%/*}"
    "$@" > "$OUT/$dest"
}
"""
            + self.functions + "\n" + command + "\n"
        )
        env = os.environ.copy()
        if engine:
            tools = self.directory / "tools"
            tools.mkdir(exist_ok=True)
            helper = tools / "awk"
            helper.write_text("#!/bin/sh\nexec " + engine + ' "$@"\n')
            helper.chmod(0o700)
            env["PATH"] = str(tools) + ":" + env["PATH"]
        result = subprocess.run(
            [*shell, str(driver), str(self.inputs), stamp], env=env,
            text=True, capture_output=True, timeout=30,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")

    def test_wrynose_requirements_use_saved_path_and_distribution_evidence(self):
        host = self.inputs / "build-host"
        host.mkdir()
        system = self.inputs / "system"
        system.mkdir()
        (system / "os-release.txt").write_text('ID=debian\nVERSION_ID="13"\nNAME="Debian GNU/Linux"\n')
        (host / "layers.tsv").write_text(
            "layer\tsetting\tvalue\tstate\n/core\tLAYERSERIES_CORENAMES\twrynose scarthgap kirkstone\tliteral\n"
        )
        status = {"git": "ok", "tar": "ok", "python3": "missing_command", "gcc": "ok", "make": "timeout"}
        (self.inputs / "manifest.tsv").write_text(
            "path\tstatus\texit_code\tsource\tduration_seconds\tstderr\n"
            + "".join(f"build-host/{tool}-version.txt\t{state}\t-\tfixture\t-\t-\n"
                      for tool, state in status.items())
        )
        (host / "git-version.txt").write_text("git version 1.8.3.1\n")
        (host / "tar-version.txt.stderr").write_text("tar (GNU tar) 1.28\n")
        (host / "gcc-version.txt").write_text("gcc (Vendor 2030.1) 9.5.0\n")
        (host / "make-version.txt").write_text("GNU Make 4.4\n")
        self.replay("assess_yocto_prerequisites")
        checks = {(r["release"], r["tool"]): (r["minimum"], r["assessment"]) for r in
                  read_tsv(host / "yocto-prerequisites.tsv")}
        self.assertEqual(checks["wrynose", "git"], ("1.8.3.1", "satisfied"))
        self.assertEqual(checks["wrynose", "tar"], ("1.28", "satisfied"))
        self.assertEqual(checks["wrynose", "python3"], ("3.9.0", "missing"))
        self.assertEqual(checks["wrynose", "gcc"], ("10.1", "unsatisfied"))
        self.assertEqual(checks["wrynose", "make"], ("4.0", "unknown"))
        self.assertEqual(checks["scarthgap", "gcc"], ("8.0", "satisfied"))
        self.assertEqual(checks["kirkstone", "python3"], ("3.6.0", "missing"))
        distro = {r["release"]: r for r in read_tsv(host / "yocto-host-distribution.tsv")}
        self.assertEqual(distro["wrynose"]["assessment"], "documented")
        self.assertEqual(distro["scarthgap"]["assessment"], "unknown")
        (system / "os-release.txt").write_text('ID=fixture\nID_LIKE=debian\nVERSION_ID="13"\n')
        self.replay("assess_yocto_prerequisites")
        distro = {r["release"]: r["assessment"] for r in read_tsv(host / "yocto-host-distribution.tsv")}
        self.assertEqual(distro["wrynose"], "unlisted")

    def test_project_mac_archive_records_empty_artifacts_and_wrynose(self):
        archive = REFERENCES / "inventory.20261218T145405Z.dingle.tar.gz"
        tools = ("git", "tar", "python3", "make", "gcc")
        members = ("manifest.tsv", "system/os-release.txt", "build-host/kas-config.tsv",
                   "build-host/layers.tsv", "yocto/artifacts.tsv")
        members += tuple(f"build-host/{tool}-version.txt{suffix}" for tool in tools for suffix in ("", ".stderr"))
        if not evidence(self.inputs, archive, members):
            self.skipTest("private Project Mac evidence unavailable")
        manifest = {r["path"]: r for r in read_tsv(self.inputs / "manifest.tsv")}
        self.assertEqual(manifest["yocto/artifacts.tsv"]["status"], "empty")
        self.assertEqual((self.inputs / "yocto/artifacts.tsv").stat().st_size, 0)
        self.replay("assess_yocto_prerequisites")
        rules = [r for r in read_tsv(self.inputs / "build-host/yocto-prerequisites.tsv") if r["release"] == "wrynose"]
        self.assertCountEqual([r["tool"] for r in rules], tools)

    def test_synthetic_effective_device_tree(self):
        nodes = self.inputs / "devicetree" / "nodes.tsv"
        nodes.parent.mkdir()
        nodes.write_text("\tokay_default\n/soc\tokay\n/soc/bus\tdisabled\n"
                         "/soc/bus/uart\tokay\n/soc/probe\tokay_default\n")
        for shell, engine in ((("dash",), "mawk"), (("bash", "--posix"), "gawk"),
                              (("busybox", "ash"), "busybox awk")):
            if not shutil.which(shell[0]) or not shutil.which(engine.split()[0]):
                continue
            with self.subTest(shell=shell, engine=engine):
                self.replay("capture_effective_dt", shell=shell, engine=engine)
                records = {row["node"]: row for row in read_tsv(nodes.with_name("effective-status.tsv"))}
                self.assertEqual(records["/soc/bus/uart"]["effective_status"], "disabled_by_ancestor")
                self.assertEqual(records["/soc/probe"]["effective_status"], "enabled_default")

    def test_synthetic_nested_overlays(self):
        storage = self.inputs / "storage"
        storage.mkdir()
        shutil.copyfile(REPO / "tests/fixtures/overlay-mountinfo.txt", storage / "mounts.txt")
        self.replay("capture_mount_layout\ncapture_storage_analysis")
        overlays = {r["mount"]: r for r in read_tsv(storage / "overlay-mounts.tsv")}
        self.assertEqual(overlays["/nested"]["lowerdir"], r"/lower\:special:/lower2")
        self.assertEqual(overlays["/etc"]["upper_mount"], "/nested")
        self.assertEqual(overlays["/etc"]["resolved_backing_mount"], r"/persistent\040data")
        self.assertEqual(overlays["/etc"]["upper_persistence"], "persistent_backing")
        self.assertEqual(overlays["/cache"]["upper_persistence"], "volatile")

    def test_dingle_archive(self):
        if not evidence(self.inputs, REFERENCES / "dingle2.tar.xz",
                        ("system/os-release.txt", "system/debian-version.txt", "storage/layout.tsv",
                         "storage/mounts.txt", "storage/filesystem-usage.txt", "storage/device-mapper.tsv",
                         "software/dpkg.txt")):
            self.skipTest("private Dingle archive unavailable")
        self.replay("capture_mount_layout\ncapture_storage_analysis\ncapture_package_state\n"
                    '[ "$(release_value ID)" = debian ]')
        self.assertEqual((self.inputs / "system/debian-version.txt").read_text().split()[0], "13.7")
        packages = {r["state"]: int(r["count"]) for r in read_tsv(self.inputs / "software/package-state.tsv")}
        self.assertGreater(packages["fully_installed"], 0)
        rows = {r["mount"]: r for r in read_tsv(self.inputs / "storage/filesystem-capacity.tsv")}
        for mount, used in (("/", "98"), ("/yocto-build", "99")):
            self.assertRegex(rows[mount]["device"], r"^dm-")
            self.assertEqual(rows[mount]["finding"], "near_capacity")
            self.assertEqual((rows[mount]["mount_access"], rows[mount]["used_percent"],
                              rows[mount]["capacity_severity"]), ("writable", used, "warning"))

    def compare_archives(self, old, new, *options):
        changed = self.directory / "changed"
        changed.mkdir()
        if not (evidence(self.inputs, old, COMPARISON_MEMBERS)
                and evidence(changed, new, COMPARISON_MEMBERS)):
            self.skipTest("private comparison snapshots unavailable")
        result = subprocess.run(
            ["dash", SCRIPT, "--compare", "--format", "json", *options, self.inputs, changed],
            check=True, capture_output=True, text=True, timeout=30,
        )
        return json.loads(result.stdout)

    def test_dingle_package_storage_and_privilege_comparison(self):
        comparisons = self.compare_archives(REFERENCES / "dingle2.tar.xz",
                                            REFERENCES / "20261218T141522Z.dingle.tar.gz", "--runtime")
        changes = {row["evidence"]: row["diff"] for row in comparisons["changes"]}
        self.assertIn("software/dpkg.txt", changes)
        self.assertIn("storage/filesystem-capacity.tsv", changes)
        self.assertFalse(any(key.startswith("storage/lvm-") for key in changes))
        context = {row["field"]: (row["old"], row["new"]) for row in comparisons["collection_changes"]}
        self.assertEqual(context["privileged"], ("no", "yes"))
        coverage = {row["path"]: row["new"] for row in comparisons["coverage_changes"]}
        self.assertEqual(coverage["storage/lvm-vgs.tsv"], "collected")
        self.assertEqual(coverage["storage/filesystem-capacity.tsv#/boot/efi"], "collected")

    def test_iris_root_mount_comparison(self):
        comparisons = self.compare_archives(LEGACY_REFERENCES / "inv1.tar.xz",
                                            REFERENCES / "20261218T140949Z.iris.tar.gz")
        changes = {row["evidence"]: row["diff"] for row in comparisons["changes"]}
        mount = changes["storage/mount-layout.tsv"]
        self.assertTrue(any(line.startswith("-/\text4\tread_only\t") for line in mount))
        self.assertTrue(any(line.startswith("+/\text4\twritable\t") for line in mount))

    def test_iris_archive(self):
        if not evidence(self.inputs, REFERENCES / "inv2.tar.xz",
                        ("system/os-release.txt", "system/debian-version.txt", "storage/layout.tsv",
                         "storage/mounts.txt", "storage/filesystem-usage.txt", "software/dpkg.txt", "updates/rauc-config.tsv",
                         "updates/rauc-dbus.txt", "updates/rauc-boot-slot.txt", "updates/rauc-primary.txt",
                         "devicetree/live.dts", "devicetree/live.dts.stderr", "software/apt-policy.txt",
                         "software/apt-installed-policy.txt", "software/native-architecture.txt",
                         "software/apt-sources.txt")):
            self.skipTest("private iris archive unavailable")
        self.replay("capture_mount_layout\ncapture_storage_analysis\ncapture_package_state\n"
                    "capture_rauc_analysis\nOS_ID=$(release_value ID)\ncapture_package_origins\n"
                    '[ "$OS_ID" = iris ]\ncase " $(release_value ID_LIKE) " in *" debian "*) ;; *) exit 1 ;; esac\n'
                    'dts_complete "$OUT/devicetree/live.dts"',
                    engine="mawk" if shutil.which("mawk") else None)
        self.assertIn("Warning", (self.inputs / "devicetree/live.dts.stderr").read_text())
        capacity = {row["mount"]: row for row in read_tsv(self.inputs / "storage/filesystem-capacity.tsv")}
        self.assertEqual(capacity["/"]["mount_access"], "writable")
        self.assertEqual((capacity["/opt"]["partition_gap_percent"], capacity["/opt"]["gap_severity"]),
                         ("14.5", "informational"))
        origins = read_tsv(self.inputs / "software/package-origins.tsv")
        self.assertEqual(len(origins), 447)
        classification = {row["package"]: row["classification"] for row in origins}
        self.assertEqual(classification["rauc"], "base_debian")
        self.assertEqual(classification["addition-iris-dev"], "vendor")
        self.assertEqual(classification["active-partition-mount-initramfs"], "unknown_or_local")
        counts = {r["state"]: int(r["count"]) for r in read_tsv(self.inputs / "software/package-state.tsv")}
        self.assertEqual([counts[k] for k in ("fully_installed", "unpacked", "pending_triggers")], [447, 14, 6])
        slots = {r["slot"]: r for r in read_tsv(self.inputs / "updates/rauc-slots.tsv")}
        self.assertEqual((slots["rootfs.1"]["booted"], slots["rootfs.1"]["activated"],
                          slots["rootfs.1"]["health"], slots["rootfs.0"]["health"]),
                         ("yes", "yes", "good", "bad"))
        self.assertEqual(slots["datafs.0"]["parent"], "rootfs.0")
        self.assertEqual(slots["appfs.1"]["parent"], "rootfs.1")
        home = next(r for r in read_tsv(self.inputs / "storage/overlay-mounts.tsv") if r["mount"] == "/home")
        self.assertEqual((home["upper_mount"], home["upper_persistence"], home["firmware_association"]),
                         ("/share", "persistent_backing", "shared_label"))

    def test_neon_archive(self):
        if not evidence(self.inputs, REFERENCES / "pt2.tar.bz2",
                        ("system/os-release.txt", "kernel/version.txt", "software/shared-libraries.txt",
                         "storage/layout.tsv", "storage/mounts.txt", "storage/filesystem-usage.txt",
                         "updates/swupdate-version.txt", "services/failed.txt",
                         "services/definitions.tsv", "devicetree/live-properties.tar", "devicetree/boot.dtb",
                         "devicetree/aliases.tsv", "devicetree/nodes.tsv", "inventory.json")):
            self.skipTest("private Neon archive unavailable")
        stamp = json.loads((self.inputs / "inventory.json").read_text())["collected_utc"]
        self.replay("capture_build_identity\ncapture_mount_layout\ncapture_storage_analysis\n"
                    "capture_clock_analysis\ncapture_libc_analysis\ncapture_custom_updates\n"
                    "capture_effective_dt", stamp=stamp,
                    engine="busybox awk" if shutil.which("busybox") else None)
        dt = self.inputs / "devicetree"
        with tarfile.open(dt / "live-properties.tar") as raw:
            self.assertIn("./model", raw.getnames())
        with (dt / "boot.dtb").open("rb") as boot:
            self.assertEqual(boot.read(4), b"\xd0\x0d\xfe\xed")
        self.assertTrue((dt / "aliases.tsv").stat().st_size)
        states = {row["effective_status"] for row in read_tsv(dt / "effective-status.tsv")}
        self.assertIn("enabled_default", states)
        build = {r["field"]: r["value"] for r in read_tsv(self.inputs / "system/build-identification.tsv")}
        self.assertEqual((build["build_system"], build["build_system_release"]), ("openembedded", "unknown"))
        libs = {r["field"]: r for r in read_tsv(self.inputs / "system/libc-identification.tsv")}
        self.assertEqual((libs["libc_family"]["value"], libs["libc_version"]["value"]), ("glibc", "unknown"))
        self.assertEqual(libs["libc_family"]["confidence"], "inferred")
        overlays = {r["mount"]: r for r in read_tsv(self.inputs / "storage/overlay-mounts.tsv")}
        for mount in ("/etc", "/home", "/root"):
            self.assertEqual(overlays[mount]["upper_mount"], "/mnt/update")
            self.assertEqual(overlays[mount]["upper_persistence"], "persistent_backing")
        for mount in ("/var/cache", "/var/lib", "/var/spool", "/srv"):
            self.assertEqual(overlays[mount]["upper_mount"], "/var/volatile")
            self.assertEqual(overlays[mount]["upper_persistence"], "volatile")
        root = next(r for r in read_tsv(self.inputs / "storage/filesystem-capacity.tsv") if r["mount"] == "/")
        self.assertIn("partition_capacity_gap", root["finding"])
        self.assertAlmostEqual(float(root["partition_gap_percent"]), 38, delta=1)
        self.assertEqual(root["gap_severity"], "advisory")
        self.assertIn("clock_warning", (self.inputs / "system/clock-assessment.tsv").read_text())
        integration = (self.inputs / "updates/custom-integration.tsv").read_text()
        for example in ("neon-ab-reconcile.service", "neon-ab-confirm.timer",
                        "neon-ab-deadline.timer", "neon-hawkbit-lifecycle.timer",
                        "neon-overlay-ready.service"):
            self.assertIn(example, integration)
        self.assertRegex((self.inputs / "updates/swupdate-version.txt").read_text(), r"SWUpdate")
        self.assertEqual((self.inputs / "services/failed.txt").read_text(), "")


if __name__ == "__main__":
    unittest.main()
