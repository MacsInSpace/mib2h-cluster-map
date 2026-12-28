#!/usr/bin/env python3
"""Repair class files whose int constants were written byte-reversed.

The toolbox's NavActiveIgnore.jar carries factory classes converted from
lsd.jxe by an old converter, which reversed every int in the constant pool:
event 6100019 (leave Android Auto) became 856972544, which nothing listens
for, and Android Auto's exit button left a black centre screen (#383).

  fix_swapped_ints.py IN.jar OUT.jar      repair (refuses anything unexpected)
  fix_swapped_ints.py --check JAR...      fail when a jar still has such ints

An int counts as reversed when it is 16,777,216 or more either side of zero and
its reverse is a plausible id (1 to 9,999,999). The table below names every
class and value expected, so a changed input is refused, not guessed at.
"""
import struct
import sys
import zipfile

P = "de/vw/mib/asl/internal/"
EXPECT = {
    P + "mostkombi/streamsink/usecases/ChangeDataRateSequence.class": {1110045, 1490005, 2110011},
    P + "carplay/common/CarPlayModeHandling.class":
        {100009, 100010, 100011, 100012, 1400025, 2910009, 6100008, 6100012},
    P + "androidauto/target/RequestHandler.class": {2910002, 6100018, 6100019},
}
SIZES = {3: 4, 4: 4, 5: 8, 6: 8, 7: 2, 8: 2, 9: 4, 10: 4, 11: 4, 12: 4, 15: 3, 16: 2, 18: 4}


def ints(data):
    """(offset, value) of each CONSTANT_Integer."""
    if data[:4] != b"\xca\xfe\xba\xbe":
        raise ValueError("not a class file")
    count, pos, i = struct.unpack(">H", data[8:10])[0], 10, 1
    while i < count:
        tag = data[pos]
        if tag == 1:
            size = 2 + struct.unpack(">H", data[pos + 1:pos + 3])[0]
        elif tag in SIZES:
            size = SIZES[tag]
        else:
            raise ValueError(f"unknown constant {tag}")
        if tag == 3:
            yield pos + 1, struct.unpack(">i", data[pos + 1:pos + 5])[0]
        pos += 1 + size
        i += 2 if tag in (5, 6) else 1


def reverse(value):
    return struct.unpack("<i", struct.pack(">i", value))[0]


def swapped(value):
    return abs(value) >= 1 << 24 and 0 < reverse(value) < 10_000_000


def repair(src, dst):
    seen = {}
    with zipfile.ZipFile(src) as zin, zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED) as zout:
        for info in zin.infolist():
            if info.is_dir():
                continue
            data = bytearray(zin.read(info))
            if info.filename.endswith(".class"):
                for at, value in list(ints(bytes(data))):
                    if not swapped(value):
                        sys.exit(f"{info.filename}: int {value} is not reversed; nothing written")
                    data[at:at + 4] = struct.pack(">i", reverse(value))
                    seen.setdefault(info.filename, set()).add(reverse(value))
            out = zipfile.ZipInfo(info.filename, (2026, 12, 28, 0, 0, 0))
            out.compress_type = zipfile.ZIP_DEFLATED
            out.external_attr = 0o644 << 16
            zout.writestr(out, bytes(data))
    if seen != EXPECT:
        sys.exit(f"unexpected values: {seen}")
    print(f"repaired {sum(map(len, seen.values()))} ints in {len(seen)} classes")


def check(jars):
    bad = 0
    for jar in jars:
        with zipfile.ZipFile(jar) as z:
            for name in z.namelist():
                if name.endswith(".class"):
                    for _, value in ints(z.read(name)):
                        if swapped(value):
                            print(f"{jar}: {name}: {value} (reversed {reverse(value)})")
                            bad += 1
    sys.exit(1 if bad else 0)


if len(sys.argv) > 2 and sys.argv[1] == "--check":
    check(sys.argv[2:])
elif len(sys.argv) == 3:
    repair(sys.argv[1], sys.argv[2])
else:
    sys.exit(__doc__)
