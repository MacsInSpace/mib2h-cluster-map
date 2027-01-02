# Route tile beside Google's turn card

`CLUSTERMAP_ROUTE_TILE=1` ([settings](../Settings.md)). How it works and what
was found on the way. Car-tested on an A6/A7 C7.5 (`K3663`).

![The tile beside Google's turn card on an A6 C7.5](route_tile.jpg)

The cockpit map of an A6 C7.5 (`K3663`), captured in the car with the speed
badge on. Added to the capture: the street names are blurred, and the black
areas show where the dials cover the map.

## Why

With room to spare Google draws more under its turn card: a "Then" row with
the turn after the next, and a strip with the time left, the distance left
and the arrival time. On the A6/A7 C7.5 cockpit (800x298) it mostly draws the
card alone. What decides it is the safe area (`GAL_SECONDARY_INSETS`), not
full frame: a bigger one brings the strip back, but the card grows with it
and crowds the space between the dials. Three sets of insets were tried in
one drive (2026-12-25) and none was worth keeping, so the player draws the
missing part itself, joined to the card's right edge.

## The data

The phone sends it only from Android Auto 1.6, in two navigation messages
the 2017 receiver doesn't know (it speaks 1.2: 0x8003, 0x8004 and 0x8005):

- 0x8006 NavigationState: `steps=1` (repeated; the second one is "Then":
  `maneuver=1 {type=1, exit=2, angle=3}`);
- 0x8007 NavigationCurrentPosition: `destination=2 {distance=1 {meters=1,
  display=2, units=3}, eta=2, seconds=3}`.

So the unit must claim 1.6 or later (`GAL_DUALSCREEN_AAP_MINOR`), and the
hook's translation (src/nav_translate.c) gives the cockpit's own arrows and
the HUD the old messages. The field numbers are from kkrvch's kombibridge
(`shim/src/navproto.h`), checked there against open-android-auto. 1.7 was
used first; 1.6 brings the same data (`K3663`, 2026-12-27), a new route's
numbers after a detour included, so the tile claims no more than that.

`src/nav_route.c` writes `/tmp/clustermap-route.state` on every such message
(about once a second), as `key=value` lines ending in `end=<seq>`: `active`,
`status`, `rerouting`, `left_s`, `dest_m`, `dest_text`, `dest_units`, `eta`,
`steps`, `then_type`, `then_exit`, `then_angle` (-1 or empty: not sent). The
messages also hold road names and the destination's address; those are
skipped, so neither the file nor a log can hold them. The hook takes only
`GAL_` settings, so the file is switched by `GAL_NAV_ROUTE_STATE=1`, which
the install and the menu set with the tile. Older than 10 s, or `active=0`:
no route, no tile.

On K3663 the phone has sent one step at a time on every drive so far, so
"Then" has not shown in a car yet.

## The arrival's time zone

The phone sends the arrival as the destination's clock reads it ("21:16"),
without the zone Google shows on its own screen ("21:16 GMT+1"). The unit's
system clock starts at 1 January on every boot, so `CarClock`
(ClusterMapSpeed.jar, only while the tile is on) reads the car's clock from
DSICarTimeUnitsLanguage (attribute 3, ClockTime with its timeZone and
summerTime; the same class on every train checked) and writes
`/tmp/clustermap-clock.state`. The tile adds the seconds left to the car's
time; a difference from the phone's arrival of whole quarter hours (within 3
minutes) is the destination's zone, shown after the arrival. Same zone or no
clock: the arrival as the phone sends it. The tile widens to the right for
it, to 132 px on the C7.5; further right the speedometer covers the map.

## Drawing

- `player/route_tile.h`, after the video in the same frame, as the speed
  badge; the picture is made again only when its text or colours change.
- The header's teal is read from the picture at a point inside Google's card
  just left of the tile, so it follows Google's colours; if that point does
  not look like the card, there is no tile. The strip is near-black at night
  and white by day, told from the map's brightness under the card.
- Text: Roboto (Apache 2.0, `thirdparty/roboto/LICENSE`). Turns: Google's
  Material Symbols (Apache 2.0, `thirdparty/material-symbols/LICENSE`). Both
  as pictures in `player/route_font.h`, made by `tools/make_route_font.py`.
- Places by window size (`kRoutePlaces`): 800x298 measured in the car;
  1440x455 (the A3 8V's Sport view, #329) from a video, not car-tested.
  There the tile shows only while the hook's last view sent to the phone is
  `sport` (`/tmp/clustermap-view`).
- Placing with the knob is the speed badge's (`SpeedPlace`).

## The car's own street label: tried, dropped (2026-12-24)

Outcome: the label stays as stock, the car's street in its own frame. The
cockpit draws the frame itself whenever it shows the map, and nothing the
MMI sends it takes the frame away; blanking the text alone leaves an empty
box, which looks worse than the street.

### Where it comes from (K3663 firmware)

The MMI navigation's position (`de.audi.tghu.navi.app.guidance.Vehicle`)
calls `ClusterService.updateCurrentStreet(String)` on each new road. With no
route guidance active it goes on to `setKombiStreetInformation`, which sends
it two ways: `DSIKOMONavInfo.setCurrentStreet` (the cockpit's text
interface) and the label model `currentStreetLabel`; near a turn it sends
`setTurnToStreet` instead. Same classes on the A6/A7 C7.5 trains `K3663`,
`P3634`, `K3341`. The newer Audi interface (`K3346`, `K3331`, `P3241`,
`P5088`, `P5089`, `P5098`) sends it through `KOMOService` and has no label
model; China `K1006` and VW, Skoda, SEAT use a different navigation.
CarPlay's GfxKeep sends its street through the same `setCurrentStreet`.

### The MMI's interfaces to the cockpit (K3663)

Three, none with a call for the label's frame:

- `DSIKOMONavInfo` (text): `setDistanceToNextManeuver`, `setETA`,
  `setCurrentStreet`, `setTurnToStreet`, `setCityName`,
  `setDistanceToDestination`, `setSemiDynRoute`, `setTrafficOffset`,
  `setRTT`, `setRgSelect`, `setCapabilities`, `setMapScale`,
  `setMapScaleResult`. Held by the ClusterService's `komoManager`
  (`DSIKOMOManager`, public `get/setDSIKOMONavInfo`), so a
  `java.lang.reflect.Proxy` in front of it sees and can change every call.
- `DSIKOMOView` (the turn view, KDK): `enableKomoView`, `notifyVisibility`,
  `setRouteInfoElement`, `setRouteInfo`, `setKomoViewStyle` (variants 1 to
  7, 255 none).
- `DSIKOMOGfxStreamSink` (the map stream): `setFGLayer`, `fadeIn`,
  `fadeOut`.

`setRgSelect` is the guidance mode (`RGMODE`: 0 RGI arrows, 1 KDK turn view,
2 compass, 3 map); `GfxStreamController.switchViewMode` sends it with each
view change, 3 with the map.

### What was tried (K3663, each in a drive)

1. `setCurrentStreet("")`: the cockpit shows "---" in the frame (an empty
   street is its own placeholder). Every street went through the one call,
   so the filter itself worked.
2. `setCurrentStreet(" ")`, one space: the text goes, an empty frame stays.
3. `setCapabilities`, which the HMI sends as `[true, true]` when it sets the
   interface: `[true, false]`, `[false, true]`, `[false, false]`: no
   visible change.
4. `setRgSelect`: 0 (arrows) no visible change; 1 (turn view) and 2
   (compass) the cockpit's grid, the map gone and the frame with it; 3 brings
   the map back with its frame.

So the frame belongs to the cockpit's map mode. What is left is in the
cockpit's own software, out of the MMI's reach. Drawing over it is not
possible either: the cockpit draws the label on top of our video.
