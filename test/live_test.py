"""Runs driver.lua against the real receiver in control4-test-harness's mock Director.

Volume/mute/power/input reads, GENA eventing and teardown go to the receiver for real.
IRCC button presses (X_SendIRCC) are recorded and answered 200 locally unless
--send-ircc is given, so input-switching logic can be checked without pressing
anything on the receiver.

  python3 test/live_test.py --harness ../control4-test-harness --ip 192.168.1.177 --me 192.168.1.146
"""
import argparse, os, socket, selectors, sys, time, urllib.request, urllib.error

ap = argparse.ArgumentParser()
ap.add_argument("--harness", required=True)
ap.add_argument("--ip", required=True, help="receiver address")
ap.add_argument("--me", required=True, help="this computer's address on the receiver's LAN (GENA callback)")
ap.add_argument("--send-ircc", action="store_true")
ap.add_argument("--verbose", action="store_true")
args = ap.parse_args()
sys.path.insert(0, os.path.abspath(args.harness))
import c4mock  # noqa: E402
from lupa import lua51  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "driver", "src")
LUA = os.path.join(os.environ.get("TMPDIR", "/tmp"), "strdn840_driver.lua")
with open(LUA, "w") as f:
    for n in sorted(os.listdir(SRC)):
        if n.endswith(".lua"):
            f.write(open(os.path.join(SRC, n)).read() + "\n")

ircc_sent, cancelled, calls = [], [], []

def web(method, url, headers, body):
    calls.append((method, url))
    if "X_SendIRCC" in body and not args.send_ircc:
        ircc_sent.append(body.split("<IRCCCode>")[1].split("<")[0])
        return 200, "<ok/>", {}
    req = urllib.request.Request(url, data=body.encode() if body else None, method=method,
                                 headers={k: str(v) for k, v in headers.items()})
    try:
        with urllib.request.urlopen(req, timeout=8) as r:
            return r.status, r.read().decode(errors="replace"), {k.lower(): v for k, v in r.headers.items()}
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode(errors="replace"), {}

class Transfer(c4mock.UrlTransfer):
    """Adds what the stock mock lacks: Custom(), Cancel() and response headers."""
    cancelled_flag = False
    def _send(self, method, url, body, headers):
        hd = self.h.from_lua(headers) if lua51.lua_type(headers) == "table" else {}
        code, text, rh = web(method, c4mock.b(url).decode(), hd, c4mock.b(body or b"").decode())
        responses = self.h.to_lua([{"code": code, "body": text, "headers": rh}])
        self.h.later(lambda: (not self.cancelled_flag) and self.done and self.done(self, responses, 0, b""))
        return self
    def Custom(self, url, method, body, headers):
        return self._send(c4mock.b(method).decode(), url, body, headers)
    def Cancel(self, *a):
        self.cancelled_flag = True
        cancelled.append(self)
        return self

class Conn:
    def __init__(self, h, sock, handle, port):
        self.h, self.sock, self.handle, self.port = h, sock, handle, port
    def _event(self, mask):
        try:
            data = self.sock.recv(65536)
        except OSError:
            data = b""
        if not data:
            self.h.sel.unregister(self.sock); self.sock.close()
            self.h.g("OnServerConnectionStatusChanged")(self.handle, self.port, b"OFFLINE", b"")
            return
        self.h.g("OnServerDataIn")(self.handle, data, args.ip.encode(), b"0")

class Listener:
    def __init__(self, h):
        self.h, self.next = h, 1000
        self.sock = socket.socket(); self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind(("0.0.0.0", 0)); self.sock.listen(8); self.sock.setblocking(False)
        self.port = self.sock.getsockname()[1]
        h.sel.register(self.sock, selectors.EVENT_READ, self)
    def _event(self, mask):
        s, addr = self.sock.accept(); s.setblocking(False)
        self.next += 1
        c = Conn(self.h, s, self.next, self.port)
        conns[c.handle] = c
        self.h.sel.register(s, selectors.EVENT_READ, c)
        self.h.g("OnServerConnectionStatusChanged")(c.handle, self.port, b"ONLINE", addr[0].encode())

conns, listeners = {}, []
c4mock.UrlTransfer = Transfer
props = {"Receiver IP Address": args.ip, "Debug Mode": "On", "Status Poll Interval (Seconds)": "10",
         "CERS Device Name": "Control4", "CERS Device ID": "", "Driver Version": ""}
h = c4mock.Harness(LUA, props)
d = h.director; d.address = args.me
C4 = h.lua.globals().C4
def create_server(_, port, *a):
    l = Listener(h); listeners.append(l)
    h.later(lambda: h.g("OnServerStatusChanged")(l.port, b"ONLINE"))
    return True
def server_send(_, handle, data):
    c = conns.get(int(handle))
    if c: c.sock.sendall(c4mock.b(data))
def server_close(_, handle):
    c = conns.pop(int(handle), None)
    if c:
        try: h.sel.unregister(c.sock)
        except Exception: pass
        c.sock.close()
def destroy_server(_, *a):
    for l in listeners:
        try: h.sel.unregister(l.sock)
        except Exception: pass
        l.sock.close()
    listeners.clear()
C4.CreateServer = create_server; C4.ServerSend = server_send
C4.ServerCloseClient = server_close; C4.DestroyServer = destroy_server
C4.GetUniqueMAC = lambda _: b"000FFF000000"
ir_sent = []  # (kind, binding, code name)
IR_NAMES = {}
for line in open(os.path.join(SRC, "01b_ircodes.lua")):
    parts = line.strip().rstrip(",").split(" = ")
    if len(parts) == 2 and parts[1].isdigit():
        IR_NAMES[int(parts[1])] = parts[0]
C4.SendIR = lambda _, binding, code: ir_sent.append(("pulse", int(binding), IR_NAMES.get(int(code), code)))
C4.SendIRStart = lambda _, proxy, binding, code: ir_sent.append(("start", int(binding), IR_NAMES.get(int(code), code)))
C4.SendIRStop = lambda _, proxy, binding, code: ir_sent.append(("stop", int(binding), IR_NAMES.get(int(code), code)))

fails = []
def check(name, ok, detail=""):
    print(("PASS " if ok else "FAIL ") + name + (f"  ({detail})" if detail else ""))
    if not ok: fails.append(name)
def notifies(cmd):
    return [p for c, p in h.notifies if c == cmd]
def soap_volume(level):
    body = ('<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
            's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>'
            '<u:SetVolume xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1"><InstanceID>0</InstanceID>'
            f'<Channel>Master</Channel><DesiredVolume>{level}</DesiredVolume></u:SetVolume></s:Body></s:Envelope>')
    urllib.request.urlopen(urllib.request.Request(f"http://{args.ip}:8080/RenderingControl/ctrl", body.encode(),
        {"Content-Type": 'text/xml; charset="utf-8"',
         "SOAPACTION": '"urn:schemas-upnp-org:service:RenderingControl:1#SetVolume"'}), timeout=5).read()

# 1. Startup: polls once (not once per property), subscribes to GENA.
h.init()
h.run(6, lambda: (h.properties.get("Current Input") or h.properties.get("Power Status") == "Off") and any("SID=uuid" in p for p in h.prints))
check("power status read", h.properties.get("Power Status") in ("On", "Off"), h.properties.get("Power Status"))
# In standby the renderer names no input, so there is nothing to read.
check("current input read (or standby)", bool(h.properties.get("Current Input")) or h.properties.get("Power Status") == "Off", h.properties.get("Current Input"))
check("GENA subscribed", any("SID=uuid" in p for p in h.prints))
# One GetPositionInfo for power, one for the input; X_GetStatus isn't used (801 on and off).
startup_status = sum(1 for m, u in calls if "AVTransport" in u)
check("startup polls once", startup_status == 2 and not any("IRCC" in u for _, u in calls), f"{startup_status} AVTransport calls")
cur = h.properties.get("Current Input")

# 2. Volume change from outside the driver arrives by GENA push.
vol0 = None
import re
def soap_get_volume():
    body = ('<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
            's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>'
            '<u:GetVolume xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1"><InstanceID>0</InstanceID>'
            '<Channel>Master</Channel></u:GetVolume></s:Body></s:Envelope>')
    return urllib.request.urlopen(urllib.request.Request(f"http://{args.ip}:8080/RenderingControl/ctrl", body.encode(),
        {"Content-Type": 'text/xml; charset="utf-8"',
         "SOAPACTION": '"urn:schemas-upnp-org:service:RenderingControl:1#GetVolume"'}), timeout=5).read().decode()
r = (200, soap_get_volume())
vol0 = int(re.search(r"<CurrentVolume>(\d+)", r[1]).group(1))
before = len(notifies("VOLUME_LEVEL_CHANGED"))
target = vol0 + 1 if vol0 < 60 else vol0 - 1
soap_volume(target)
h.run(4, lambda: any(int(p.get("LEVEL", -1)) == target for p in notifies("VOLUME_LEVEL_CHANGED")[before:]))
got = [p for p in notifies("VOLUME_LEVEL_CHANGED")[before:]]
check("external volume change pushed via GENA", any(int(p.get("LEVEL", -1)) == target for p in got), str(got[-1:] or "nothing"))
check("volume notify names the audio and room outputs", {int(p.get("OUTPUT", 0)) for p in got} == {4000, 7000}, str(got[-2:]))
check("GENA callback connection closed", not conns)
soap_volume(vol0)
h.run(2)

# 3. Source selection through the hidden proxy inputs (presses recorded, not sent).
def select(binding):
    ircc_sent.clear(); n0 = len(notifies("INPUT_OUTPUT_CHANGED"))
    h.proxy("SET_INPUT", INPUT=binding, OUTPUT=4000)
    h.run(8, lambda: len(notifies("INPUT_OUTPUT_CHANGED")) > n0 + 1)
    new = notifies("INPUT_OUTPUT_CHANGED")[n0:]
    if args.verbose:
        print("   presses:", "".join("+" if c == "AAAAAgAAALAAAABpAQ==" else "-" if c == "AAAAAgAAALAAAABqAQ==" else "?" for c in ircc_sent))
    return list(ircc_sent), new
order = ['BD', 'DVD', 'GAME', 'SAT/CATV', 'VIDEO', 'TV', 'SA-CD/CD', 'FM', 'AM', 'USB', 'BLUETOOTH', 'HOME NETWORK', 'SEN']
def expected(frm, to):
    i, j = order.index(frm), order.index(to); n = len(order)
    return min((j - i) % n, (i - j) % n)
for binding, name in ((3009, "FM"), (3011, "BLUETOOTH"), (1001, "DVD")):
    sent, note = select(binding)
    if cur in order:
        want = 0 if (name == "FM" and cur == "AM") else expected(cur, name)
        check(f"SET_INPUT {binding} -> {name}: {want} presses from {cur}", len(sent) == want, f"{len(sent)} sent")
    check(f"SET_INPUT {binding} reports INPUT {binding} on its output and the room", {(int(n["INPUT"]), int(n["OUTPUT"])) for n in note} >= {(binding, 2000 if binding < 3000 else 4000), (binding, 7000)}, str(note))
    h.run(0.5)
sent, note = select(3010)
check("SET_INPUT 3010 (AirPlay) presses nothing", sent == [], str(sent))
check("SET_INPUT 3010 reports 3010 on the audio output", any(int(n["INPUT"]) == 3010 and int(n["OUTPUT"]) == 4000 for n in note), str(note))

# 4. Control Method "IR": everything out of the emitter on binding 1, nothing on the network.
h.set_property("Control Method", "IR")
h.run(1)
calls_before = len(calls)
def ir(cmd, binding=5001, wait=0.3, **params):
    ir_sent.clear()
    h.g("ReceivedFromProxy")(binding, cmd.encode(), h.to_lua(params))
    h.run(wait)
    return [(k, n) for k, b, n in ir_sent if b == 1]
# Switching modes keeps the last state the network read (power on, last input).
check("IR: OFF toggles power from the last known on", ir("OFF") == [("pulse", "POWER_TOGGLE")])
check("IR: OFF again sends nothing", ir("OFF") == [])
check("IR: ON toggles power", ir("ON") == [("pulse", "POWER_TOGGLE")] and h.notifies[-1][0] == "ON")
ir("SET_INPUT", INPUT=1000)
check("IR: SET_INPUT DVD is one discrete press", ir("SET_INPUT", INPUT=1001) == [("pulse", "INPUT_DVD")])
check("IR: SET_INPUT DVD again sends nothing", ir("SET_INPUT", INPUT=1001) == [])
check("IR: tuner via its hidden input", ir("SET_INPUT", INPUT=3009) == [("pulse", "INPUT_TUNER")])
bt = ir("SET_INPUT", INPUT=3011, wait=4.5)
check("IR: Bluetooth = nearest discrete input (BD), then 3 steps back", bt == [("pulse", "INPUT_BD")] + [("pulse", "FUNCTION_MINUS")] * 3, str(bt))
check("IR: Bluetooth reported", int(notifies("INPUT_OUTPUT_CHANGED")[-1]["INPUT"]) == 3011)
check("IR: volume pulse", ir("PULSE_VOL_UP") == [("pulse", "VOLUME_UP")])
ramp = ir("START_VOL_DOWN") + ir("STOP_VOL_DOWN")
check("IR: volume ramp holds and releases the same code", ramp == [("start", "VOLUME_DOWN"), ("stop", "VOLUME_DOWN")], str(ramp))
check("IR: discrete mute", ir("MUTE_ON") == [("pulse", "MUTE_ON")] and notifies("MUTE_CHANGED")[-1]["MUTE"] is True)
check("IR: SET_VOLUME_LEVEL sends nothing", ir("SET_VOLUME_LEVEL", LEVEL=30) == [])
check("IR: tuner preset up = NEXT", ir("PRESET_UP", binding=5002) == [("pulse", "NEXT")])
check("IR: OFF toggles power", ir("OFF") == [("pulse", "POWER_TOGGLE")])
check("IR: no network traffic", len(calls) == calls_before, f"{len(calls) - calls_before} requests")
check("IR: believed power persisted", h.persist.get("IR_POWER") == "off", str(h.persist.get("IR_POWER")))
h2 = c4mock.Harness(LUA, dict(props, **{"Control Method": "IR"}))
h2.persist["IR_POWER"] = "on"
h2.lua.globals().C4.SendIR = lambda _, b, c: ir_sent.append(("pulse", int(b), IR_NAMES.get(int(c), c)))
h2.init(); ir_sent.clear()
h2.g("ReceivedFromProxy")(5001, b"ON", h2.to_lua({})); h2.run(0.2)
check("IR: believed power survives a restart", ir_sent == [], str(ir_sent))

# 5. "Network + IR": discrete inputs and power by IR, status and volume over the network.
h.set_property("Control Method", "Network + IR")
h.run(3, lambda: any("SID=uuid" in p for p in h.prints[-20:]))
live = h.properties.get("Current Input")
target = 1001 if live != "DVD" else 1000
sent = ir("SET_INPUT", INPUT=target, wait=2)
check(f"Network + IR: SET_INPUT {target} is one discrete IR press (live input {live})",
      sent == [("pulse", "INPUT_DVD" if target == 1001 else "INPUT_BD")], str(sent))
n0 = len(calls)
sent = ir("ON", wait=2)
check("Network + IR: ON reads power over the network first", any("AVTransport" in u for _, u in calls[n0:]))
if h.properties.get("Power Status") == "On":
    check("Network + IR: no toggle when already on", sent == [], str(sent))
else:
    check("Network + IR: ON from standby presses the toggle", sent == [("pulse", "POWER_TOGGLE")], str(sent))
h.set_property("Control Method", "Network")
h.run(1)

# 6. Teardown with a request in flight: cancelled, and nothing calls back afterwards.
h.g("ExecuteCommand")(b"REFRESH_STATUS", None)  # starts a poll: requests in flight
cancelled.clear()
h.g("OnDriverDestroyed")(b"")
n_calls = len(calls)
h.run(2)
check("teardown cancels in-flight requests", len(cancelled) >= 1, f"{len(cancelled)} cancelled")
check("teardown starts no new requests", len(calls) == n_calls, f"{len(calls) - n_calls} new")
check("teardown releases the GENA server", not listeners)

print("\n%d failed" % len(fails) if fails else "\nall passed")
sys.exit(1 if fails else 0)
