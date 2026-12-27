"""tests/fixtures/compare-roots/hostile.py OUTDIR: the hand-made newc archives tests/compare-roots.test.sh feeds
the tool: entries BusyBox `cpio -i` reads and a naive parser skips (a name size wider than 13 bits, a directory with
data, a symlink size wider than 13 bits), bad hex headers, duplicate names, data after the trailer, glob cases.
Writes <name>.cpio into OUTDIR. Standard library only."""
import os
import sys

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
D, F, L = 0o40755, 0o100644, 0o120777


def ent(name, mode, data=b"", *, namesize=None, filesize=None, mtime=0, area=None, fields=None):
    ns = len(name) + 1 if namesize is None else namesize
    fs = len(data) if filesize is None else filesize
    h = b"070701" + b"".join(b"%08x" % v for v in (1, mode, 0, 0, 1, mtime, fs, 0, 0, 0, 0, ns, 0))
    for i, v in (fields or {}).items():  # a header field replaced as it is (8 bytes)
        h = h[:6 + 8 * i] + v + h[14 + 8 * i:]
    a = name + b"\0" if area is None else area
    return h + a + b"\0" * (-(len(h) + len(a)) % 4) + data + b"\0" * (-len(data) % 4)


TR = ent(b"TRAILER!!!", 0)


def w(name, *parts, tail=b"\0" * 512):
    with open(os.path.join(out, name + ".cpio"), "wb") as f:
        f.write(b"".join(parts) + tail)


# what a reader that honours the sizes BusyBox does would see: a write outside the scratch dir
HIDDEN = ent(b"../HIDDEN_DOTDOT", F, b"pwn\n") + TR

w("base", ent(b"etc", D), ent(b"etc/hostname", F, b"tower\n"), ent(b"opt", D), TR)
# (1) namesize & 0x1fff: BusyBox reads "d", then the entries behind it; a parser that reads 0x2002 bytes skips them
q = b"d\0" + HIDDEN
w("mask_name", ent(b"d", D, namesize=0x2002, area=q + b"\0" * (0x2002 - len(q))), TR)
# (2) `cpio -i` never reads a directory's data
w("dir_data", ent(b"d", D, HIDDEN), TR)
# (3) a symlink's size & 0x1fff: BusyBox reads 4 bytes of target
s = b"targ" + HIDDEN
w("mask_link", ent(b"s", L, s + b"\0" * (0x2004 - len(s)), filesize=0x2004), TR)
# bad hex in a header field (field 5, mtime): int(x, 16) takes all of these
for tag, bad in (("space", b" 0000004"), ("plus", b"+0000004"), ("under", b"0000_004"), ("minus", b"-0000001"),
                 ("x", b"0x000004")):
    w("hex_" + tag, ent(b"etc", D, fields={5: bad}), TR)
w("hugename", ent(b"etc", D, namesize=0xFFFFFFFF), TR)
w("nul_in_name", ent(b"ab", D, namesize=5, area=b"ab\0c\0"), TR)
# duplicate names: OLD etc/x=A; NEW etc/x=A then etc/x=B (same mtime), =B (older), a symlink, spelt differently
a = [ent(b"etc", D), ent(b"etc/x", F, b"A\n", mtime=100)]
w("dup_old", *a, TR)
w("dup_eq", *a, ent(b"etc/x", F, b"B\n", mtime=100), TR)
w("dup_older", *a, ent(b"etc/x", F, b"B\n", mtime=50), TR)
w("dup_link", *a, ent(b"etc/x", L, b"/etc/shadow", mtime=50), TR)
w("dup_spelt", *a, ent(b"./etc//x", F, b"B\n", mtime=100), TR)
# data after the trailer (the kernel would boot a second archive, BusyBox stops): refused; zero padding is fine
w("after_trailer", ent(b"etc", D), TR, ent(b"etc/AFTER", F, b"x\n"), TR, tail=b"")
w("zero_padded", ent(b"etc", D), TR, tail=b"\0" * 5000)
# glob classes
w("glob_old", ent(b"opt", D), TR)
w("glob_dbr", ent(b"opt", D), ent(b"opt/d]", F, b"x\n"), TR)
w("glob_5", ent(b"opt", D), ent(b"opt/5", F, b"x\n"), TR)
# hard links: BusyBox defers the empty-sized names to the entry that carries the data, so `cpio -t` prints fewer
w("hardlink", ent(b"etc", D), ent(b"etc/a", F, fields={4: b"00000002"}),
  ent(b"etc/b", F, b"x\n", fields={4: b"00000002"}), TR)
