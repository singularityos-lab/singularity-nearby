namespace Singularity.Nearby {

    public class NetPeer : Object {
        public string id = "";
        public string code = "";
        public string relay = "";
        public bool hosting;
        public string session = "";
        public string title = "";
        public string name = "";
        public string pin = "";
        public int64 created;
        public int64 seen;
        public RelayClient? client = null;
        public NetChannel? channel = null;

        public bool open { get { return channel != null && channel.open && pin != ""; } }

        public Json.Object to_json() {
            var o = new Json.Object();
            o.set_string_member("id", id);
            o.set_string_member("code", code);
            o.set_string_member("relay", relay);
            o.set_boolean_member("hosting", hosting);
            o.set_string_member("session", session);
            o.set_string_member("title", title);
            o.set_string_member("name", name);
            o.set_string_member("pin", pin);
            o.set_int_member("created", created);
            o.set_int_member("seen", seen);
            return o;
        }

        public static NetPeer? from_json(Json.Object o) {
            var p = new NetPeer();
            p.id = o.get_string_member_with_default("id", "");
            p.code = o.get_string_member_with_default("code", "");
            p.relay = o.get_string_member_with_default("relay", "");
            p.hosting = o.get_boolean_member_with_default("hosting", false);
            p.session = o.get_string_member_with_default("session", "");
            p.title = o.get_string_member_with_default("title", "");
            p.name = o.get_string_member_with_default("name", "");
            p.pin = o.get_string_member_with_default("pin", "");
            p.created = o.get_int_member_with_default("created", 0);
            p.seen = o.get_int_member_with_default("seen", 0);
            if (p.id == "" || p.code == "" || !RelayClient.valid_url(p.relay)) return null;
            return p;
        }
    }

    public class NetChannel : Object {
        public const int MAX_LINE = 64 * 1024 * 1024;

        public TlsConnection tls { get; construct; }
        public bool open { get; private set; default = true; }
        private DataInputStream reader;
        private Queue<string> outgoing = new Queue<string>();
        private bool writing = false;
        private bool closing = false;
        private Cancellable cancel = new Cancellable();

        public signal void line(string text);
        public signal void closed();

        public NetChannel(TlsConnection tls) {
            Object(tls: tls);
            reader = new DataInputStream(tls.input_stream);
            reader.newline_type = DataStreamNewlineType.LF;
        }

        public async string? read_one(int seconds) {
            var timeout = new Cancellable();
            uint t = Timeout.add_seconds(seconds, () => {
                timeout.cancel();
                return Source.REMOVE;
            });
            try {
                size_t len;
                return yield reader.read_line_utf8_async(Priority.DEFAULT, timeout, out len);
            } catch (Error e) {
                return null;
            } finally {
                if (!timeout.is_cancelled()) Source.remove(t);
            }
        }

        public void start() {
            read_loop.begin();
        }

        private async void read_loop() {
            while (open) {
                string? text = null;
                try {
                    size_t len;
                    text = yield reader.read_line_utf8_async(Priority.DEFAULT, cancel, out len);
                    if (text != null && len > MAX_LINE) text = null;
                } catch (Error e) {
                    text = null;
                }
                if (text == null) {
                    close();
                    return;
                }
                line(text);
            }
        }

        public void send(string text) {
            if (!open) return;
            outgoing.push_tail(text + "\n");
            if (!writing) write_loop.begin();
        }

        private async void write_loop() {
            writing = true;
            while (open && !outgoing.is_empty()) {
                string text = outgoing.pop_head();
                try {
                    size_t written;
                    yield tls.output_stream.write_all_async(text.data, Priority.DEFAULT, cancel, out written);
                } catch (Error e) {
                    close();
                }
            }
            writing = false;
            if (closing) close();
        }

        public void finish() {
            if (!open) return;
            closing = true;
            if (!writing && outgoing.is_empty()) close();
        }

        public void close() {
            if (!open) return;
            open = false;
            cancel.cancel();
            tls.close_async.begin(Priority.DEFAULT, null);
            closed();
        }
    }

    public class InternetTransport : CollabTransport {
        public const string ROOM_LABEL = "sinty-collab-link";
        public const string PROOF_LABEL = "sinty-collab-proof";
        public const int64 UNUSED_LINK_DAYS = 7;
        public const int64 IDLE_DAYS = 30;
        public const int HELLO_SECONDS = 20;

        private unowned Service service;
        private string state_path;
        private Gee.HashMap<string, NetPeer> peers = new Gee.HashMap<string, NetPeer>();

        public signal void admitted(string person, string session);
        public signal void links_changed();

        public InternetTransport(Service service, string dir) {
            this.service = service;
            state_path = Path.build_filename(dir, "collab-links.json");
            load();
            Timeout.add_seconds(3600, () => {
                expire();
                return Source.CONTINUE;
            });
        }

        public override string id { get { return "net"; } }
        public override string display_name { owned get { return _("Internet"); } }
        public override bool builtin { get { return true; } }

        public override Gee.List<CollabPerson> people() {
            var list = new Gee.ArrayList<CollabPerson>();
            foreach (var peer in peers.values) {
                if (!peer.open) continue;
                var p = new CollabPerson();
                p.id = peer.id;
                p.name = peer.name != "" ? peer.name : _("Guest");
                p.device_type = "desktop";
                p.provider = id;
                p.full = true;
                list.add(p);
            }
            return list;
        }

        public override bool deliver(string person, Json.Object message) {
            var peer = peers[person];
            if (peer == null || !peer.open) return false;
            var o = new Json.Object();
            o.set_string_member("t", "m");
            o.set_object_member("m", message);
            peer.channel.send(Collab.encode(o));
            return true;
        }

        public static string new_code() throws Error {
            var raw = new uint8[24];
            size_t got;
            File.new_for_path("/dev/urandom").read().read_all(raw, out got);
            if (got != raw.length) throw new IOError.FAILED("no randomness for the link");
            return Base64.encode(raw).replace("+", "-").replace("/", "_").replace("=", "");
        }

        public static string link_for(string relay, string code) {
            return RelayClient.http_url(relay.has_suffix("/") ? relay.substring(0, relay.length - 1) : relay) + "/join#" + code;
        }

        public static bool parse_link(string link, out string relay, out string code) {
            relay = "";
            code = "";
            string text = link.strip();
            int at = text.last_index_of("/join#");
            if (at <= 0) return false;
            string base_url = text.substring(0, at);
            code = text.substring(at + 6);
            if (base_url.has_prefix("https://")) relay = "wss://" + base_url.substring(8);
            else if (base_url.has_prefix("http://")) relay = "ws://" + base_url.substring(7);
            if (code.length < 32 || code.length > 64) return false;
            for (int i = 0; i < code.length; i++) {
                char c = code[i];
                if (!c.isalnum() && c != '-' && c != '_') return false;
            }
            return RelayClient.valid_url(relay);
        }

        public static string peer_id(string code) {
            return RelayClient.room_id(code, "sinty-collab-peer").substring(0, 24);
        }

        public static string fingerprint(TlsCertificate cert) {
            ByteArray der;
            cert.get("certificate", out der);
            return Checksum.compute_for_data(ChecksumType.SHA256, der.data);
        }

        public static string proof(string code, bool from_host, string host_fp, string guest_fp) {
            var h = new Hmac(ChecksumType.SHA256, code.data);
            h.update(("%s|%s|%s|%s".printf(PROOF_LABEL, from_host ? "host" : "guest", host_fp, guest_fp)).data);
            return h.get_string();
        }

        public string create_link(string session, string title) throws Error {
            string relay = service.relay_address;
            if (relay == "") throw new IOError.NOT_SUPPORTED(_("Collaboration over the internet is turned off"));
            var peer = new NetPeer();
            peer.code = new_code();
            peer.id = peer_id(peer.code);
            peer.relay = relay;
            peer.hosting = true;
            peer.session = session;
            peer.title = title;
            peer.created = get_real_time() / 1000000;
            peers[peer.id] = peer;
            save();
            start_peer(peer);
            links_changed();
            return link_for(relay, peer.code);
        }

        public void join_link(string link) throws Error {
            string relay, code;
            if (!parse_link(link, out relay, out code)) throw new IOError.INVALID_ARGUMENT(_("This is not a Sinty invitation link"));
            string pid = peer_id(code);
            var existing = peers[pid];
            if (existing != null) {
                if (existing.hosting) throw new IOError.INVALID_ARGUMENT(_("This is your own invitation link"));
                if (existing.client == null) start_peer(existing);
                return;
            }
            var peer = new NetPeer();
            peer.code = code;
            peer.id = pid;
            peer.relay = relay;
            peer.hosting = false;
            peer.created = get_real_time() / 1000000;
            peers[peer.id] = peer;
            save();
            start_peer(peer);
            links_changed();
        }

        public void forget_session(string session) {
            foreach (var peer in peers.values.to_array()) {
                if (peer.session == session) drop(peer);
            }
        }

        public void forget_person(string person) {
            var peer = peers[person];
            if (peer != null) drop(peer);
        }

        public void relay_changed() {
            foreach (var peer in peers.values) {
                if (peer.client != null) {
                    peer.client.stop();
                    peer.client = null;
                }
                if (service.relay_address != "") start_peer(peer);
            }
        }

        public Gee.Collection<NetPeer> all() {
            return peers.values;
        }

        private void start_peer(NetPeer peer) {
            if (peer.client != null) return;
            if (service.relay_address == "") return;
            peer.client = new RelayClient(service.id, peer.relay, peer.code, ROOM_LABEL, peer.hosting ? "host" : "guest");
            peer.client.stream_ready.connect((stream) => connect_stream.begin(peer, stream));
            peer.client.start();
        }

        private void drop(NetPeer peer) {
            var client = peer.client;
            var channel = peer.channel;
            if (channel != null && channel.open && client != null) {
                bool stopped = false;
                channel.closed.connect(() => {
                    Timeout.add_seconds(1, () => {
                        if (!stopped) client.stop();
                        stopped = true;
                        return Source.REMOVE;
                    });
                });
                Timeout.add_seconds(10, () => {
                    if (!stopped) client.stop();
                    stopped = true;
                    return Source.REMOVE;
                });
                channel.send(Collab.encode(bye()));
                channel.finish();
            } else {
                if (channel != null) channel.close();
                if (client != null) client.stop();
            }
            peer.client = null;
            peer.channel = null;
            peers.unset(peer.id);
            save();
            changed();
            links_changed();
        }

        private static Json.Object bye() {
            var o = new Json.Object();
            o.set_string_member("t", "bye");
            return o;
        }

        private async void connect_stream(NetPeer peer, SocketConnection stream) {
            if (peer.channel != null) peer.channel.close();
            peer.channel = null;
            TlsConnection tls;
            try {
                tls = yield Tls.handshake(stream, peer.hosting, service.own_certificate(), null, null);
            } catch (Error e) {
                debug("collab: link handshake failed: %s", e.message);
                return;
            }
            string own_fp = fingerprint(tls.certificate);
            string other_fp = fingerprint(tls.peer_certificate);
            string host_fp = peer.hosting ? own_fp : other_fp;
            string guest_fp = peer.hosting ? other_fp : own_fp;
            var channel = new NetChannel(tls);
            var hello = new Json.Object();
            hello.set_string_member("t", "hello");
            hello.set_string_member("name", service.name);
            hello.set_string_member("proof", proof(peer.code, peer.hosting, host_fp, guest_fp));
            channel.send(Collab.encode(hello));
            string? line = yield channel.read_one(HELLO_SECONDS);
            var answer = line != null ? Collab.decode(line) : null;
            if (answer == null || answer.get_string_member_with_default("t", "") != "hello"
                || answer.get_string_member_with_default("proof", "") != proof(peer.code, !peer.hosting, host_fp, guest_fp)) {
                debug("collab: the other side of a link did not prove it holds it");
                channel.close();
                return;
            }
            string name = Packet.filter_name(answer.get_string_member_with_default("name", ""));
            if (peer.pin != "" && peer.pin != other_fp) {
                channel.send(Collab.encode(bye()));
                channel.finish();
                return;
            }
            if (peer.pin == "" && peer.hosting) {
                ask_host(peer, channel, other_fp, name);
                return;
            }
            admit(peer, channel, other_fp, name);
        }

        private void ask_host(NetPeer peer, NetChannel channel, string fp, string name) {
            string who = name != "" ? name : _("Someone");
            bool decided = false;
            channel.closed.connect(() => decided = true);
            service.collab_ask(_("%s Wants to Join").printf(who),
                _("They opened your invitation link to “%s”. Only let them in if you sent it to them.").printf(peer.title),
                (action) => {
                    if (decided) return;
                    decided = true;
                    if (action != "accept") {
                        channel.send(Collab.encode(bye()));
                        channel.finish();
                        drop(peer);
                        return;
                    }
                    admit(peer, channel, fp, name);
                    admitted(peer.id, peer.session);
                });
        }

        private void admit(NetPeer peer, NetChannel channel, string fp, string name) {
            bool first = peer.pin == "";
            peer.pin = fp;
            if (name != "") peer.name = name;
            peer.seen = get_real_time() / 1000000;
            peer.channel = channel;
            channel.line.connect((text) => on_line(peer, channel, text));
            channel.closed.connect(() => {
                if (peer.channel != channel) return;
                peer.channel = null;
                changed();
            });
            channel.start();
            save();
            changed();
            if (first) links_changed();
            connected(peer.id);
        }

        private void on_line(NetPeer peer, NetChannel channel, string text) {
            var o = Collab.decode(text);
            if (o == null) return;
            switch (o.get_string_member_with_default("t", "")) {
                case "m":
                    if (!o.has_member("m") || o.get_member("m").get_node_type() != Json.NodeType.OBJECT) return;
                    peer.seen = get_real_time() / 1000000;
                    received(peer.id, o.get_object_member("m"));
                    break;
                case "bye":
                    channel.close();
                    drop(peer);
                    break;
                default:
                    break;
            }
        }

        private void expire() {
            int64 now = get_real_time() / 1000000;
            foreach (var peer in peers.values.to_array()) {
                bool unused = peer.pin == "" && now - peer.created > UNUSED_LINK_DAYS * 86400;
                bool idle = peer.pin != "" && !peer.open && now - int64.max(peer.seen, peer.created) > IDLE_DAYS * 86400;
                if (unused || idle) drop(peer);
            }
        }

        private void load() {
            if (!FileUtils.test(state_path, FileTest.EXISTS)) return;
            try {
                string text;
                FileUtils.get_contents(state_path, out text);
                var parser = new Json.Parser();
                parser.load_from_data(text);
                var root = parser.get_root();
                if (root == null || root.get_node_type() != Json.NodeType.ARRAY) return;
                foreach (var node in root.get_array().get_elements()) {
                    if (node.get_node_type() != Json.NodeType.OBJECT) continue;
                    var peer = NetPeer.from_json(node.get_object());
                    if (peer != null) peers[peer.id] = peer;
                }
            } catch (Error e) {
                warning("collab: %s: %s", state_path, e.message);
            }
        }

        public void start() {
            expire();
            foreach (var peer in peers.values) start_peer(peer);
        }

        private void save() {
            var arr = new Json.Array();
            foreach (var peer in peers.values) arr.add_object_element(peer.to_json());
            var node = new Json.Node(Json.NodeType.ARRAY);
            node.set_array(arr);
            var gen = new Json.Generator();
            gen.set_root(node);
            try {
                FileUtils.set_contents_full(state_path, gen.to_data(null), -1, FileSetContentsFlags.CONSISTENT, 0600);
            } catch (Error e) {
                warning("collab: %s: %s", state_path, e.message);
            }
        }
    }
}
