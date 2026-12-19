"""Compile and exercise literal AWK transformations on each available engine."""
import re
import shlex
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "linux-inventory.sh"


def awk_programs(script, depth=0):
    lexer = shlex.shlex(script, posix=True, punctuation_chars="();<>|&")
    lexer.whitespace_split = True
    tokens = [token for token in lexer if token != "\n"]
    for index, token in enumerate(tokens):
        if token == "awk":
            args = tokens[index + 1:]
            while args and args[0].startswith("-") and args[0] != "-":
                args = args[2:] if args[0] in ("-F", "-v") else args[1:]
            if args and re.search(r"\{|^\s*(/|NR|FNR|NF|\$)", args[0]):
                yield args[0]
        elif depth < 5 and "awk " in token:
            yield from awk_programs(token, depth + 1)


class AwkPortability(unittest.TestCase):
    def test_literal_programs(self):
        programs = sorted(set(awk_programs(SCRIPT.read_text())))
        self.assertGreaterEqual(len(programs), 90)
        self.assertTrue(any("classification" in program and "index_key" in program for program in programs))
        self.assertTrue(any("schema_version" in program for program in programs))
        engines = [[engine] for engine in ("gawk", "mawk") if shutil.which(engine)]
        if shutil.which("busybox"):
            engines.append(["busybox", "awk"])
        if not engines:
            self.skipTest("GNU Awk, Mawk and BusyBox Awk are unavailable")
        with tempfile.TemporaryDirectory() as work:
            input_file = Path(work) / "input"
            input_file.write_text(
                "3 1 179:2 / / ro shared:1 - ext4 /dev/mmcblk0p2 ro\n"
                "4 3 0:30 / /home rw - overlay overlay rw,lowerdir=/home,upperdir=/share/home\n"
                "foo\t1.2\tarm64\tii \n"
                " 500 https://vendor.invalid/stable main arm64 Packages\n"
                "     release o=Vendor,l=Vendor\n"
                "ExecStart=/usr/bin/vendor-helper\n"
                "/boot/grub/grub.cfg\n"
                "ID=test\nMACHINE=test-board\n"
                "INVENTORY_EXIT 0\n"
            )
            for engine in engines:
                for program in programs:
                    with self.subTest(engine=engine, program=program[:160]):
                        result = subprocess.run(
                            engine + [program, str(input_file)], capture_output=True,
                            text=True, timeout=5,
                        )
                        self.assertNotRegex(
                            result.stderr, r"(?i)syntax error|bad regex|unexpected token|"
                            r"regular expression compile|invalid regexp|runaway regular|"
                            r"regexp escape sequence|escape sequence .* treated as"
                        )


if __name__ == "__main__":
    unittest.main()
