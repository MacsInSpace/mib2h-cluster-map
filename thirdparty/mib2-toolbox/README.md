# NavActiveIgnore.jar

**The package has a repaired copy**, made at build time by
`tools/fix_swapped_ints.py`: event numbers in three of its classes are
byte-reversed in this file, which broke Android Auto's exit button (#383).
Two classes are repaired. The third, `ChangeDataRateSequence`, stays as it is
here: v1.2.25 repaired it too, and the cockpit's volume bar then came late or
not at all outside the map view (#393).
The file here is the unmodified one from the
[MQB Coding MIB2 Toolbox](https://github.com/jilleb/mib2-toolbox)
(`Modifications/Lsd/NavActiveIgnore.jar`), MIT licensed (see `LICENSE` beside
this file). The patch was contributed to the toolbox by andrewleech.

sha256 `a4803f7fd008152aca19d4e00b8b45789ac18dccf4cf405d129ce02297982ffe`

It stops the head unit hiding the cluster map while a phone is navigating. The
cluster map needs it. The installer adds it only on firmware where it has been
seen working, and only if it is not already loaded.
