import json, os, shutil, subprocess, sys, tempfile, time
from gi.repository import Gio, GLib

if len(sys.argv) > 1 and sys.argv[1] == "notifications":
    XML = """<node><interface name="org.freedesktop.Notifications">
<method name="Notify"><arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/>
<arg type="s" direction="in"/><arg type="as" direction="in"/><arg type="a{sv}" direction="in"/><arg type="i" direction="in"/><arg type="u" direction="out"/></method>
<method name="CloseNotification"><arg type="u" direction="in"/></method>
<method name="GetCapabilities"><arg type="as" direction="out"/></method>
<method name="GetServerInformation"><arg type="s" direction="out"/><arg type="s" direction="out"/><arg type="s" direction="out"/><arg type="s" direction="out"/></method>
<signal name="ActionInvoked"><arg type="u"/><arg type="s"/></signal>
<signal name="NotificationClosed"><arg type="u"/><arg type="u"/></signal>
</interface></node>"""
    answer, log = sys.argv[2], sys.argv[3]
    bus = Gio.bus_get_sync(Gio.BusType.SESSION)
    counter = [0]
    def method(conn, sender, path, iface, name, params, inv):
        if name == "Notify":
            counter[0] += 1
            nid = counter[0]
            with open(log, "a") as f:
                f.write(json.dumps({"summary": params[3], "body": params[4], "actions": list(params[5])}) + "\n")
            inv.return_value(GLib.Variant("(u)", (nid,)))
            if "accept" in params[5]:
                def fire():
                    conn.emit_signal(None, "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "ActionInvoked", GLib.Variant("(us)", (nid, answer)))
                    return False
                GLib.timeout_add(300, fire)
        elif name == "GetCapabilities":
            inv.return_value(GLib.Variant("(as)", (["actions", "body"],)))
        elif name == "GetServerInformation":
            inv.return_value(GLib.Variant("(ssss)", ("fake", "test", "1", "1.2")))
        else:
            inv.return_value(None)
    bus.register_object("/org/freedesktop/Notifications", Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0], method, None, None)
    Gio.bus_own_name_on_connection(bus, "org.freedesktop.Notifications", 0, None, None)
    GLib.MainLoop().run()
    sys.exit(0)

NEARBY = sys.argv[1]
RELAY = sys.argv[2] if len(sys.argv) > 2 and sys.argv[2] else os.environ.get("NEARBY_TEST_RELAY", "")
HOST_ANSWER = sys.argv[3] if len(sys.argv) > 3 else os.environ.get("NEARBY_TEST_HOST_ANSWER", "accept")
if not RELAY:
    print("set NEARBY_TEST_RELAY to a running relay, for example wrangler dev in relay/")
    sys.exit(77)
work = tempfile.mkdtemp(prefix="collab-internet-")
fails = []
procs = []
envs = {}


def check(label, ok, extra=""):
    print(("ok   " if ok else "FAIL ") + label + ("" if ok else " " + str(extra)[:300]), flush=True)
    if not ok:
        fails.append(label)


def side(name, port):
    home = os.path.join(work, name)
    os.makedirs(home)
    bus = subprocess.Popen(["dbus-daemon", "--session", "--nofork", "--print-address"], stdout=subprocess.PIPE, text=True)
    procs.append(bus)
    address = bus.stdout.readline().strip()
    with open(home + "/nearby.conf", "w") as f:
        f.write("[Nearby]\nEnabled=true\nDiscovery=\nUdpPort=%d\nTcpPorts=%d;%d;\nTransferPorts=%d;%d;\nRelay=%s\n" % (port, port, port + 4, port + 5, port + 9, RELAY))
    env = dict(os.environ, HOME=home, XDG_CONFIG_HOME=home + "/config", XDG_DATA_HOME=home + "/data", XDG_CACHE_HOME=home + "/cache",
               XDG_STATE_HOME=home + "/state", SINGULARITY_NEARBY_CONF=home + "/nearby.conf", DBUS_SESSION_BUS_ADDRESS=address)
    os.makedirs(home + "/data/singularity/capabilities")
    with open(home + "/data/singularity/capabilities/dev.sinty.Collab.Note1.ini", "w") as f:
        f.write("[Capability]\nInterface=dev.sinty.Collab.Note1\nBusName=dev.sinty.notes\nObjectPath=/dev/sinty/notes/Collab\nAppId=dev.sinty.notes\n")
    env.pop("DISPLAY", None)
    env.pop("WAYLAND_DISPLAY", None)
    answer = HOST_ANSWER if name == "host" else "decline"
    procs.append(subprocess.Popen([sys.executable, os.path.abspath(sys.argv[0]), "notifications", answer, home + "/notifications.log"], env=env))
    time.sleep(0.5)
    procs.append(subprocess.Popen([NEARBY], env=env, stderr=open(home + "/nearby.log", "w")))
    conn = Gio.DBusConnection.new_for_address_sync(address, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
    envs[name] = env
    return home, conn


def call(conn, method, args=None, reply=None):
    r = conn.call_sync("dev.sinty.Nearby", "/dev/sinty/Nearby/Collab", "dev.sinty.Collab1", method, args,
                       GLib.VariantType.new(reply) if reply else None, Gio.DBusCallFlags.NONE, 10000, None)
    return r.unpack() if r is not None else None


def wait(fn, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        try:
            v = fn()
            if v:
                return v
        except GLib.Error:
            pass
        time.sleep(0.3)
    return None


def notes(home):
    try:
        with open(home + "/notifications.log") as f:
            return [json.loads(l) for l in f if l.strip()]
    except OSError:
        return []


try:
    host_home, host = side("host", 17300)
    guest_home, guest = side("guest", 17320)
    time.sleep(2)
    sid = call(host, "Share", GLib.Variant("(sssss)", ("", "Note", "Trip notes", '{"text":"hello"}', "edit")), "(s)")[0]
    check("the host starts a session", len(sid) > 0)
    link = call(host, "CreateLink", GLib.Variant("(s)", (sid,)), "(s)")[0]
    check("the link points at the relay and keeps the code after #", link.startswith(RELAY.replace("ws", "http", 1) + "/join#") and len(link.split("#")[1]) == 32, link)
    links = call(host, "ListLinks", None, "(aa{sv})")[0]
    check("the host lists the unused link", len(links) == 1 and links[0]["hosting"] and not links[0]["used"] and links[0]["link"] == link, links)
    try:
        call(guest, "JoinLink", GLib.Variant("(s)", (link.replace("/join#", "/join#!"),)))
        check("a mangled link is refused", False)
    except GLib.Error as e:
        check("a mangled link is refused", "invitation link" in e.message, e.message)
    joined = subprocess.run([NEARBY, "--join", "sinty-join:" + link], env=envs["guest"], timeout=20)
    check("the sinty-join handler hands the link to the running service", joined.returncode == 0)
    opened = wait(lambda: [n for n in notes(guest_home) if n["summary"] == "Invitation Opened"])
    check("the guest is told the host has to let them in", bool(opened), notes(guest_home))
    asked = wait(lambda: [n for n in notes(host_home) if "Wants to Join" in n["summary"]])
    check("the host is asked before anyone comes in", bool(asked), notes(host_home))
    if HOST_ANSWER == "accept":
        people = wait(lambda: [p for p in call(host, "ListPeople", None, "(aa{sv})")[0] if p["id"].startswith("net:")])
        check("the guest appears to the host as an internet person", bool(people), call(host, "ListPeople", None, "(aa{sv})")[0])
        offers = wait(lambda: call(guest, "ListOffers", None, "(aa{sv})")[0])
        invited = wait(lambda: [n for n in notes(guest_home) if "Invites You" in n["summary"]])
        check("the guest gets the usual invitation through the relay", bool(offers) or bool(invited), (offers, notes(guest_home)))
        gpeople = call(guest, "ListPeople", None, "(aa{sv})")[0]
        check("the guest sees the host by name", any(p["id"].startswith("net:") for p in gpeople), gpeople)
        declined = wait(lambda: [n for n in notes(host_home) if n["summary"] == "Invitation Declined"])
        check("the guest's answer travels back to the host", bool(declined), notes(host_home))
        used = call(host, "ListLinks", None, "(aa{sv})")[0]
        check("the link is spent once someone is let in", len(used) == 1 and used[0]["used"] and "link" not in used[0], used)
        call(host, "Leave", GLib.Variant("(s)", (sid,)))
        gone = wait(lambda: call(host, "ListLinks", None, "(aa{sv})")[0] == [] and call(guest, "ListLinks", None, "(aa{sv})")[0] == [], 15)
        check("ending the session forgets the link on both sides", bool(gone), (call(host, "ListLinks", None, "(aa{sv})")[0], call(guest, "ListLinks", None, "(aa{sv})")[0]))
    else:
        gone = wait(lambda: call(host, "ListLinks", None, "(aa{sv})")[0] == [], 15)
        check("a refused guest spends the link", bool(gone), call(host, "ListLinks", None, "(aa{sv})")[0])
        people = [p for p in call(host, "ListPeople", None, "(aa{sv})")[0] if p["id"].startswith("net:")]
        check("a refused guest never becomes a person", people == [], people)
finally:
    for p in procs:
        p.terminate()
    for p in procs:
        try:
            p.wait(5)
        except subprocess.TimeoutExpired:
            p.kill()
    if fails:
        for name in ("host", "guest"):
            try:
                print("--- %s log" % name)
                print(open(os.path.join(work, name, "nearby.log")).read()[-1500:])
            except OSError:
                pass
    shutil.rmtree(work, ignore_errors=True)
print("FAILED: " + ", ".join(fails) if fails else "all ok")
sys.exit(1 if fails else 0)
