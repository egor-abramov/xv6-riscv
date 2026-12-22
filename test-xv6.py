#!/usr/bin/env python3

#
# python script that tests xv6 without having to boot it and type to its shell
#
# ./test-xv6.py usertests  (runs usertests)
# ./test-xv6.py -q usertests (runs the quick tests of usertests)
# ./test-xv6.py crash  (runs the crash tests)
# ./test-xv6.py log (runs the log crash test)

import argparse, os, inspect, re, shlex, struct, subprocess, sys, time
from pathlib import Path
from subprocess import run

sys.stdout.reconfigure(line_buffering=True)

parser = argparse.ArgumentParser()
parser.add_argument('testrex', help="test name or regular expression")
parser.add_argument("-q", action='store_true', help="usertests quick")
args = parser.parse_args()

class QEMU(object):

    def __init__(self, reset=False, crash_test=False):
        kernel = "kernel/kernel-crash-test" if crash_test else "kernel/kernel"
        if reset:
            targets = ["kernel/kernel", kernel] if crash_test else [kernel]
            run(["make", *targets], check=True)
            self.reset_fs()
        q = shlex.split(subprocess.check_output(
            ["make", "-s", "print-qemu-command", f"QEMU_KERNEL={kernel}"],
            text=True))
        self.proc = subprocess.Popen(q, stdin=subprocess.PIPE,
                                      stdout=subprocess.PIPE,
                                      stderr=subprocess.STDOUT)
        os.set_blocking(self.proc.stdout.fileno(), False)
        self.output = ""
        self.outbytes = bytearray()
        self.reported = 0
        self.monitor(r"^\$ $", complete=False, timeout=30)

    def reset_fs(self):
        Path("fs.img").unlink(missing_ok=True)
        run(["make", "fs.img"], check=True)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.stop()

    def save_output(self):
        try:
            Path("test-xv6.out").write_text(self.output)
        except OSError as e:
            print("Provided a bad results path. Error:", e)

    def cmd(self, c):
        if isinstance(c, str):
            c = c.encode('utf-8')
        self.proc.stdin.write(c)
        self.proc.stdin.flush()

    def shell(self, command):
        start = len(self.output)
        self.cmd(command + "\n")
        self.monitor(r"^\$ $", start=start, complete=False, timeout=30)
        return self.output[start:]
        
    def crash(self):
        if self.proc.poll() is not None:
            self.error("QEMU exited before the crash")
        print("kill", self.proc.pid)
        self.proc.kill()
        self.proc.wait()

    def stop(self):
        if self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait()
        self.proc.stdin.close()
        self.proc.stdout.close()

    def read(self):
        while True:
            try:
                buf = os.read(self.proc.stdout.fileno(), 4096)
            except BlockingIOError:
                break
            if len(buf) == 0:  # qemu exited
                break
            self.outbytes.extend(buf)
        self.output = self.outbytes.decode("utf-8", "replace")

    def error(self, *regexps):
        print("FAIL: match failed", regexps)
        self.save_output()
        self.stop()
        sys.exit(1)

    def match(self, *regexps, exit=True, start=0, complete=True):
        found = False
        output = self.output[start:]
        if complete:
            output = output[:output.rfind("\n") + 1]
        for line in output.splitlines():
            if any(re.match(r, line) for r in regexps):
                print(line)
                found = True
        if not found and exit:
            self.error(*regexps)
        return found

    # Print the lines matching regexp that have arrived since the last
    # call.  A trailing partial line is left for the next call, so that
    # each line is printed once, after all of it has been read.
    def progress(self, regexp):
        end = self.output.rfind("\n") + 1
        if end <= self.reported:
            return
        for line in self.output[self.reported:end].splitlines():
            if re.match(regexp, line):
                print(line)
        self.reported = end

    def monitor(self, *regexps, progress="", timeout, start=0, complete=True):
        deadline = time.monotonic() + timeout
        while True:
            self.read()
            if progress:
                self.progress(progress)
            if self.match(*regexps, exit=False, start=start, complete=complete):
                return
            if self.proc.poll() is not None or time.monotonic() >= deadline:
                self.error(*regexps)
            time.sleep(0.1)

def require(condition, message):
    if not condition:
        sys.exit(f"FAIL: {message}")


class DiskImage:
    # xv6 on-disk format (kernel/fs.h).
    BSIZE = 1024
    DINODE = struct.Struct("<4hI13I")

    def __init__(self):
        self.data = Path("fs.img").read_bytes()
        magic, self.size, _, self.ninodes, self.nlog, self.logstart, \
            self.inodestart, self.bmapstart = struct.unpack_from("<8I", self.data, self.BSIZE)
        require(magic == 0x10203040, "invalid file system magic")

    def block(self, number):
        require(0 <= number < self.size, f"invalid block {number}")
        start = number * self.BSIZE
        return self.data[start:start + self.BSIZE]

    def journal(self):
        header = self.block(self.logstart)
        count, = struct.unpack_from("<I", header)
        require(count < self.nlog, f"invalid log header: {count} blocks")
        destinations = struct.unpack_from(f"<{count}I", header, 4)
        return {block: self.block(self.logstart + i + 1)
                for i, block in enumerate(destinations)}

    def inode(self, number):
        require(0 < number < self.ninodes, f"invalid inode {number}")
        return self.DINODE.unpack_from(
            self.data, self.inodestart * self.BSIZE + number * self.DINODE.size)

    def allocated(self, number):
        bits_per_block = self.BSIZE * 8
        bitmap = self.block(self.bmapstart + number // bits_per_block)
        bit = number % bits_per_block
        return bool(bitmap[bit // 8] & (1 << (bit % 8)))


def crash_log():
    files = [f"f{i}" for i in range(6)]
    with QEMU(True, crash_test=True) as q:
        # Prepare empty files so the intercepted transaction modifies file data.
        q.shell("; ".join(f"echo > {name}" for name in files))
        listing = q.shell("ls")
        for name in files:
            require(re.search(rf"^{name}\s+2\s+\d+\s+0$", listing, re.MULTILINE),
                    f"could not prepare {name}")
        q.cmd("logstress " + " ".join(files) + "\n")
        q.monitor("^log crash: committed$", timeout=30)
        q.crash()

    disk = DiskImage()
    journal = disk.journal()
    require(journal, "expected a committed transaction after the crash")
    require(any(disk.block(block) != data for block, data in journal.items()),
            "expected committed blocks that still need to be installed")
    return journal


def recover_log(journal):
    with QEMU() as q:
        q.match("^recovering")
    disk = DiskImage()
    require(not disk.journal(), "log header was not cleared after recovery")
    for block, data in journal.items():
        require(disk.block(block) == data, f"recovered block {block} differs from log")


def crash_orphan(command):
    marker = r"^wait for kill and reclaim (\d+)$"
    with QEMU(True) as q:
        q.cmd(command + "\n")
        q.monitor(marker, timeout=30)
        inode = int(re.search(marker, q.output, re.MULTILINE).group(1))
        q.crash()

    disk = DiskImage()
    kind, _, _, nlink, _, *addresses = disk.inode(inode)
    require(kind != 0 and nlink == 0, f"inode {inode} is not orphaned after crash")
    blocks = [block for block in addresses if block]
    require(blocks and all(disk.allocated(block) for block in blocks),
            f"orphaned inode {inode} has no allocated data blocks")
    return inode, blocks


def recover_orphan(inode, blocks):
    with QEMU() as q:
        q.match(rf"^ireclaim: orphaned inode {inode}$")
    disk = DiskImage()
    require(disk.inode(inode)[0] == 0, f"inode {inode} was not reclaimed")
    require(all(not disk.allocated(block) for block in blocks),
            f"data blocks of inode {inode} were not reclaimed")
    require(not disk.journal(), "log header was not cleared after orphan recovery")

def test_log():
    print("Test recovery of log")
    recover_log(crash_log())
    print("OK")
    
def test_forphan():
    print("Test recovery of an orphaned file")
    recover_orphan(*crash_orphan("forphan"))
    print("OK")

def test_dorphan():
    print("Test recovery of an orphaned directory")
    recover_orphan(*crash_orphan("dorphan"))
    print("OK")

def test_crash():
    test_log()
    test_forphan()
    test_dorphan()

def test_usertests(test=""):
    timeout = 600
    opt = ""
    if args.q:
        opt = " -q"
        timeout = 300
    elif test != "":
        opt += " " + test
    with QEMU(True) as q:
        q.cmd("usertests" + opt + "\n")
        q.monitor('^ALL TESTS PASSED', progress='test', timeout=timeout)

def main():
    print(args)
    rex = r'%s' % args.testrex
    funcs = [(obj,name) for name,obj in inspect.getmembers(sys.modules[__name__]) 
                     if (inspect.isfunction(obj) and 
                         name.startswith('test'))]
    none = True
    for (f,n) in funcs:
        if re.search(rex, n):
            none = False
            f()
    if none:
        test_usertests(test=args.testrex)

main()
