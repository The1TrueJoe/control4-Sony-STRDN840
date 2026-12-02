# control4-Sony-STRDN840

Control4 DriverWorks driver for the Sony STR-DN840 AV receiver, over the
network, an IR emitter, or both (the **Control Method** property). On the
network it talks to the receiver's own UPnP/DLNA services and Sony's IRCC
IR-over-IP service; over IR it sends the same remote's codes out of a
controller IR port.

| Control Method | Needs | Power | Inputs | Volume/mute | Feedback |
|---|---|---|---|---|---|
| Network (default) | IP address | toggle after a status check | stepped, closed-loop | discrete, pushed back | power, input, volume, mute |
| IR | emitter on **IR Sensor** | toggle against the last state it set | discrete for BD, DVD, GAME, SAT/CATV, VIDEO, TV, SA-CD/CD, Tuner; others anchor on the nearest of those and step | up/down and held ramps, discrete mute; no exact level | none (assumed) |
| Network + IR | both | IR toggle after a network status check (works from full standby) | discrete by IR where there's a button, else stepped over the network | network | as Network |

See [PROTOCOL.md](PROTOCOL.md) for the full reverse-engineered protocol
reference (endpoints, SOAP bodies, IRCC codes, open questions).

## What works

| Feature | Mechanism | Auth required |
|---|---|---|
| Volume get/set | `RenderingControl` SOAP (`GetVolume`/`SetVolume`) | No |
| Mute get/set | `RenderingControl` SOAP (`GetMute`/`SetMute`) | No |
| Volume/mute change notifications | **UPnP GENA eventing** (push, not polled) | No |
| Power status | **UPnP `AVTransport` `GetPositionInfo`** (empty = standby) | No |
| Power on/off | toggle (IRCC, or IR in Network + IR) after a status check | No |
| Input switching | `IRCC` `STR_FunctionPlus`/`Minus` stepping (closed-loop) | No |
| Current input name | **UPnP `AVTransport` `GetPositionInfo`** | No |

Volume and mute are discrete/direct (a single SOAP call sets the exact level),
not button-mashing. Power and input have no discrete "set" command on this
receiver -- power is a toggle, and input is a cyclic step. Discrete input
selection is genuinely impossible over the network here: the receiver's IRCC
service rejects discrete input codes (UPnP error 802, tested live) and the
newer binary control protocol that would allow it (TCP 33335) doesn't exist on
this generation. So input is stepped -- but *reliably*:

- **Current input is read from the receiver's own `AVTransport` service**
  (unauthenticated, no pairing, no CERS). This replaced an earlier dead end
  where current input was supposed to come from CERS `getStatus`, which
  returns an empty body on this firmware.
- **Stepping is closed-loop**: before switching, the driver reads the actual
  current input, so it always knows where it's starting -- even if you changed
  the input on the physical remote.
- **It takes the shorter way round** the 13-input ring: e.g. BD to the last
  input is one step backwards (wrap), not twelve forwards.

CERS registration also works now (the fix was a `TVSideView:<mac>` device-id
prefix), but it's no longer needed for anything the driver does -- AVTransport
made it redundant. See PROTOCOL.md "Input control" for the full investigation.

## Efficiency

Volume and mute do **not** poll. The driver subscribes once to the
receiver's built-in UPnP eventing (GENA) on `RenderingControl` and gets a
push notification the instant either changes -- from this driver, the
physical remote, or any other app -- confirmed live with a real captured
payload (see PROTOCOL.md ยง3.5). The subscription is renewed roughly every 4
minutes (the receiver grants a fixed 300s lease, confirmed live), not
polled. Only power and input are polled at all, because neither IRCC nor
CERS has any eventing mechanism -- default every 30s, configurable, and
skipped entirely if the receiver isn't reachable. Everything uses Control4's
built-in `C4:url()` HTTP client and `C4:CreateServer()` socket APIs rather
than any custom networking.

## Setup

1. Build the package (or download the release artifact -- see **Building**).
2. Copy `sony_strdn840.c4z` to Composer Pro's driver folder and add it to the
   room with the receiver.
3. Pick **Control Method**. For Network or Network + IR set **Receiver IP
   Address** (use a DHCP reservation); for IR or Network + IR connect a
   controller IR output to **IR Sensor**.
4. *(Optional, enables input-name reporting)*: on the receiver, switch to
   the **HOME NETWORK** input, open the **Options** menu, and enable pairing
   of a new device. Then run the **Register with Receiver** action in
   Composer Pro within a few seconds. Input switching functions fine without
   this step either way.
5. On the receiver, turn on **Network Standby** (System Settings) if you want
   the driver to be able to power it on from a fully-off state over the
   network -- otherwise its network interface powers down with the amp and
   nothing will reach it until it's turned on locally. This is unconfirmed
   with a live test as of this writing; see PROTOCOL.md.

## Properties

| Property | Purpose |
|---|---|
| Control Method | Network, IR, or Network + IR (see the table above). |
| Receiver IP Address | Required unless Control Method is IR. |
| CERS Device Name / CERS Device ID | Identity used for CERS pairing. |
| Registration Status / Power Status / Current Input | Read-only diagnostics. |
| Status Poll Interval (Seconds) | Power/input poll rate; volume/mute aren't polled at all (see Efficiency). |
| Debug Mode | Logs every HTTP call and `ReceivedFromProxy` param table. |

HTTP/CERS ports are fixed constants in the driver source (`8080`/`50001`) --
not properties -- since they never change for this hardware. Fewer things to
configure.

## Building

`build.sh` concatenates `driver/src/*.lua` into `driver/driver.lua`, stamps
`driver/driver.xml` with the build date/version, and packages
`sony_strdn840.c4z` via [snap-one/drivers-driverpackager](https://github.com/snap-one/drivers-driverpackager).

```bash
./build.sh
```

Requires Python 3, `luac`, and `git` (the packager is cloned on first run).
GitHub Actions (`.github/workflows/build.yml`) does the same on every push and
attaches the `.c4z` to GitHub releases.

## IR codes

`scripts/gen_ircodes.py` holds one table of Sony SIRC values (device,
command, bit length) and generates both the `<irsection>` in `driver.xml` and
`driver/src/01b_ircodes.lua`. IRCC codes are the same SIRC values in a base64
wrapper, so the table also matches every IRCC code the driver sends. The
generated Pronto patterns decode to the same bits as the legacy driver's
learned ones. Edit the table, run the script, commit both outputs.

## Testing

`test/live_test.py` runs the built-in driver against a real receiver in
[control4-test-harness](https://github.com/The1TrueJoe/control4-test-harness)'s
mock Director: status, GENA push, source selection and teardown. Button
presses are recorded rather than sent unless you pass `--send-ircc`.

```bash
pip install lupa cryptography
python3 test/live_test.py --harness ../control4-test-harness --ip <receiver> --me <this computer's LAN address>
```

## Known limitations / open questions

- Power status can't come from `X_GetStatus`: it answers `801` on and in
  standby. The driver reads AVTransport instead (standby = no source), so
  sitting idle on HOME NETWORK also reads as off.
- **CERS registration now works** -- root cause was a `deviceId` prefix
  mismatch (see "What works" above). `Current Input` reporting is still not
  reliable, though: `ParseCersCurrentInput` (`driver/src/06_cers.lua`) is a
  best-guess schema from a different Sony product's sniffed traffic, not yet
  confirmed against this receiver's actual `getStatus` response body. The
  driver now logs that raw body once, unconditionally, the moment
  registration is first confirmed, specifically to fix this against real
  data. See PROTOCOL.md "Open questions" for the evidence trail.
- **Deleting the driver from a Composer project crashed Director.** Four
  causes fixed so far; the last two (no new requests during teardown, and
  cancelling requests already in flight) are checked in the harness but not
  yet against real Director. See PROTOCOL.md "Open questions".
- Input switching works regardless of CERS state -- `driver/src/05_ircc.lua`'s
  `StepToInput` assumes `BD` (this receiver's documented default input) as
  the starting point the first time it's asked to switch after driver
  startup, then tracks accurately from there.
- Director sends `SET_INPUT` as `INPUT`/`OUTPUT` (confirmed live), and takes
  `INPUT_OUTPUT_CHANGED` back with the same keys. Room-level volume and mute
  read back correctly; the receiver proxy's own per-output volume variables
  stay 0, cause unknown.
- Surround mode is not implemented, only a Pure Direct toggle.
- GENA eventing works end to end through the driver's own parser
  (`test/live_test.py`); it had been silently dropping every notification
  because the receiver sends `CONTENT-LENGTH` in capitals. Renewal inside a
  real Composer project is still untested.

See [PROTOCOL.md](PROTOCOL.md) for details on all of the above.

## Connections / capabilities

`driver.xml`'s `<connections>` and `<capabilities>` blocks are ported
directly from [`receiver_Sony_DN840.c4i`](receiver_Sony_DN840.c4i), a working
legacy IR-based Control4 driver for this exact receiver -- same inputs, same
connection type/binding-ID/class conventions (an input can be wired HDMI or
composite depending on install, hence multiple `<class>` entries on some;
paired video+audio connections; a Room-facing end-point per output;
an explicit proxy connection), adapted to the current DriverWorks XML schema.
**IR Sensor** (id 1, `IR_OUT`) has the same id as the legacy driver's, so
replacing that driver with this one keeps the emitter wiring.
USB/HOME NETWORK/SEN aren't exposed as connections (not in the source `.c4i`
either) but are still accounted for in `INPUT_ORDER`
(`driver/src/01_globals.lua`) since the receiver's physical input-cycling
button steps through them regardless.
