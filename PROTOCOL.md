# Sony STR-DN840 Network Control Protocol

Reverse-engineered reference for the Control4 driver in this repo. All endpoints
confirmed live against a real STR-DN840 (firmware `mv="1.00"`, `KnOS/3.2 UPnP/1.0 DMP/3.5`).

No authentication is required for UPnP/SOAP calls (RenderingControl, IRCC). Only
the Sony CERS API requires registration.

## Discovery

`GET http://<receiver>:8080/description.xml` — full UPnP device description.
Advertises `av:X_CERS_ActionList_URL` (CERS) and `av:X_IRCC_DeviceInfo` (IRCC),
plus standard UPnP MediaRenderer services.

Service control URLs (from `description.xml`, do **not** guess these — they are
non-obvious, e.g. IRCC's control URL is `/upnp/control/IRCC`, not `/IRCC`):

| Service | SCPD | Control URL |
|---|---|---|
| RenderingControl | `/RenderingControl/desc.xml` | `/RenderingControl/ctrl` |
| AVTransport | `/AVTransport/desc.xml` | `/AVTransport/ctrl` |
| ConnectionManager | `/ConnectionManager/desc.xml` | `/ConnectionManager/ctrl` |
| Party (Sony) | `/Party_scpd.xml` | `/Party_Control` |
| IRCC (Sony) | `/IRCCSCPD.xml` | `/upnp/control/IRCC` |

CERS action list: `GET http://<receiver>:50001/cers/ActionList.xml`.

Confirmed **not** present on this model: Sony "Simple IP Control" (TCP port
33335, used on newer STR/BDV models). This receiver predates that protocol.

## 1. Volume / Mute — RenderingControl (no auth, confirmed working)

Standard UPnP AV SOAP calls, channel is always `Master`, `InstanceID` is always `0`.
Volume range 0–100 (this is the receiver's native volume scale, not dB).

```
POST http://<receiver>:8080/RenderingControl/ctrl
SOAPAction: "urn:schemas-upnp-org:service:RenderingControl:1#GetVolume"
Content-Type: text/xml; charset=utf-8

<?xml version="1.0"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
<s:Body><u:GetVolume xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1">
<InstanceID>0</InstanceID><Channel>Master</Channel>
</u:GetVolume></s:Body></s:Envelope>
```

Response: `<CurrentVolume>24</CurrentVolume>` (confirmed live).

Actions available: `GetVolume`, `SetVolume` (arg `DesiredVolume`), `GetMute`,
`SetMute` (arg `DesiredMute`, boolean). `ListPresets`/`SelectPreset` also exist
(only preset is `FactoryDefaults`) but aren't used by the driver.

## 2. Power / generic status — IRCC `X_GetStatus` (no auth, confirmed working)

```
POST http://<receiver>:8080/upnp/control/IRCC
SOAPAction: "urn:schemas-sony-com:service:IRCC:1#X_GetStatus"
Content-Type: text/xml; charset=utf-8

<?xml version="1.0"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
<s:Body><u:X_GetStatus xmlns:u="urn:schemas-sony-com:service:IRCC:1">
<CategoryCode>AAMAAAEQ</CategoryCode>
</u:X_GetStatus></s:Body></s:Envelope>
```

`CategoryCode` is taken from `description.xml`'s
`X_IRCC_CategoryList/X_IRCC_Category/X_CategoryInfo` (this receiver only
advertises one category: `AAMAAAEQ`).

Response while receiver was on (confirmed live): `<CurrentStatus>801</CurrentStatus>`.
The SCPD's `allowedValueList` for `CurrentStatus` is `{0, 801, 804, 805, 806}` —
meaning is **not yet confirmed for OFF/standby**. Driver currently treats `801`
as ON and anything else as OFF; this needs to be verified empirically by
polling while the receiver is powered off from the front panel/remote (see
README "Open questions").

## 3. IR-over-IP command send — IRCC `X_SendIRCC` (no auth, confirmed working)

Same control URL/action name as above, `X_SendIRCC`:

```xml
<s:Body><u:X_SendIRCC xmlns:u="urn:schemas-sony-com:service:IRCC:1">
<IRCCCode>AAAAAgAAADAAAAAVAQ==</IRCCCode>
</u:X_SendIRCC></s:Body>
```

This sends the same codes as the physical remote. There is no discrete
power-on/off command — `str_powermain` below is a **toggle**. There is no
discrete "select input" command either — inputs are cycled with
`STR_FunctionPlus`/`STR_FunctionMinus`, which is why the driver needs to know
the current input (via CERS `getStatus`, see below) to compute how many
presses and in which direction.

Confirmed working IRCC codes (credit: [balert/Sony-STR-DN840-Remote-Python](https://github.com/balert/Sony-STR-DN840-Remote-Python)):

```
str_powermain      AAAAAgAAADAAAAAVAQ==   (toggle power)
mute               AAAAAgAAADAAAAAUAQ==   (toggle mute)
muteon             AAAAAwAADRAAAAAgAQ==
muteoff            AAAAAwAADRAAAAAhAQ==
confirm            AAAAAgAAADAAAAAMAQ==
home               AAAAAgAAADAAAABTAQ==
display            AAAAAgAAADAAAABLAQ==
return             AAAAAwAAARAAAAB9AQ==
options            AAAAAwAAARAAAABzAQ==
str_functionplus   AAAAAgAAALAAAABpAQ==   (cycle input forward)
str_functionminus  AAAAAgAAALAAAABqAQ==   (cycle input backward)
play               AAAAAwAAARAAAAAyAQ==
pause              AAAAAwAAARAAAAA5AQ==
stop               AAAAAwAAARAAAAA4AQ==
next               AAAAAwAAARAAAAAxAQ==
prev               AAAAAwAAARAAAAAwAQ==
str_shuffle        AAAAAwAAARAAAAAqAQ==
str_repeat         AAAAAwAAARAAAAAsAQ==
str_ff             AAAAAwAAARAAAAA0AQ==
str_fr             AAAAAwAAARAAAAAzAQ==
volumeup           AAAAAgAAADAAAAASAQ==
volumedown         AAAAAgAAADAAAAATAQ==
up                 AAAAAgAAALAAAAB4AQ==
down               AAAAAgAAALAAAAB5AQ==
left               AAAAAgAAALAAAAB6AQ==
right              AAAAAgAAALAAAAB7AQ==
num0..num9         AAAAAgAAADAAAAAJAQ== ... (see driver source)
str_puredirect     AAAAAwAABRAAAAB5AQ==
```

(Volume up/down IRCC codes exist but the driver prefers RenderingControl
`SetVolume` for discrete level control — it's a single SOAP call instead of N
button presses.)

## 3.5 GENA eventing — volume/mute push notifications (no auth, confirmed working)

RenderingControl supports standard UPnP eventing (GENA). The driver subscribes
once instead of polling volume/mute; the receiver pushes a `NOTIFY` the
instant either changes (from this driver, the physical remote, or any other
controller). Confirmed live end-to-end, including a captured real payload.

**Subscribe:**

```
SUBSCRIBE /RenderingControl/evt HTTP/1.1
Host: <receiver>:8080
CALLBACK: <http://<callback-host>:<callback-port>/notify>
NT: upnp:event
TIMEOUT: Second-1800
```

Response (confirmed live):

```
HTTP/1.1 200 OK
SID: uuid:e92c950d-df87-133e-9e00-448853945072
TIMEOUT: Second-300
```

**Important, confirmed live:** the receiver ignores the requested `TIMEOUT`
and always grants exactly **300 seconds (5 min)**, no matter what's asked
for. The driver renews at `TIMEOUT - 60s` (see
`GENA_RENEW_MARGIN_SEC` in `driver/src/01_globals.lua`), i.e. roughly every 4
minutes. That's still a large reduction vs. polling volume/mute every few
seconds, and updates arrive instantly rather than up to a poll-interval late.

**Renew:** same request, `SID` header instead of `CALLBACK`/`NT`.

**Unsubscribe:** `UNSUBSCRIBE /RenderingControl/evt` with `SID` header.
Confirmed live that this receiver replies `412 Precondition Failed` to a
same-session `UNSUBSCRIBE` even with the exact SID just granted — cause
unknown (possibly wants different header casing, or doesn't support explicit
unsubscribe at all). Harmless: the driver treats this as best-effort and the
subscription expires naturally within 5 minutes regardless. Don't rely on
`UNSUBSCRIBE` actually working on this model.

**NOTIFY payload** (confirmed live, exact captured body from a real volume
change — the `<LastChange>` element's content is XML-entity-double-escaped):

```
NOTIFY /notify HTTP/1.1
HOST: <callback-host>:<callback-port>
CONTENT-TYPE: text/xml;charset="utf-8"
CONTENT-LENGTH: 526
NT: upnp:event
NTS: upnp:propchange
SID: uuid:...
SEQ: 0

<?xml version="1.0"?>
<e:propertyset xmlns:e="urn:schemas-upnp-org:event-1-0">
  <e:property>
    <LastChange>&lt;Event xmlns=&quot;urn:schemas-upnp-org:metadata-1-0/RCS/&quot;&gt;
  &lt;InstanceID val=&quot;0&quot;&gt;
    &lt;PresetNameList val=&quot;FactoryDefaults, InstallationDefaults&quot;/&gt;
    &lt;Mute channel=&quot;Master&quot; val=&quot;0&quot;/&gt;
    &lt;Volume channel=&quot;Master&quot; val=&quot;40&quot;/&gt;
  &lt;/InstanceID&gt;
&lt;/Event&gt;</LastChange>
  </e:property>
</e:propertyset>
```

Note: `SEQ: 0` is always sent immediately on a successful `SUBSCRIBE`, showing
whatever the state was *at subscribe time* — not necessarily a real change.
Genuine change events arrive as `SEQ: 1, 2, 3...` on separate connections as
they happen. The driver's callback server (`C4:CreateServer`, see
`driver/src/08_gena.lua`) must accept multiple connections over the
subscription's lifetime, not just one.

The driver's local callback listener is a raw `C4:CreateServer` TCP socket
(not a full HTTP server), so it does minimal hand-rolled HTTP parsing:
buffer until `\r\n\r\n`, read `Content-Length`, wait for the full body, reply
`200 OK`, done.

## 4. CERS — current input name (requires registration)

CERS (Sony's proprietary "Media Remote"/"TV SideView" protocol) runs on port
50001. Endpoints per `ActionList.xml`: `register`, `getSystemInformation`,
`getRemoteCommandList`, `getStatus`, `getText`, `sendText`.

### 4.1 Unauthenticated endpoints (confirmed live, no registration needed)

`getSystemInformation` works with **zero authentication** — no
`X-CERS-DEVICE-ID` header needed at all:

```
GET http://<receiver>:50001/cers/getSystemInformation
```

Confirmed live response (this is the receiver's own authoritative answer,
not a guess):

```xml
<systemInformation>
  <name>STR</name>
  <generation>2013</generation>
  <remoteType bundled="true">RM-AAU170</remoteType>
  <actionHeader name="CERS-DEVICE-ID" />
  <supportSource>
    <source>BD</source><source>DVD</source><source>GAME</source>
    <source>SAT/CATV</source><source>VIDEO</source><source>TV</source>
    <source>SA-CD/CD</source><source>TUNER</source><source>USB</source>
    <source>AirPlay</source><source>HOME NETWORK</source><source>SEN</source>
    <source>BLUETOOTH</source>
  </supportSource>
  <supportFunction><function name="Notification" /></supportFunction>
</systemInformation>
```

This **corrects an earlier wrong assumption** (based on a third-party
script): there is one `TUNER` input, not separate `FM TUNER`/`AM TUNER`
entries — AM/FM band is a toggle within that one input, not a separate
`STR_FunctionPlus`/`Minus` cycle stop. It also reveals two sources that
weren't in any reference script at all: `AirPlay` and `BLUETOOTH`. The driver
uses this corrected 13-source list (`INPUT_ORDER` in `driver/src/01_globals.lua`).
The cycle *order* for `BD`..`SEN` is still the third-party-confirmed one
(empirical `scanStatus()` sweep); `AirPlay`/`BLUETOOTH`'s position in that
cycle (if any — they may only be reachable via app/menu selection, not the
physical input-cycle button) is unconfirmed, so they're appended at the end
as a best guess.

`getRemoteCommandList` (which would give the receiver's own authoritative
IRCC code list — useful, since the volume up/down codes from the third-party
script turned out not to work, see §3) **does** require registration
(confirmed live: `403` unauthenticated).

### 4.2 Registration is not a request/response call

This was the source of every past registration failure. Confirmed against
a real packet-sniffed Sony Media Remote session
([chr15m/media-remote SNIFF.md](https://github.com/chr15m/media-remote/blob/master/SNIFF.md))
and against this receiver's own manual:

- On the receiver: **Settings → Home Network → TV SideView Device
  Registration → Start Registration**. This opens a **30-second window**
  during which it'll accept a `register` call; it exits registration mode if
  nothing arrives in that window (confirmed in the STR-DN840's official
  operating manual, via ManualsLib).
- The client sends the `register` GET **during** that window.
- The receiver then shows a confirmation prompt **on its own screen** — a
  human has to accept it there (front panel / receiver's own remote).
- **The HTTP call itself normally gets no response at all, ever.** Per the
  sniffed session: *"No apparent response but the TV shows a popup asking
  the user to click to authenticate."* A timeout on this call is the
  expected, normal outcome — not evidence of failure.
- The only reliable way to know registration actually succeeded is to make
  a *separate*, later authenticated call (e.g. `getStatus`) and see if it now
  returns `200` instead of `403`.

This means: repeatedly retrying the `register` call itself (e.g. in a tight
loop) is actively counterproductive — each new call likely re-triggers/resets
the on-screen confirmation prompt before a human has any real chance to see
and accept it. Send it once per attempt, then check `getStatus` afterward
(the driver's status poll does this automatically — see
`driver/src/06_cers.lua` / `09_polling.lua`, which treat `CERS_REGISTERED` as
self-healing rather than trusting the register() call's own response).

```
GET http://<receiver>:50001/cers/register?name=<name>&registrationType=initial&deviceId=<urlencoded id>
X-CERS-DEVICE-ID: <same id>
X-CERS-DEVICE-INFO: <any string>
Connection: close
```

Note this receiver's `ActionList.xml` advertises `mode="1"` for the
`register` action; the sniffed TV session's `ActionList.xml` showed
`mode="2"`. The meaning of this `mode` attribute (possibly a different
confirmation-UX variant) is not confirmed.

Once registered, status can be polled (same `X-CERS-DEVICE-ID` header must be
sent on every subsequent call):

```
GET http://<receiver>:50001/cers/getStatus
X-CERS-DEVICE-ID: <id used at registration>
X-CERS-DEVICE-INFO: <any string>
Connection: close
```

The sniffed session's `getStatus` response (from a TV, not this receiver, but
same protocol family) has this shape:

```xml
<statusList>
  <status name="viewing">
    <statusItem field="source" value="Net" />
    <statusItem field="title" value="Shameless Series 4 Episode 3" />
    ...
  </status>
</statusList>
```

The driver's parser (`ParseCersCurrentInput` in `driver/src/06_cers.lua`)
looks for `<statusItem field="source" value="...">` first, matching this
confirmed real schema, falling back to the balert reference driver's
positional hack (`r.text.split("=")[3].split('"')[1]`) if that shape isn't
what this receiver actually returns — still not confirmed against a real
response from *this* receiver specifically, since registration hasn't
succeeded yet as of this writing.

Confirmed **input list** (§4.1) and empirically confirmed **cycle order** for
the first 11 (this is the order `STR_FunctionPlus`/`STR_FunctionMinus` step
through — confirmed by the reference repo's `scanStatus()` sweep):

```
BD, DVD, GAME, SAT/CATV, VIDEO, TV, SA-CD/CD, TUNER, USB, HOME NETWORK, SEN, AirPlay, BLUETOOTH
```

## 5. Network wake / standby

There is no Wake-on-LAN advertised by this device model in any of the above
services, and IR/HDMI-CEC are explicitly out of scope for this project. Two
network paths for power-on exist, in order of preference:

1. **`str_powermain` IRCC toggle over HTTP**, sent while the receiver is in
   standby. This only works if the receiver's own **Network Standby** setting
   is turned on (`Settings > System Settings` on the receiver) — otherwise the
   network interface itself powers down with the amp and nothing will reach
   port 8080 at all. **Needs to be confirmed** by powering the receiver off
   and re-querying `description.xml`/`RenderingControl` (see README).
2. **`C4:SendWOL(mac, port)`** — Control4's DriverWorks has a built-in WOL
   primitive. Included as a best-effort fallback property (MAC address), but
   Sony's own "Network Standby" is very unlikely to be implemented as WOL
   specifically (it's a proprietary keep-alive, not a sleep state the NIC
   wakes from via magic packet) — this is speculative and may do nothing.

## 6. Control4 discovery binding — tried, reverted

`GetDiscoveryInfo()` in Control4's DriverWorks API documents that Director
runs a generic UPnP/SSDP listener in addition to its own SDDP, and surfaces
discovered UPnP devices the same way as SDDP ones in Composer Pro's
Connections/Network page. A Network connection (type `TCP`, port `8080`) was
added as a drag-and-drop target for this, with `driver.lua` resolving the
address via `C4:GetBindingAddress()`.

**Confirmed not working in practice** — the receiver's entry didn't show up
usably in Composer's Network Connections page. Reverted back to a plain
**Receiver IP Address** property (static IP / DHCP reservation). Not
revisiting unless something changes on the Control4 side.

## 7. Multi-proxy driver structure — a real bug that broke a live project

When splitting Tuner and the two streaming sources out into their own
proxies (§ receiver proxy is no longer the only one in this driver), the
first attempt declared `<proxies qty="4"><proxy>receiver</proxy>
<proxy>tuner</proxy><proxy>mediaplayer</proxy><proxy>mediaplayer</proxy>
</proxies>` with no attributes at all, then separately added
`<connection proxybindingid="5001">` (etc.) elements elsewhere in
`<connections>` to (wrongly) try to assign binding IDs. **This is not how
proxy binding IDs are declared.** Per Control4's own
`docs-driverworks-xml` reference, the binding ID goes directly on the
`<proxy>` tag itself:

```xml
<proxies qty="1">
    <proxy proxybindingid="5001" name="Control4 TV" primary="True">tv</proxy>
</proxies>
```

With 4 unlabeled `<proxy>` tags (two of them identically `mediaplayer`),
Composer had no defined, unambiguous binding ID for any of them and was left
to guess — this is what caused a live Composer project to report a proxy as
unbound and become corrupted. Fixed by putting `proxybindingid`/`name`
directly on each `<proxy>` tag, matching the IDs used throughout
`driver/src/*.lua` (5001 receiver, 5002 tuner, 5003 AirPlay, 5004 Bluetooth).
The four placeholder `<connection>` entries representing each proxy in the
graph (hidden, hard type 2) do **not** also carry `proxybindingid` --
they don't need to reference themselves, only other connections that belong
to a *different* proxy (e.g. the Tuner's AM/FM antenna connections use
`proxybindingid="5002"` to mark them as the Tuner's, not the receiver's).

### 7.1 Second corruption: `primary="True"` inverted the proxy hierarchy

The first fix above still added `primary="True"` on the receiver `<proxy>`
tag (copied from the single-proxy doc example, which trivially has one
"primary" proxy). Live result: the Receiver ended up nested as a sub-proxy
*under* Tuner in Composer — backwards.

Root cause, confirmed against `docs-driverworks-fundamentals`
(`8_proxies_and_proxy_types/_1-SINGLEANDMULTIPROXIES.md`), which documents
this **exact** scenario (Control4's own words: *"The example ... comes from
one of the receiver drivers that Control4 publishes"*):

```xml
<proxies>
   <proxy proxybindingid="5001">receiver</proxy>
   <proxy proxybindingid="5002">tuner</proxy>
   <proxy proxybindingid="5003">tunerXM</proxy>
   <proxy proxybindingid="5004">dvd</proxy>
   <proxy proxybindingid="5005">tunerXM</proxy>
 </proxies>
```

**No `primary` attribute anywhere**, in this or any other official example
(single- or multi-proxy). It's a real, documented attribute (`_32-proxy.md`
in `docs-driverworks-xml`: *"Indicates if the proxy is the primary proxy
used by the driver"*), but every real example that actually shows it is a
single-proxy case where it's a no-op (there's only one proxy to be primary).
Adding it explicitly in a multi-proxy driver is undocumented territory and,
empirically, broke the hierarchy. Removed entirely — proxy order in
`<proxies>` (receiver first) is what the official multi-proxy examples rely
on instead.

Every connection ID in the current `driver.xml` has been programmatically
checked against the documented binding ID ranges
(`11_connections/_1-OVERVIEW.md`: Video Inputs 1000-1099, Video Outputs
2000-2999, Audio Inputs 3000-3099, Audio Outputs 4000-4999, Proxy Bindings
5000-5999, Room Bindings 7000-7999) and all 20 connections match their
declared `<type>` correctly.

**Still an open gap:** the `<capabilities>` block only carries Receiver-proxy
tags (`has_discrete_volume_control`, etc.). Tuner and the two MediaPlayer
proxies have no capability tags of their own -- unclear from available docs
whether a shared `<capabilities>` block is meant to carry tags for every
proxy type at once (tag names don't collide between proxy types, so it's
plausible) or whether these proxies just fall back to Control4 defaults
without them.

### 7.2 Real reference driver (Denon AVR-X2100W) — two more concrete fixes

The user supplied `receiver_Denon_AVR-X2100W_serial_ip.c4i`, a real
**certified** (level 1) production Control4 driver with the exact same
Receiver + Tuner + multiple streaming-source-proxy structure. Diffing it
against ours surfaced two more real, confirmed issues (not guesses this
time -- read directly off a shipping certified driver):

1. **Proxy type typo:** the real driver uses `media_player` (with
   underscore) as the proxy type string. Ours had `mediaplayer` (no
   underscore) -- not a real Control4 proxy type at all. Fixed on both
   `<proxy>` declarations and the matching `MEDIA_PLAYER` connection class
   (also underscored).

2. **Missing required audio path, and not just for media_player proxies:**
   every non-receiver proxy in the Denon driver -- Tuner *and* every
   media_player (iPod/USB, Favorites, Internet Radio, Media Server, Flickr,
   Pandora, SiriusXM, Bluetooth) -- has an explicit hidden connection pair,
   literally named `"<Proxy Name> Proxy Output To RECEIVER [REQUIRED]"`,
   using a shared `idautobind` value plus `<autobind>true</autobind>` on the
   class, e.g.:

   ```xml
   <connection proxybindingid="5040">
     <id>4040</id>
     <connectionname>iPod/USB Proxy Output To RECEIVER [REQUIRED]</connectionname>
     <type>6</type><consumer>false</consumer><audiosource>true</audiosource>
     <idautobind>4040</idautobind><hidden>true</hidden>
     <classes><class><classname>STEREO</classname><autobind>true</autobind></class></classes>
   </connection>
   <connection proxybindingid="5001">
     <id>3040</id>
     <connectionname>iPod/USB</connectionname>
     <type>6</type><consumer>true</consumer>
     <idautobind>4040</idautobind><hidden>true</hidden>
     <classes><class><classname>STEREO</classname><autobind>true</autobind></class></classes>
   </connection>
   ```

   Without this pair, a proxy's audio has **no defined path into the
   receiver's amplifier at all** -- not a cosmetic gap, a real functional
   one. Our driver had zero connections for Tuner/AirPlay/Bluetooth beyond
   their own self-referencing hidden proxy connection, meaning none of their
   audio could actually reach the room. Added matching pairs for all three
   (`4002`/`3009` Tuner, `4003`/`3010` AirPlay, `4004`/`3011` Bluetooth) --
   video omitted since none of the three carry video on this receiver.
   `audio_consumer_count` bumped 4 → 7 to include the three new hidden
   receiver-side inputs.

Also brought the Room Selection connection in line with the real pattern:
the Denon uses **one** type-7 connection per zone carrying
`AUDIO_SELECTION` + `AUDIO_VOLUME` + `VIDEO_SELECTION` together (not split
video-only/audio-only connections like we had), and its audio output
connection carries both `STEREO` and `SPEAKER` classes. Matched both.

All 25 connections (previously 20) re-verified programmatically against the
documented binding-ID ranges after these additions -- no range mismatches,
no duplicate IDs.

**Not yet re-verified against a live Composer project** since these fixes
were made in response to a live corruption report -- if a project was
already corrupted by an earlier version, removing the driver from the
project and re-adding this fixed version fresh is safer than trying to
update in place.

## Verified so far (via a local Lua test harness that shells real HTTP calls
## to the live receiver through the actual driver.lua code — see
## `driver/src/*` — not just curl one-offs)

- Volume/mute: `GetVolume`/`SetVolume`/`GetMute`/`SetMute`, `SET_VOLUME_LEVEL`,
  `PULSE_VOL_UP/DOWN` all confirmed working end-to-end, including the
  before/after value actually changing on the receiver.
- Power status read (`X_GetStatus`) confirmed working.
- `ReceivedFromProxy` `SET_INPUT` parameter parsing confirmed robust to both
  `"Input Binding ID"` and `INPUT_BINDING_ID` key spellings.
- `getSystemInformation` confirmed unauthenticated, giving the authoritative
  input list (§4.1).

## Input control: what the network actually allows (settled)

Extensive live testing this round settled *why* input switching has to be
cyclic on this receiver. All three ways to get discrete input control over the
network were tried against the real unit and eliminated:

1. **Sony binary "PC control" protocol (TCP 33335).** This is the good one:
   discrete per-input commands *and* a persistent socket the receiver pushes
   source/volume/mute/power feedback on. It exists on the STR-DN860 (2014) and
   later (`aschaeffer/sony-av-indicator`). **The DN840 does not have it** -- a
   full TCP port scan shows only 80, 1900, 8080, 50001 open; 33335 is refused
   (`ECONNREFUSED`). It was added the generation after this one.
2. **Discrete input codes over IRCC (the network IR service, port 8080).**
   The legacy IR driver (`receiver_Sony_DN840.c4i`) does carry discrete input
   IR codes, so the *hardware* accepts discrete selection over real IR. Those
   patterns were decoded (Pronto to SIRC; the decoder was validated by
   round-tripping VolumeUp/Down/Mute/Power against the known base64 codes and
   matching exactly) and re-encoded as IRCC. Fired at the live receiver, every
   one is **rejected with SOAP fault UPnP error 802** (invalid action), while
   a known code like VolumeUp returns 200 from the same test harness. The
   receiver's IRCC service exposes a *smaller* command table than its IR
   receiver, and discrete input selection is not in it -- only
   `STR_FunctionPlus`/`Minus` stepping is.
3. **`getRemoteCommandList`** would enumerate exactly which IRCC codes the
   service does accept, but it times out when registered (see below), so it
   cannot currently confirm #2 from the receiver's own mouth. #2 is already
   settled by direct 802 rejections regardless.

Conclusion: **cyclic stepping is the only network input method on this
hardware.** This is now proven, not assumed. Discrete `SET_INPUT` from
Control4 is still correct at the driver interface (`has_discrete_input_select`)
-- `StepToInput` translates it into the right number of steps -- but doing so
reliably depends on knowing the current input, which is the CERS problem
below.

## Open questions / needs live testing

- [x] **Composer's input selector was greyed out, and 13 connections had no
      owning proxy.** Two separate structural defects, both found by diffing
      our `driver.xml` against the two reference drivers rather than by
      guessing:
  1. **Missing `has_discrete_input_select`.** Both references declare it
     true (legacy `receiver_Sony_DN840.c4i` and the certified Denon
     AVR-X2100W); we declared neither it nor `has_toad_input_select`, and
     without it Composer greys out the input selector entirely. It describes
     the *driver's* interface, not the hardware's: Control4 sends one
     discrete `SET_INPUT` and `StepToInput` converts it into the right number
     of `STR_FunctionPlus`/`Minus` presses.
  2. **Orphaned connections.** In a multi-proxy driver every non-`type=2`
     connection must name its owning proxy via a `proxybindingid` attribute.
     Verified empirically both ways: the single-proxy legacy Sony c4i has 16
     connections and *zero* `proxybindingid` attributes on them (with one
     proxy there is nothing to disambiguate), while the 10-proxy Denon has
     115 occurrences, i.e. one on every single non-`type=2` connection. Ours
     had them only on the Tuner antennas and the autobind pairs; the
     receiver's own 6 video inputs, 4 audio inputs, 2 outputs and Room
     Selection (13 total) declared no owner at all, so nothing was actually
     attached to the receiver proxy. Now all 13 carry
     `proxybindingid="5001"`.
  - Also aligned to the Denon reference while in here: the four `type=2`
    proxy connections are no longer marked `<hidden>true</hidden>` (the
    reference leaves them visible) and are listed first in `<connections>`.
    The `idautobind` pairs were checked field-by-field against the Denon's
    and were already correct; they were not changed.
  - Graph now validates clean: no duplicate connection ids, `qty` matches the
    proxy count, every `proxybindingid` resolves to a declared proxy, and
    every declared proxy has exactly one `type=2` connection.
- [x] **Current input now comes from AVTransport, not CERS -- unauthenticated,
      and it actually works.** This retires the entire CERS getStatus saga
      (empty body, registration, 403s). The receiver's own AVTransport service
      (`urn:schemas-upnp-org:service:AVTransport:1` on port 8080, the same
      endpoint as RenderingControl/IRCC, no auth, no registration) reports the
      current input directly. One `GetPositionInfo` gives:
      * `<TrackURI>` -- a stable per-source URI: `file://FM`, `file://AM`,
        `file://USB`, `file://BT`, `file://MusicServices` (= SEN), empty for
        idle HOME NETWORK, and `file://AudioIn` for any physical HDMI/analog
        input.
      * `<TrackMetaData>` (escaped) -- its `<dc:title>` names the specific
        physical input (TV/BD/DVD/GAME/SAT-CATV/VIDEO/SA-CD-CD) when the URI is
        the shared `file://AudioIn`.
      Verified live end-to-end: stepping the receiver and re-reading
      GetPositionInfo tracked the input exactly (TV -> SA-CD/CD -> FM ...). The
      driver polls this (`driver/src/04b_avtransport.lua`,
      `09_polling.lua`) to keep `Current Input` and `LAST_KNOWN_INPUT`
      accurate, including changes made from the physical remote.
- [x] **The real step-cycle order (measured live) is not the
      `<supportSource>` order.** Stepping `STR_FunctionPlus` one press at a
      time and reading AVTransport after each press gave the true 13-stop
      ring: `BD, DVD, GAME, SAT/CATV, VIDEO, TV, SA-CD/CD, FM, AM, USB,
      BLUETOOTH, HOME NETWORK, SEN` (wraps). Three corrections vs the old
      `getSystemInformation`-derived list: the tuner is two stops (FM, AM) not
      one "TUNER"; BLUETOOTH is mid-cycle not last; AirPlay is not a step
      position at all. A `RefreshInputOrder()` that overwrote `INPUT_ORDER`
      from `<supportSource>` at startup was **removed** -- it was clobbering
      the correct order with the advertisement order.
- [x] **Stepping is now closed-loop and takes the shorter way round.**
      `StepToInput` (`driver/src/05_ircc.lua`) reads the actual current input
      from AVTransport immediately before stepping (so the physical remote
      can't desync it), and `PlanSteps` computes both directions around the
      ring and sends the fewer presses -- e.g. BD->SEN is one `FunctionMinus`
      (wrap), not twelve `FunctionPlus`. The old "assume BD" guess is gone;
      it survives only as a last-resort fallback if the live read fails.
- [ ] **Director crashes when the driver is deleted.** Two hypotheses were
      wrong before the real defect turned up; both earlier fixes were kept
      because they are genuine bugs, but neither was the cause:
      the missing `C4:DestroyServer` (below), and the orphaned connections
      (above; retested and it still crashed).
  - **Actual defect (third attempt): outbound HTTP started during teardown.**
    `OnDriverDestroyed` called `StopGenaServer` → `GenaUnsubscribe`, which
    fired a fresh `UNSUBSCRIBE` request through `C4:url()`. `C4:url()`
    registers an `OnDone` Lua closure with Director and invokes it whenever
    the response or timeout lands, typically seconds later, by which point
    Director has destroyed the driver's Lua state. That is a use-after-free
    in Director's own process: not a catchable Lua error (those are sandboxed
    and merely log), which is exactly why the symptom was a hard crash rather
    than a driver error. `HttpRequest` (`driver/src/03_http.lua`) now refuses
    to start any request once `DRIVER_DESTROYING` is set, and
    `GenaUnsubscribe` takes a `bSkipNetwork` flag used by the teardown path.
    Dropping the polite UNSUBSCRIBE costs nothing: the receiver only grants a
    300s lease, so an abandoned subscription expires by itself.
  - **Fourth fix: requests already in flight.** The guard above only stops
    *new* requests; a poll started just before the delete still landed its
    `OnDone` after teardown. `HttpRequest` now tracks every transfer,
    `OnDriverDestroyed` cancels them all (`C4LuaUrl:Cancel()`), and `OnDone`
    returns early once `DRIVER_DESTROYING` is set. `test/live_test.py` checks
    it with real requests in flight.
  - Verified by assertion in the local harness (teardown now starts exactly
    zero new HTTP requests), but **not yet confirmed against real Director** --
    that needs another delete test.
- [x] **Missing `C4:DestroyServer` on teardown — fixed, but did NOT fix the
      crash.** Per the DriverWorks server-sockets docs (`33_server_sockets`),
      `C4:CreateServer` (used for the GENA notify callback listener,
      `driver/src/08_gena.lua`) must be paired with an explicit
      `C4:DestroyServer(port)` to release the listening socket, and we never
      called it anywhere. `StopGenaServer` (called from `OnDriverDestroyed`)
      now does. This is a real leak worth fixing on its own merits, but a
      live delete-the-driver test afterwards still crashed Director, so it
      was not the cause. Kept; see the open crash entry above.
- [ ] **Input selection is currently cyclic, but the hardware supports
      discrete selection.** `StepToInput` sends N x `STR_FunctionPlus`/`Minus`
      because the only input codes confirmed so far are the two stepping ones
      (from balert/Sony-STR-DN840-Remote-Python, which only ever collected
      those). That is a limitation of our *code list*, not of the receiver:
      `receiver_Sony_DN840.c4i`, the working legacy IR driver for this exact
      model, carries discrete per-input IR codes -- `BD`, `DVD`, `CD`,
      `TUNER`, `GAME`, `SAT/CATV`, `VIDEO`, `TV` -- so the unit does accept
      discrete input selection over IR. Sony's IRCC is IR-over-IP, so
      equivalent discrete IRCC codes very likely exist.
  - The authoritative list is `/cers/getRemoteCommandList`, which requires
    registration (403 from any unregistered machine, so it can only be read
    from the registered Control4 controller). Added a Composer action, **Log
    Receiver Command List** (`DUMP_COMMAND_LIST`), that dumps it to the Lua
    log in 400-char chunks.
  - If discrete input codes appear there, `StepToInput` and all of the
    current-input state tracking it depends on (including the `BD` startup
    assumption) can be deleted outright and replaced with one IRCC send per
    input. That would also make the wrong-input drift problem disappear
    entirely, since nothing would need to know the current input.
  - Note `has_discrete_input_select` in `<capabilities>` is still correct
    today: it describes the interface the driver presents to Control4 (one
    discrete `SET_INPUT`), not how the driver fulfils it internally.
- [x] **Pairing did not survive a driver re-add; Registration Status lied.**
      Two separate causes, both fixed:
  1. **The device ID is the registration.** The receiver keys a pairing to
     the exact `deviceId` string it was registered under. That value lived in
     a *readonly* property which reset to blank on re-add and was then
     regenerated from `C4:GetUniqueMAC()`. That regenerates identically on
     the same controller (it is the Director box's own MAC, and is stable),
     but not across controllers -- two different IDs were observed in the
     field this way (`TVSideView:000FFF9163CB` and `TVSideView:000FFF1AFCA9`).
     The property is now user-editable and populated at startup by
     `EnsureCersDeviceId()`, so an existing pairing can be carried across a
     re-add or a controller swap by pasting the old ID back, instead of
     clearing the device on the receiver and pairing again.
  2. **`Registration Status` reported "Not Registered" for any failure.**
     `CersGetCurrentInput` only ever wrote "Registered" (200) or
     "Not Registered" (403), and left the property untouched on a timeout --
     so a stale/default "Not Registered" survived indefinitely against a
     receiver whose pairing was perfectly intact. Only a real 403 now means
     unregistered; a timeout or unexpected status writes an explicit
     `Unknown (...)` instead of a false negative.
- [ ] **`getStatus` returns HTTP 200 with an empty body on this receiver.**
      Confirmed from a live log: registration succeeds, `getStatus` answers
      200, and the body is empty, which is why no current input can be
      parsed. Not yet explained. Candidates: the response is gzipped and
      `C4:url()` is not decoding it (the reference Python sends
      `Accept-Encoding: gzip` and reads `r.text`, so it would be decoded
      there); or this model genuinely returns an empty `getStatus` and
      reports state only through the push mechanism it advertises in
      `getSystemInformation` (`<supportFunction><function name="Notification"/>`).
      The logging now prints the body length explicitly so an empty body is
      distinguishable from a parse failure.
- [ ] **`getRemoteCommandList` times out when registered** (it 403s when not).
      Same non-answering behaviour as `/cers/register`. This is the endpoint
      that would confirm whether discrete input IRCC codes exist, so the
      discrete-input question above is still open.
- [x] **`X_GetStatus` can't tell on from standby: `801` both ways** (checked
      2026-12-01 with the receiver confirmed off in person). Power now comes
      from AVTransport, compared on and in standby:

      | call | on | standby |
      |---|---|---|
      | `GetTransportInfo` CurrentTransportState | `PLAYING` | `NO_MEDIA_PRESENT` |
      | `GetPositionInfo` TrackURI | `file://AudioIn` (title GAME) | empty |
      | `GetCurrentTransportActions` | `Stop,Play` | empty |
      | `X_GetStatus`, `GetVolume`, `GetMute` | answer | answer the same |

      Idle HOME NETWORK also has an empty TrackURI, so it reads as standby.
      Verified through real Director: OFF toggles and the proxy shows off;
      ON from standby reads standby, toggles, and the receiver comes up.
- [x] **The receiver stays reachable in standby** (Network Standby on here):
      every UPnP call answers. A `SetVolume` over the network appears to wake it
      (it came on 5 s after one, nobody at the remote).
- [x] **Proxy notification keys, from real Director traffic:** `SET_INPUT`
      arrives as `INPUT`/`OUTPUT` (once for 2000, once for 7000), plus
      `CONNECT_OUTPUT` and `GET_IS_MUTED`. `INPUT_OUTPUT_CHANGED` with
      `INPUT`/`OUTPUT` moves the proxy's `CURRENT_OUTPUT_*_INPUT` variables
      (the old `InputBindingID` keys were ignored). Room `CURRENT_VOLUME` and
      `IS_MUTED` follow `VOLUME_LEVEL_CHANGED`/`MUTE_CHANGED`; the proxy's
      `OUTPUT_*_VOLUME_LEVEL` variables stay 0 even with `OUTPUT` set. Open.
- [x] **CERS registration — confirmed working live.** Root cause of every
      prior failure: `driver/src/06_cers.lua` was building the CERS device ID
      as `Control4:<mac>`, an arbitrary string we invented. The
      balert/Sony-STR-DN840-Remote-Python reference (`config.sample.py`),
      documented to work against this exact model, registers as
      `TVSideView:<mac>` -- matching the receiver's own menu name for this
      feature ("TV SideView Device Registration"). The receiver's
      registration handler evidently pattern-matches the `deviceId` prefix
      against known Sony remote-app identities and silently drops anything
      else before ever arming its on-screen confirmation prompt, which is
      why every earlier attempt got zero visible reaction despite correct
      arming. After switching the default device ID to the `TVSideView:`
      prefix, a live retest confirmed: the receiver now lists "Control4" as
      a registered TV SideView device, and `getStatus` returns `200` for the
      real Control4 controller's IP (confirmed `403` for other source IPs in
      this session -- registration appears to be bound to the requesting
      client's IP, not just the device ID header, so don't expect a random
      dev machine to authenticate as the same "registration").
  - **Second bug found from the same test, now fixed**: the driver's own
    success/failure verdict was checking whether `ParseCersCurrentInput`
    managed to extract an input name from the response body, not whether
    registration itself actually succeeded (`CERS_REGISTERED`, set from the
    real HTTP status). Registration had succeeded (`200`), but the parser
    -- still an unconfirmed schema guess from a *different* Sony product's
    sniffed traffic (see §4 below) -- couldn't extract a name from this
    receiver's actual body, so the driver logged "still not registered"
    about an already-registered receiver. Fixed: the verdict now reports
    registered-with-unparsed-input as a distinct, correct outcome instead of
    total failure.
  - `CersGetCurrentInput` now logs the raw `getStatus` body once,
    unconditionally, the moment `CERS_REGISTERED` first flips true (edge-
    triggered, not on every poll) -- specifically so the next live log capture
    gives us the real response schema to fix `ParseCersCurrentInput` against,
    instead of the current three-way guess. **Still needed: that raw body**,
    from a poll or another Register click while actually registered.
  - Also fixed in this pass (unrelated to the protocol, a real driver bug):
    `CersRegister()` had no re-entrancy guard, so clicking "Register with
    Receiver" a second time before the first 3-attempt/~12s sequence
    finished spawned a second concurrent attempt chain, interleaving both
    sequences' log lines into a confusing, hard-to-read mess. Now guarded by
    `CERS_REGISTER_IN_PROGRESS`; a second click while one sequence is in
    flight is logged and ignored instead of stacking.
- [x] **Input switching without CERS.** `StepToInput`
      (`driver/src/05_ircc.lua`) previously refused to act whenever
      `LAST_KNOWN_INPUT` was unknown. Since CERS is a dead end (above), it
      now assumes `BD` on the first switch after driver startup -- the
      reference Python driver documents `BD` as this receiver's de facto
      default/rest input, so this isn't a blind guess. Every switch after
      that updates `LAST_KNOWN_INPUT` from what was actually just commanded
      and stays accurate through Control4, until/unless someone changes the
      input from the receiver's own remote outside of Control4 (no feedback
      path exists to detect that without CERS).
- [ ] Confirm GENA `NOTIFY` delivery is reliable for *subsequent* change
      events, not just the initial `SEQ: 0` state-of-the-world message (which
      was the one captured live — see section 3.5). `driver/src/09_polling.lua`
      falls back to polling volume/mute whenever there's no active
      subscription, so this degrades safely either way.
- [ ] `AirPlay`/`BLUETOOTH` sources (§4.1) are missing from
      `driver.xml`'s `<connections>` and from any confirmed cycle-stepping
      order — deliberately left out of Composer's connection list per prior
      instruction (only inputs likely to be physically cabled are exposed),
      but `STR_FunctionPlus`/`Minus` stepping math (`driver/src/05_ircc.lua`)
      will be wrong if a receiver ever lands on one of them, since their
      position in the cycle is a guess.

## Fixed 2026-12-01 (found running the driver against the receiver in `test/live_test.py`)

- **GENA notifications were all discarded.** The receiver sends
  `CONTENT-LENGTH: 526`; the parser matched `ontent-[Ll]ength`, read 0, and
  handed an empty body to the LastChange parser. Header names are now matched
  case-insensitively. The callback connection is also closed after the 200.
- **Tuner, AirPlay and Bluetooth couldn't be selected.** Director selects
  them with `SET_INPUT` on the hidden receiver inputs 3009/3010/3011 (the
  idautobind targets), which had no mapping. The proxies' own `ON` stepped to
  `TUNER` and `AirPlay`, neither of which is a ring stop. Now 3009 = TUNER
  (stays on AM if AM is selected, otherwise FM), 3011 = BLUETOOTH, and 3010 =
  AirPlay presses nothing, since the receiver switches to AirPlay itself when
  a stream starts. FM/AM/BLUETOOTH report 3009/3011 back.
- **Output ids.** `INPUT_OUTPUT_CHANGED` names output 4000 for audio inputs
  (3xxx) and 2000 for video inputs (1xxx); volume reports output 4000.
  Unconfirmed against real Director.
- **Discrete input codes re-checked** with the 20-bit SIRC fields split
  correctly (7 command / 8 device / 5 extended bits, which is what IRCC's
  base64 carries; the known `stop`/`muteon` codes only decode that way). Still
  UPnP error 802 for both a 15-bit (DVD) and a 20-bit (BD) code, so stepping
  stays.

## IR control (Control Method "IR" / "Network + IR")

IRCC codes are SIRC frames in a base64 wrapper: bytes 3, 7, 11 are format
(1 = 12-bit, 2 = 15-bit, 3 = 20-bit), device, command; byte 6 is the 5-bit
extension of a 20-bit code. Sent as IR, every IRCC code in this driver works
the same way, and IR also carries the discrete input buttons IRCC rejects
(802). `scripts/gen_ircodes.py` generates Pronto (carrier word 0x0067, 600 us
unit spaces, 1200/600 us marks, 2400 us header, 45 ms frame) from the table;
the patterns decode to the same bits as the legacy `.c4i`'s learned ones.

The remote's tuner buttons are transport codes: PRESET_UP/DOWN = NEXT/PREV,
TUNE_UP/DOWN = FF/FR. The Tuner proxy now sends these in every mode. Over
IRCC they're accepted (200) but their effect on the tuner hasn't been
watched.

Not yet checked with a real emitter: the codes are from the legacy driver
that was in use, but this driver's own IR path has only run in the harness.
