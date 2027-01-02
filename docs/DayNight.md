# Day or night on the cockpit

How a feature finds out whether the phone's map has its day or its night look.
For developers; there is nothing to set.

The phone picks the look itself (Android Auto's own setting can force either,
whatever the car says) and never tells the car. So the player measures how
bright the phone's picture is, in one place for everybody:
[`player/picture.h`](../player/picture.h). Please do not measure it again
somewhere else: a few points of the map are easily wrong. A tile that looked at
five of them took the route's bright line and the white lane arrows of Google's
card for the day.

| | |
|---|---|
| What | the mean brightness (0-255) of a 32 x 16 grid over the whole picture, before anything is drawn over it |
| When | twice a second, only while somebody listens |
| Day | from 130 |
| Night | from 100 down; in between it stays as it was |
| Seen | Google Maps on an A6 C7.5, 174 minutes: 60-89 at night, 190-219 by day |

It costs next to nothing: the picture is in memory already, nothing is read
back from the graphics chip.

## In the player

For whatever is drawn over the map. Two steps:

1. Register, once, in the feature's own file, with a name for the log and the
   switch that says whether the feature is on:

   ```c++
   static PictureListener g_badgeListener("speed badge", &g_badgeOn);
   ```

2. Ask when drawing:

   ```c++
   const bool day = picture_day();   /* true: day, false: night */
   ```

There is no more to do. The switches are looked at with every picture, so a
feature switched on or off while driving counts from the next one. While all of
them are off nothing is measured, written or logged. Until the first picture is
measured the answer is night, and after a pause it is the last one.

A test on the computer includes `picture.h` before the feature and gives it
pictures with `picture_note()`: see `tests/speed_badge_test.cc`.

## Outside the player

For the Java parts and scripts, which cannot call the player. Two steps:

1. Add the feature's setting to `kPictureKeys` in `player/picture.h`. It is on
   with `1`, read when the player starts, so at each phone connection.
2. Read `/tmp/clustermap-picture.theme`, one line:

   ```
   <1 day, 0 night> <brightness 0-255>
   ```

The file is written at once when the look changes and every 2 seconds
otherwise, while one of those settings is on. It is written in place, so skip a
line that has not both numbers. Look at its age: older than 6 seconds means that
no pictures come (no phone, the map off, or the hardware decoder drawing
straight to the cockpit, `GAL_PLAYER_NVSS_DIRECT=1`), and the feature needs
something else to go by. `AaDayNight.java` (the touch cursor) does this and
then takes the car's own design.

## Who listens

| Feature | How |
|---|---|
| Speed badge (`CLUSTERMAP_SPEED_BADGE`) | in the player |
| Route tile (`CLUSTERMAP_ROUTE_TILE`) | in the player |
| Car data (`CLUSTERMAP_CAR_DATA`) | in the player |
| Touch cursor (`CLUSTERMAP_AA_TOUCH_CURSOR`, `CLUSTERMAP_CP_TOUCH_CURSOR`) | the file |

## In the log

`stream-player.log`:

```
picture: day/night check on, for speed badge, the touch cursor's file
picture: dark (mean luma 74)
picture: light (mean luma 205)
picture: day/night check off, nobody listens
```
