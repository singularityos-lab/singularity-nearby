namespace Singularity.Nearby {

    public delegate void BondSend(Device d, Packet p);

    public class Bond : Object {
        public const string PREFIX = "sinty.bond.";
        public const string ROOM = "sinty.bond.room";
        public const string CLIPKEY = "sinty.bond.clipkey";
        public const string OFFER = "sinty.bond.offer";
        public const string ANSWER = "sinty.bond.answer";
        public const string DATA = "sinty.bond.data";
        public const string ACK = "sinty.bond.ack";
        public const string END = "sinty.bond.end";
        public const string ROOM_LABEL = "sinty-bond";
        public const string[] CAPABILITIES = { ROOM, CLIPKEY, OFFER, ANSWER, DATA, ACK, END };
        public const int CHUNK = 256 * 1024;
        public const int64 WINDOW = 2 * 1024 * 1024;
        public const int ANSWER_SECONDS = 600;

        public ForeignHost host { get; construct; }
        private BondSend sender;
        private Gee.HashMap<string, BondOutgoing> outgoing = new Gee.HashMap<string, BondOutgoing>();
        private Gee.HashMap<string, BondIncoming> incoming = new Gee.HashMap<string, BondIncoming>();

        public Bond(ForeignHost host, owned BondSend sender) {
            Object(host: host);
            this.sender = (owned) sender;
        }

        public static bool supported_by(string[] capabilities) {
            return OFFER in capabilities && DATA in capabilities;
        }

        public void forget(Device d) {
            var sending = new Gee.ArrayList<BondOutgoing>();
            sending.add_all(outgoing.values);
            foreach (var o in sending) {
                if (o.device == d) o.fail(_("%s disconnected").printf(d.name));
            }
            var receiving = new Gee.ArrayList<BondIncoming>();
            receiving.add_all(incoming.values);
            foreach (var i in receiving) {
                if (i.device != d) continue;
                i.abort(_("%s disconnected").printf(d.name));
                incoming.unset(i.id);
            }
        }

        public async void send_files(Device d, Gee.List<File> files, Cancellable? cancellable, SendProgress progress) throws Error {
            var names = new Json.Array();
            var sizes = new Json.Array();
            var infos = new Gee.ArrayList<FileInfo>();
            int64 total = 0;
            foreach (var f in files) {
                var info = yield f.query_info_async(FileAttribute.STANDARD_SIZE + "," + FileAttribute.STANDARD_DISPLAY_NAME + "," + FileAttribute.STANDARD_TYPE,
                    FileQueryInfoFlags.NONE, Priority.DEFAULT, cancellable);
                if (info.get_file_type() != FileType.REGULAR) throw new IOError.NOT_REGULAR_FILE(_("%s is not a file").printf(info.get_display_name()));
                names.add_string_element(info.get_display_name());
                sizes.add_int_element(info.get_size());
                total += info.get_size();
                infos.add(info);
            }
            var o = new BondOutgoing(d);
            outgoing[o.id] = o;
            try {
                var offer = new Packet(OFFER).set_string("id", o.id);
                offer.body.set_array_member("names", names);
                offer.body.set_array_member("sizes", sizes);
                sender(d, offer);
                if (!(yield o.wait_answer(cancellable))) throw new IOError.PERMISSION_DENIED(o.error != "" ? o.error : _("%s declined").printf(d.name));
                int64 sent = 0;
                var buf = new uint8[CHUNK];
                for (int i = 0; i < files.size; i++) {
                    var input = yield files[i].read_async(Priority.DEFAULT, cancellable);
                    int64 size = infos[i].get_size();
                    int64 offset = 0;
                    while (offset < size) {
                        while (sent - o.acked > WINDOW) {
                            if (!(yield o.wait_ack(cancellable))) throw new IOError.CANCELLED(o.error != "" ? o.error : _("The transfer stopped"));
                        }
                        size_t got;
                        yield input.read_all_async(buf[0:(int) int64.min(CHUNK, size - offset)], Priority.DEFAULT, cancellable, out got);
                        if (got == 0) throw new IOError.PARTIAL_INPUT(_("%s became shorter while sending").printf(infos[i].get_display_name()));
                        if (o.failed) throw new IOError.CANCELLED(o.error);
                        sender(d, new Packet(DATA).set_string("id", o.id).set_int("index", i).set_int("offset", offset).set_string("data", Base64.encode(buf[0:got])));
                        offset += (int64) got;
                        sent += (int64) got;
                        progress(sent, total);
                    }
                }
                sender(d, new Packet(END).set_string("id", o.id).set_bool("ok", true));
                while (o.acked < total && !o.failed) {
                    if (!(yield o.wait_ack(cancellable))) break;
                }
                if (o.failed) throw new IOError.FAILED(o.error);
            } catch (Error e) {
                if (!o.failed) sender(d, new Packet(END).set_string("id", o.id).set_bool("ok", false).set_string("detail", e.message));
                throw e;
            } finally {
                outgoing.unset(o.id);
            }
        }

        public void handle(Device d, Packet p) {
            string id = p.get_string("id", "");
            if (id == "") return;
            switch (p.packet_type) {
                case OFFER:
                    receive_offer(d, id, p);
                    break;
                case ANSWER:
                    var o = outgoing[id];
                    if (o != null && o.device == d) o.answered(p.get_bool("accept"), p.get_string("detail", ""));
                    break;
                case ACK:
                    var o = outgoing[id];
                    if (o != null && o.device == d) o.ack(p.get_int("received"), p.get_bool("ok", true), p.get_string("detail", ""));
                    break;
                case DATA:
                    var i = incoming[id];
                    if (i != null && i.device == d) receive_data(i, p);
                    break;
                case END:
                    var i = incoming[id];
                    if (i != null && i.device == d) {
                        if (!p.get_bool("ok")) {
                            i.abort(p.get_string("detail", _("The sender stopped")));
                            incoming.unset(id);
                        } else {
                            i.ended = true;
                            finish_if_done(i);
                        }
                        break;
                    }
                    var o = outgoing[id];
                    if (o != null && o.device == d && !p.get_bool("ok")) o.fail(p.get_string("detail", _("The transfer stopped")));
                    break;
                default:
                    break;
            }
        }

        private void receive_offer(Device d, string id, Packet p) {
            var names = p.get_array("names");
            var sizes = p.get_array("sizes");
            if (names == null || sizes == null || names.get_length() == 0 || names.get_length() != sizes.get_length() || incoming.has_key(id)) {
                sender(d, new Packet(ANSWER).set_string("id", id).set_bool("accept", false));
                return;
            }
            var offer = new IncomingOffer("bond", d.name);
            offer.device_type = d.device_type;
            offer.peer_id = d.id;
            for (uint n = 0; n < names.get_length(); n++) offer.add_file(names.get_string_element(n), sizes.get_int_element(n));
            var i = new BondIncoming(d, id, offer);
            incoming[id] = i;
            uint guard = Timeout.add_seconds(ANSWER_SECONDS, () => {
                offer.decide(false);
                return Source.REMOVE;
            });
            if (d.record != null && d.record.always_allow_files) offer.decide(true);
            else host.offer(offer);
            offer.wait.begin((obj, r) => {
                bool ok = offer.wait.end(r);
                if (offer.decision != Decision.UNDECIDED) Source.remove(guard);
                if (!incoming.has_key(id)) return;
                sender(d, new Packet(ANSWER).set_string("id", id).set_bool("accept", ok));
                if (!ok) incoming.unset(id);
            });
        }

        private void receive_data(BondIncoming i, Packet p) {
            if (i.offer.decision != Decision.ACCEPTED) return;
            int index = (int) p.get_int("index", -1);
            if (index < 0 || index >= i.offer.files.size || index < i.index) {
                fail_incoming(i, _("Data out of order"));
                return;
            }
            try {
                while (index > i.index) i.close_current(host);
                var file = i.offer.files[index];
                if (p.get_int("offset", -1) != i.written) throw new IOError.INVALID_DATA(_("Data out of order"));
                uint8[] chunk = Base64.decode(p.get_string("data", ""));
                if (i.written + chunk.length > file.size) throw new IOError.INVALID_DATA(_("%s is larger than announced").printf(file.filename));
                i.write(chunk);
                i.received += chunk.length;
                host.offer_progress(i.offer, file, i.written);
                if (i.received - i.acked >= CHUNK * 4) {
                    i.acked = i.received;
                    sender(i.device, new Packet(ACK).set_string("id", i.id).set_int("received", i.received));
                }
            } catch (Error e) {
                fail_incoming(i, e.message);
            }
        }

        private void fail_incoming(BondIncoming i, string message) {
            sender(i.device, new Packet(ACK).set_string("id", i.id).set_int("received", i.received).set_bool("ok", false).set_string("detail", message));
            i.abort(message);
            incoming.unset(i.id);
            foreach (var f in i.offer.files) {
                if (!f.complete && !f.failed) {
                    f.failed = true;
                    host.offer_file_done(i.offer, f, false, message);
                }
            }
        }

        private void finish_if_done(BondIncoming i) {
            try {
                while (i.index < i.offer.files.size) i.close_current(host);
            } catch (Error e) {
                fail_incoming(i, e.message);
                return;
            }
            sender(i.device, new Packet(ACK).set_string("id", i.id).set_int("received", i.received));
            incoming.unset(i.id);
        }
    }

    public class BondOutgoing : Object {
        public string id = Uuid.string_random();
        public Device device;
        public bool answer_known = false;
        public bool accepted = false;
        public bool failed = false;
        public string error = "";
        public int64 acked = 0;
        private SourceFunc? waiter = null;

        public BondOutgoing(Device device) {
            this.device = device;
        }

        private void wake() {
            if (waiter == null) return;
            var cb = (owned) waiter;
            waiter = null;
            Idle.add((owned) cb);
        }

        public void answered(bool ok, string detail) {
            answer_known = true;
            accepted = ok;
            if (!ok) error = detail;
            wake();
        }

        public void ack(int64 received, bool ok, string detail) {
            if (received > acked) acked = received;
            if (!ok) fail(detail);
            wake();
        }

        public void fail(string message) {
            failed = true;
            error = message;
            answer_known = true;
            wake();
        }

        public async bool wait_answer(Cancellable? cancellable) {
            ulong handler = 0;
            if (cancellable != null) handler = cancellable.connect(() => fail(_("Cancelled")));
            while (!answer_known) {
                waiter = wait_answer.callback;
                yield;
            }
            if (cancellable != null) cancellable.disconnect(handler);
            return accepted && !failed;
        }

        public async bool wait_ack(Cancellable? cancellable) {
            if (failed) return false;
            ulong handler = 0;
            if (cancellable != null) handler = cancellable.connect(() => fail(_("Cancelled")));
            uint guard = Timeout.add_seconds(120, () => {
                fail(_("%s stopped answering").printf(device.name));
                return Source.REMOVE;
            });
            waiter = wait_ack.callback;
            yield;
            if (!failed) Source.remove(guard);
            if (cancellable != null) cancellable.disconnect(handler);
            return !failed;
        }
    }

    public class BondIncoming : Object {
        public Device device;
        public string id;
        public IncomingOffer offer;
        public int index = 0;
        public int64 written = 0;
        public int64 received = 0;
        public int64 acked = 0;
        public bool ended = false;
        private FileOutputStream? stream = null;

        public BondIncoming(Device device, string id, IncomingOffer offer) {
            this.device = device;
            this.id = id;
            this.offer = offer;
        }

        public void write(uint8[] data) throws Error {
            var file = offer.files[index];
            if (stream == null) stream = File.new_for_path(file.staging).replace(null, false, FileCreateFlags.PRIVATE, null);
            size_t n;
            stream.write_all(data, out n, null);
            written += (int64) n;
        }

        public void close_current(ForeignHost host) throws Error {
            var file = offer.files[index];
            if (stream == null) stream = File.new_for_path(file.staging).replace(null, false, FileCreateFlags.PRIVATE, null);
            stream.close(null);
            stream = null;
            if (written != file.size) {
                file.failed = true;
                FileUtils.remove(file.staging);
                throw new IOError.PARTIAL_INPUT(_("%s arrived incomplete").printf(file.filename));
            }
            file.complete = true;
            host.offer_file_done(offer, file, true, "");
            index++;
            written = 0;
        }

        public void abort(string message) {
            if (stream != null) {
                try {
                    stream.close(null);
                } catch (Error e) {
                }
            }
            stream = null;
            foreach (var f in offer.files) if (!f.complete) FileUtils.remove(f.staging);
            offer.cancel();
        }
    }

    public class ClipBox : Object {
        public const string LABEL = "sinty-clipboard-box";
        public const int MAX_TEXT = 64 * 1024;
        public const int RETRY_MAX = 300;

        public string base_url { get; construct; }
        public Bytes key { get; construct; }
        public string device_id { get; construct; }
        public string box { get; private set; }

        private Soup.Session session = new Soup.Session();
        private Soup.WebsocketConnection? ws = null;
        private Cancellable cancel = new Cancellable();
        private uint retry_source = 0;
        private int retry = 5;
        private bool stopped = false;
        private int64 newest = 0;

        public signal void received(string text, string from_name, int64 stamp);

        public ClipBox(string base_url, Bytes key, string device_id) {
            Object(base_url: base_url, key: key, device_id: device_id);
        }

        construct {
            box = Checksum.compute_for_bytes(ChecksumType.SHA256, NearbyCrypto.hmac_sha256(key, new Bytes(LABEL.data)));
        }

        public static Bytes? decode_key(string text) {
            if (text == "") return null;
            uint8[] raw = Base64.decode(text);
            return raw.length == 32 ? new Bytes(raw) : null;
        }

        public bool connected {
            get { return ws != null && ws.state == Soup.WebsocketState.OPEN; }
        }

        public void start() {
            connect_ws.begin();
        }

        public void stop() {
            stopped = true;
            cancel.cancel();
            if (retry_source != 0) Source.remove(retry_source);
            retry_source = 0;
            if (ws != null && ws.state == Soup.WebsocketState.OPEN) ws.close(1000, null);
            ws = null;
        }

        private async void connect_ws() {
            if (stopped) return;
            string root = base_url.has_suffix("/") ? base_url.substring(0, base_url.length - 1) : base_url;
            var msg = new Soup.Message("GET", "%s/v1/box/%s".printf(root, box));
            if (msg == null) return;
            try {
                ws = yield session.websocket_connect_async(msg, null, null, Priority.DEFAULT, cancel);
            } catch (Error e) {
                debug("nearby: clipboard box unreachable: %s", e.message);
                schedule_retry();
                return;
            }
            retry = 5;
            ws.keepalive_interval = 30;
            ws.max_incoming_payload_size = 256 * 1024;
            ws.message.connect(on_message);
            ws.closed.connect(() => {
                ws = null;
                schedule_retry();
            });
        }

        private void schedule_retry() {
            if (stopped || retry_source != 0) return;
            retry_source = Timeout.add_seconds(retry, () => {
                retry_source = 0;
                connect_ws.begin();
                return Source.REMOVE;
            });
            retry = int.min(retry * 2, RETRY_MAX);
        }

        public bool publish(string text, string from_name, int minutes) {
            if (!connected || text == "" || text.length > MAX_TEXT) return false;
            var o = new Json.Object();
            o.set_string_member("text", text);
            o.set_string_member("from", device_id);
            o.set_string_member("name", from_name);
            int64 now = get_real_time() / 1000;
            o.set_int_member("stamp", now);
            o.set_int_member("expires", now + (int64) minutes * 60000);
            var node = new Json.Node(Json.NodeType.OBJECT);
            node.set_object(o);
            var gen = new Json.Generator();
            gen.set_root(node);
            try {
                var sealed_data = NearbyCrypto.gcm_seal(key, new Bytes(gen.to_data(null).data), new Bytes(box.data));
                var frame = new ByteArray();
                uint32 ttl = (uint32) minutes * 60;
                frame.append({ (uint8) (ttl >> 24), (uint8) (ttl >> 16), (uint8) (ttl >> 8), (uint8) ttl });
                frame.append(sealed_data.get_data());
                ws.send_binary(frame.data);
                newest = int64.max(newest, now);
                return true;
            } catch (Error e) {
                warning("nearby: cannot seal the clipboard: %s", e.message);
                return false;
            }
        }

        private void on_message(int type, Bytes data) {
            if (type != Soup.WebsocketDataType.BINARY) return;
            unowned uint8[] d = data.get_data();
            if (d.length < 8 + 28) return;
            try {
                var plain = NearbyCrypto.gcm_open(key, new Bytes(d[8:d.length]), new Bytes(box.data));
                var parser = new Json.Parser();
                unowned uint8[] p = plain.get_data();
                parser.load_from_data((string) p, p.length);
                var root = parser.get_root();
                if (root == null || root.get_node_type() != Json.NodeType.OBJECT) return;
                var o = root.get_object();
                if (o.get_string_member_with_default("from", "") == device_id) return;
                int64 stamp = o.get_int_member_with_default("stamp", 0);
                int64 now = get_real_time() / 1000;
                if (o.get_int_member_with_default("expires", 0) <= now || stamp <= newest) return;
                string text = o.get_string_member_with_default("text", "");
                if (text == "") return;
                newest = stamp;
                received(text, o.get_string_member_with_default("name", ""), stamp);
            } catch (Error e) {
                debug("nearby: clipboard item rejected: %s", e.message);
            }
        }
    }
}
