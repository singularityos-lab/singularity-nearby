namespace Singularity.Nearby {

    public class QuickShare : ForeignProtocol {
        public const string SERVICE = "_fc9f5ed42c8a._tcp.local";
        public const string GROUP = "224.0.0.251";
        public const uint16 MDNS_PORT = 5353;
        public const int DEVICE_PHONE = 1;
        public const int DEVICE_TABLET = 2;
        public const int DEVICE_COMPUTER = 3;
        public const int DECIDE_SECONDS = 60;

        public int port { get; private set; default = 0; }
        public int wanted_port { get; construct; }
        public string endpoint_id { get; private set; }

        private SocketService? listener = null;
        private Socket? mdns = null;
        private SocketSource? mdns_source = null;
        private uint announce_source = 0;
        private uint8[] endpoint_random;
        private Gee.HashMap<string, ForeignPeer> peers = new Gee.HashMap<string, ForeignPeer>();

        public QuickShare(ForeignHost host, int port) {
            Object(host: host, wanted_port: port);
        }

        construct {
            const string ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
            var sb = new StringBuilder();
            for (int i = 0; i < 4; i++) sb.append_c(ALPHABET[Random.int_range(0, ALPHABET.length)]);
            endpoint_id = sb.str;
            endpoint_random = new uint8[16];
            for (int i = 0; i < 16; i++) endpoint_random[i] = (uint8) Random.int_range(0, 256);
        }

        public override string id { get { return "quickshare"; } }

        public override bool start() {
            try {
                listener = new SocketService();
                if (wanted_port > 0) {
                    listener.add_inet_port((uint16) wanted_port, null);
                    port = wanted_port;
                } else {
                    port = listener.add_any_inet_port(null);
                }
                listener.incoming.connect((conn) => {
                    serve.begin(conn);
                    return true;
                });
                listener.start();
            } catch (Error e) {
                warning("quickshare: cannot listen: %s", e.message);
                listener = null;
                return false;
            }
            open_mdns();
            visibility_changed();
            return true;
        }

        public override void stop() {
            if (announce_source != 0) Source.remove(announce_source);
            announce_source = 0;
            if (listener != null) listener.stop();
            listener = null;
            if (mdns_source != null) mdns_source.destroy();
            mdns_source = null;
            if (mdns != null) {
                try {
                    mdns.close();
                } catch (Error e) {
                }
            }
            mdns = null;
        }

        public override void visibility_changed() {
            if (announce_source != 0) Source.remove(announce_source);
            announce_source = 0;
            if (!host.visible_to_everyone()) {
                send_mdns(build_answer(0));
                return;
            }
            send_mdns(build_answer(120));
            announce_source = Timeout.add_seconds(60, () => {
                send_mdns(build_answer(120));
                return Source.CONTINUE;
            });
        }

        public override void scan() {
            var b = new ByteArray();
            put16(b, 0);
            put16(b, 0);
            put16(b, 1);
            put16(b, 0);
            put16(b, 0);
            put16(b, 0);
            DnsName.write(b, SERVICE);
            put16(b, 12);
            put16(b, 1);
            send_mdns(b);
        }

        public uint8[] endpoint_info() {
            string t = host.own_type();
            int kind = t == "phone" ? DEVICE_PHONE : (t == "tablet" ? DEVICE_TABLET : DEVICE_COMPUTER);
            var b = new ByteArray();
            b.append({ (uint8) (kind << 1) });
            b.append(endpoint_random);
            uint8[] name = host.own_name().data;
            int len = int.min(name.length, 255);
            b.append({ (uint8) len });
            b.append(name[0:len]);
            return b.data;
        }

        public static bool parse_endpoint_info(uint8[] data, out string name, out string device_type) {
            name = "";
            device_type = "phone";
            if (data.length < 1) return false;
            int kind = (data[0] & 7) >> 1;
            device_type = kind == DEVICE_COMPUTER ? "computer" : (kind == DEVICE_TABLET ? "tablet" : "phone");
            if (data.length > 17) {
                int len = data[17];
                if (data.length >= 18 + len) name = Packet.filter_name(((string) data[18:18 + len]).make_valid(len));
            }
            return true;
        }

        public string instance_name() {
            var b = new ByteArray();
            b.append({ 0x23 });
            b.append(endpoint_id.data);
            b.append({ 0xFC, 0x9F, 0x5E, 0x00, 0x00 });
            return QuickShareWire.base64url(b.data);
        }

        private static void put16(ByteArray b, uint16 v) {
            b.append({ (uint8) (v >> 8), (uint8) (v & 0xff) });
        }

        private static void put32(ByteArray b, uint32 v) {
            b.append({ (uint8) (v >> 24), (uint8) (v >> 16), (uint8) (v >> 8), (uint8) v });
        }

        private static uint16 get16(uint8[] d, int p) {
            return (uint16) ((d[p] << 8) | d[p + 1]);
        }

        private void record_header(ByteArray b, string name, uint16 type, bool flush, uint32 ttl) {
            DnsName.write(b, name);
            put16(b, type);
            put16(b, flush ? 0x8001 : 0x0001);
            put32(b, ttl);
        }

        private string host_label() {
            return "sinty-" + endpoint_id.down() + ".local";
        }

        private ByteArray build_answer(uint32 ttl) {
            string[] addresses = {};
            foreach (string entry in NearbyNetif.list()) addresses += entry.split("\t")[1];
            string inst = instance_name() + "." + SERVICE;
            var b = new ByteArray();
            put16(b, 0);
            put16(b, 0x8400);
            put16(b, 0);
            put16(b, 3);
            put16(b, 0);
            put16(b, (uint16) addresses.length);
            record_header(b, SERVICE, 12, false, ttl);
            var ptr = new ByteArray();
            DnsName.write(ptr, inst);
            put16(b, (uint16) ptr.len);
            b.append(ptr.data);
            record_header(b, inst, 33, true, ttl);
            var srv = new ByteArray();
            put16(srv, 0);
            put16(srv, 0);
            put16(srv, (uint16) port);
            DnsName.write(srv, host_label());
            put16(b, (uint16) srv.len);
            b.append(srv.data);
            record_header(b, inst, 16, true, ttl);
            var txt = new ByteArray();
            string item = "n=" + QuickShareWire.base64url(endpoint_info());
            uint8 len = (uint8) int.min(item.length, 255);
            txt.append({ len });
            txt.append(item.data[0:len]);
            put16(b, (uint16) txt.len);
            b.append(txt.data);
            foreach (string a in addresses) {
                record_header(b, host_label(), 1, true, ttl);
                put16(b, 4);
                b.append(new InetAddress.from_string(a).to_bytes()[0:4]);
            }
            return b;
        }

        private void open_mdns() {
            try {
                mdns = new Socket(SocketFamily.IPV4, SocketType.DATAGRAM, SocketProtocol.UDP);
                mdns.set_option(1, 15, 1);
                mdns.bind(new InetSocketAddress(new InetAddress.any(SocketFamily.IPV4), MDNS_PORT), true);
                mdns.multicast_loopback = true;
                var group = new InetAddress.from_string(GROUP);
                bool joined = false;
                foreach (string entry in NearbyNetif.list()) {
                    try {
                        mdns.join_multicast_group(group, false, entry.split("\t")[0]);
                        joined = true;
                    } catch (Error e) {
                    }
                }
                if (!joined) mdns.join_multicast_group(group, false, null);
                mdns_source = mdns.create_source(IOCondition.IN, null);
                mdns_source.set_callback((s, cond) => {
                    receive_mdns();
                    return Source.CONTINUE;
                });
                mdns_source.attach(MainContext.get_thread_default());
            } catch (Error e) {
                warning("quickshare: mDNS: %s", e.message);
                mdns = null;
            }
        }

        private void send_mdns(ByteArray b) {
            if (mdns == null) return;
            var target = new InetSocketAddress.from_string(GROUP, MDNS_PORT);
            bool sent = false;
            foreach (string entry in NearbyNetif.list()) {
                string[] f = entry.split("\t");
                try {
                    var s = new Socket(SocketFamily.IPV4, SocketType.DATAGRAM, SocketProtocol.UDP);
                    s.multicast_ttl = 255;
                    s.multicast_loopback = true;
                    s.bind(new InetSocketAddress.from_string(f[1], 0), false);
                    s.send_to(target, b.data);
                    s.close();
                    sent = true;
                } catch (Error e) {
                    debug("quickshare: mDNS on %s: %s", f[0], e.message);
                }
            }
            if (sent) return;
            try {
                mdns.send_to(target, b.data);
            } catch (Error e) {
                debug("quickshare: mDNS: %s", e.message);
            }
        }

        private void receive_mdns() {
            var buf = new uint8[9000];
            SocketAddress from;
            ssize_t n;
            try {
                n = mdns.receive_from(out from, buf);
            } catch (Error e) {
                return;
            }
            var sender = from as InetSocketAddress;
            if (sender == null || n < 12) return;
            parse_mdns(buf[0:n], sender.address);
        }

        public void parse_mdns(uint8[] d, InetAddress sender) {
            uint16 flags = get16(d, 2);
            int qd = get16(d, 4);
            int an = get16(d, 6) + get16(d, 8) + get16(d, 10);
            int p = 12;
            bool asked = false;
            for (int i = 0; i < qd; i++) {
                string? name = DnsName.read(d, ref p);
                if (name == null || p + 4 > d.length) return;
                uint16 qtype = get16(d, p);
                p += 4;
                if (name.down() == SERVICE && (qtype == 12 || qtype == 255)) asked = true;
            }
            if ((flags & 0x8000) == 0) {
                if (asked && host.visible_to_everyone()) send_mdns(build_answer(120));
                return;
            }
            var ports = new Gee.HashMap<string, int>();
            var targets = new Gee.HashMap<string, string>();
            var infos = new Gee.HashMap<string, string>();
            var ttls = new Gee.HashMap<string, uint32>();
            var hosts = new Gee.HashMap<string, string>();
            var instances = new Gee.ArrayList<string>();
            for (int i = 0; i < an; i++) {
                string? name = DnsName.read(d, ref p);
                if (name == null || p + 10 > d.length) return;
                uint16 type = get16(d, p);
                uint32 ttl = ((uint32) d[p + 4] << 24) | ((uint32) d[p + 5] << 16) | ((uint32) d[p + 6] << 8) | d[p + 7];
                int rdlen = get16(d, p + 8);
                p += 10;
                if (p + rdlen > d.length) return;
                int rd = p;
                if (type == 12 && name.down() == SERVICE) {
                    int q = rd;
                    string? target = DnsName.read(d, ref q);
                    if (target != null) {
                        instances.add(target);
                        ttls[target.down()] = ttl;
                    }
                } else if (type == 33 && rdlen >= 7) {
                    ports[name.down()] = get16(d, rd + 4);
                    int q = rd + 6;
                    string? target = DnsName.read(d, ref q);
                    if (target != null) targets[name.down()] = target.down();
                    if (!instances.contains(name)) instances.add(name);
                    ttls[name.down()] = ttl;
                } else if (type == 16) {
                    int q = rd;
                    while (q < rd + rdlen) {
                        int len = d[q];
                        if (q + 1 + len > rd + rdlen) break;
                        string item = ((string) d[q + 1:q + 1 + len]).make_valid(len);
                        if (item.has_prefix("n=")) infos[name.down()] = item.substring(2);
                        q += 1 + len;
                    }
                } else if (type == 1 && rdlen == 4) {
                    hosts[name.down()] = "%u.%u.%u.%u".printf(d[rd], d[rd + 1], d[rd + 2], d[rd + 3]);
                }
                p += rdlen;
            }
            foreach (string inst in instances) {
                string key = inst.down();
                if (!key.has_suffix("." + SERVICE)) continue;
                string label = inst.substring(0, inst.length - SERVICE.length - 1);
                if (label == instance_name()) continue;
                uint8[]? raw = QuickShareWire.unbase64url(label);
                if (raw == null || raw.length < 8 || raw[0] != 0x23 || raw[5] != 0xFC || raw[6] != 0x9F || raw[7] != 0x5E) continue;
                string endpoint = ((string) raw[1:5]).make_valid(4);
                string pid = "quickshare:" + endpoint;
                if (ttls.has_key(key) && ttls[key] == 0) {
                    peers.unset(pid);
                    continue;
                }
                if (!ports.has_key(key) || !infos.has_key(key)) {
                    query_instance(inst);
                    continue;
                }
                uint8[]? info = QuickShareWire.unbase64url(infos[key]);
                if (info == null) continue;
                string name, kind;
                if (!parse_endpoint_info(info, out name, out kind)) continue;
                var peer = peers[pid];
                if (peer == null) {
                    peer = new ForeignPeer(pid, id);
                    peers[pid] = peer;
                }
                peer.name = name != "" ? name : _("Android Device");
                peer.device_type = kind;
                string? target = targets[key];
                peer.address = target != null && hosts.has_key(target) ? hosts[target] : sender.to_string();
                peer.port = ports[key];
                peer.endpoint_info = new Bytes(info);
                peer.touch();
                host.peer_seen(peer);
            }
        }

        private void query_instance(string inst) {
            var b = new ByteArray();
            put16(b, 0);
            put16(b, 0);
            put16(b, 2);
            put16(b, 0);
            put16(b, 0);
            put16(b, 0);
            DnsName.write(b, inst);
            put16(b, 33);
            put16(b, 1);
            DnsName.write(b, inst);
            put16(b, 16);
            put16(b, 1);
            send_mdns(b);
        }

        private async void serve(SocketConnection conn) {
            if (!host.visible_to_everyone()) {
                try {
                    conn.close();
                } catch (Error e) {
                }
                return;
            }
            var wire = new QuickShareWire(conn, false);
            IncomingOffer? offer = null;
            try {
                var first = yield wire.read_frame(null);
                int type;
                var v1 = QuickShareWire.parse_offline(first, out type);
                if (type != QuickShareWire.FRAME_CONNECTION_REQUEST) throw new QuickShareError.PROTOCOL("expected a connection request");
                var request = v1.message(2);
                string sender = "", kind = "phone", endpoint = "";
                if (request != null) {
                    var info = request.bytes(6);
                    if (info != null) parse_endpoint_info(info.get_data(), out sender, out kind);
                    if (sender == "") sender = Packet.filter_name(request.text(2));
                    endpoint = request.text(1);
                }
                if (sender == "") sender = _("Android Device");
                var hello = yield wire.read_frame(null);
                yield wire.handshake_server(hello, null);
                var response = yield wire.read_frame(null);
                QuickShareWire.parse_offline(response, out type);
                if (type != QuickShareWire.FRAME_CONNECTION_RESPONSE) throw new QuickShareError.PROTOCOL("expected the connection answer");
                yield wire.write_frame(QuickShareWire.connection_response(true).data, null);
                yield wire.send_paired_key_encryption(null);
                offer = new IncomingOffer(id, sender);
                offer.device_type = kind;
                offer.pin = wire.auth_pin;
                if (endpoint != "") offer.peer_id = "quickshare:" + endpoint;
                yield receive_loop(wire, offer);
            } catch (Error e) {
                debug("quickshare: incoming: %s", e.message);
                if (offer != null) {
                    if (offer.decision == Decision.UNDECIDED) offer.cancel();
                    foreach (var f in offer.files) {
                        if (f.complete || f.failed) continue;
                        f.failed = true;
                        FileUtils.remove(f.staging);
                        if (offer.decision == Decision.ACCEPTED) host.offer_file_done(offer, f, false, e.message);
                    }
                }
            } finally {
                wire.close();
            }
        }

        private async void receive_loop(QuickShareWire wire, IncomingOffer offer) throws Error {
            var by_payload = new Gee.HashMap<string, IncomingFile>();
            var outputs = new Gee.HashMap<string, FileOutputStream>();
            var written = new Gee.HashMap<string, int64?>();
            int64 text_payload = -1;
            bool introduced = false;
            int remaining = 0;
            while (true) {
                var plain = yield wire.read_secure(offer.cancellable);
                int type;
                var v1 = QuickShareWire.parse_offline(plain, out type);
                if (type == QuickShareWire.FRAME_KEEP_ALIVE) {
                    yield wire.send_keep_alive(null);
                    continue;
                }
                if (type == QuickShareWire.FRAME_DISCONNECTION) {
                    if (remaining > 0 && offer.decision == Decision.ACCEPTED) throw new QuickShareError.CANCELLED(_("The sender stopped"));
                    return;
                }
                if (type != QuickShareWire.FRAME_PAYLOAD_TRANSFER) continue;
                var transfer = v1.message(4);
                if (transfer == null) continue;
                var header = transfer.message(2);
                if (header == null) continue;
                string pid = header.int(1).to_string();
                if (header.uint(2) == QuickShareWire.PAYLOAD_FILE) {
                    var file = by_payload[pid];
                    var chunk = transfer.message(3);
                    if (file == null || chunk == null || offer.decision != Decision.ACCEPTED) throw new QuickShareError.PROTOCOL("unexpected file data");
                    var stream = outputs[pid];
                    if (stream == null) {
                        stream = File.new_for_path(file.staging).replace(null, false, FileCreateFlags.PRIVATE, null);
                        outputs[pid] = stream;
                        written[pid] = 0;
                    }
                    var body = chunk.bytes(3);
                    if (body != null && body.get_size() > 0) {
                        if (chunk.int(2) != written[pid]) throw new QuickShareError.PROTOCOL("file data out of order");
                        size_t n;
                        yield stream.write_all_async(body.get_data(), Priority.DEFAULT, null, out n);
                        written[pid] = written[pid] + (int64) n;
                        if (file.size >= 0 && written[pid] > file.size) throw new QuickShareError.PROTOCOL("%s is larger than announced", file.filename);
                        host.offer_progress(offer, file, written[pid]);
                    }
                    if ((chunk.uint(1) & QuickShareWire.CHUNK_LAST) != 0) {
                        yield stream.close_async(Priority.DEFAULT, null);
                        outputs.unset(pid);
                        bool ok = file.size < 0 || written[pid] == file.size;
                        if (ok) {
                            file.complete = true;
                            host.offer_file_done(offer, file, true, "");
                        } else {
                            file.failed = true;
                            FileUtils.remove(file.staging);
                            host.offer_file_done(offer, file, false, _("%s arrived incomplete").printf(file.filename));
                        }
                        remaining--;
                        if (remaining <= 0) {
                            yield wire.send_disconnection(null);
                            return;
                        }
                    }
                    continue;
                }
                int64 got_id;
                var data = wire.collect_bytes(transfer, out got_id);
                if (data == null) continue;
                if (got_id == text_payload && text_payload != -1) {
                    unowned uint8[] t = data.get_data();
                    offer.text = ((string) t).make_valid(t.length);
                    host.offer_text(offer);
                    remaining--;
                    if (remaining <= 0) {
                        yield wire.send_disconnection(null);
                        return;
                    }
                    continue;
                }
                int stype;
                var frame = QuickShareWire.sharing_frame(data, out stype);
                if (frame == null) continue;
                switch (stype) {
                    case QuickShareWire.SHARING_PAIRED_KEY_ENCRYPTION:
                        yield wire.send_paired_key_result(null);
                        break;
                    case QuickShareWire.SHARING_PAIRED_KEY_RESULT:
                        break;
                    case QuickShareWire.SHARING_CANCEL:
                        throw new QuickShareError.CANCELLED(_("The sender cancelled"));
                    case QuickShareWire.SHARING_INTRODUCTION:
                        if (introduced) throw new QuickShareError.PROTOCOL("second introduction");
                        introduced = true;
                        var intro = frame.message(2);
                        if (intro == null) throw new QuickShareError.PROTOCOL("empty introduction");
                        foreach (var fm in intro.messages(1)) {
                            var f = offer.add_file(fm.text(1, "file"), fm.int(4, -1));
                            by_payload[fm.int(3).to_string()] = f;
                        }
                        var texts = intro.messages(2);
                        if (texts.size > 0 && offer.files.size == 0) {
                            text_payload = texts[0].int(4);
                            offer.text = texts[0].text(2);
                        }
                        remaining = offer.files.size + (text_payload != -1 ? 1 : 0);
                        if (remaining == 0) {
                            var reject = new ProtoWriter();
                            reject.uint(1, 4);
                            yield wire.send_sharing(QuickShareWire.SHARING_RESPONSE, 3, reject, null);
                            throw new QuickShareError.DECLINED("nothing this device can receive");
                        }
                        host.offer(offer);
                        uint guard = Timeout.add_seconds(DECIDE_SECONDS * 10, () => {
                            offer.decide(false);
                            return Source.REMOVE;
                        });
                        bool keep = true;
                        keep_alive_while_waiting.begin(wire, offer, () => keep);
                        bool ok = yield offer.wait();
                        keep = false;
                        if (offer.decision != Decision.UNDECIDED) Source.remove(guard);
                        var answer = new ProtoWriter();
                        answer.uint(1, ok ? QuickShareWire.RESPONSE_ACCEPT : QuickShareWire.RESPONSE_REJECT);
                        yield wire.send_sharing(QuickShareWire.SHARING_RESPONSE, 3, answer, null);
                        if (!ok) {
                            yield wire.send_disconnection(null);
                            return;
                        }
                        break;
                    default:
                        break;
                }
            }
        }

        private delegate bool StillWaiting();

        private async void keep_alive_while_waiting(QuickShareWire wire, IncomingOffer offer, owned StillWaiting waiting) {
            while (waiting() && offer.decision == Decision.UNDECIDED) {
                Timeout.add_seconds(10, keep_alive_while_waiting.callback);
                yield;
                if (!waiting() || offer.decision != Decision.UNDECIDED) break;
                try {
                    yield wire.send_keep_alive(null);
                } catch (Error e) {
                    offer.cancel();
                    return;
                }
            }
        }

        public override async void send(ForeignPeer peer, Gee.List<File> files, string? text, Cancellable? cancellable, SendProgress progress) throws Error {
            int64 total = 0;
            Gee.List<FileInfo>? infos = null;
            if (text == null) infos = yield describe(files, out total);
            else total = text.data.length;
            var client = new SocketClient();
            client.timeout = 10;
            var conn = yield client.connect_to_host_async(peer.address, (uint16) peer.port, cancellable);
            var wire = new QuickShareWire(conn, true);
            try {
                var request = new ProtoWriter();
                request.text(1, endpoint_id);
                request.text(2, host.own_name());
                request.uint(5, QuickShareWire.MEDIUM_WIFI_LAN);
                request.bytes(6, endpoint_info());
                yield wire.write_frame(QuickShareWire.offline(QuickShareWire.FRAME_CONNECTION_REQUEST, 2, request).data, cancellable);
                yield wire.handshake_client(cancellable);
                yield wire.write_frame(QuickShareWire.connection_response(true).data, cancellable);
                int type;
                var reply = yield wire.read_frame(cancellable);
                var resp_v1 = QuickShareWire.parse_offline(reply, out type);
                if (type != QuickShareWire.FRAME_CONNECTION_RESPONSE) throw new QuickShareError.PROTOCOL("expected the connection answer");
                var resp = resp_v1.message(3);
                if (resp == null || resp.uint(3, QuickShareWire.RESPONSE_ACCEPT) != QuickShareWire.RESPONSE_ACCEPT) throw new QuickShareError.DECLINED(_("%s refused the connection").printf(peer.name));
                yield wire.send_paired_key_encryption(cancellable);
                var ids = new Gee.ArrayList<int64?>();
                bool introduced = false;
                while (true) {
                    var plain = yield wire.read_secure(cancellable);
                    var v1 = QuickShareWire.parse_offline(plain, out type);
                    if (type == QuickShareWire.FRAME_KEEP_ALIVE) {
                        yield wire.send_keep_alive(cancellable);
                        continue;
                    }
                    if (type == QuickShareWire.FRAME_DISCONNECTION) throw new QuickShareError.DECLINED(_("%s closed the connection").printf(peer.name));
                    if (type != QuickShareWire.FRAME_PAYLOAD_TRANSFER) continue;
                    var transfer = v1.message(4);
                    if (transfer == null) continue;
                    int64 got_id;
                    var data = wire.collect_bytes(transfer, out got_id);
                    if (data == null) continue;
                    int stype;
                    var frame = QuickShareWire.sharing_frame(data, out stype);
                    if (frame == null) continue;
                    if (stype == QuickShareWire.SHARING_PAIRED_KEY_ENCRYPTION) {
                        yield wire.send_paired_key_result(cancellable);
                        continue;
                    }
                    if (stype == QuickShareWire.SHARING_PAIRED_KEY_RESULT && !introduced) {
                        introduced = true;
                        var intro = new ProtoWriter();
                        if (text != null) {
                            int64 pid = QuickShareWire.random_id();
                            ids.add(pid);
                            var tm = new ProtoWriter();
                            tm.text(2, text.length > 40 ? text.substring(0, text.index_of_nth_char(40)) : text);
                            tm.uint(3, text.has_prefix("http://") || text.has_prefix("https://") ? 2 : 1);
                            tm.int(4, pid);
                            tm.int(5, text.data.length);
                            tm.int(6, QuickShareWire.random_id());
                            intro.message(2, tm);
                        } else {
                            for (int i = 0; i < files.size; i++) {
                                int64 pid = QuickShareWire.random_id();
                                ids.add(pid);
                                string mime = mime_of(infos[i]);
                                var fm = new ProtoWriter();
                                fm.text(1, infos[i].get_display_name());
                                fm.uint(2, mime.has_prefix("image/") ? 1 : (mime.has_prefix("video/") ? 2 : (mime.has_prefix("audio/") ? 4 : 0)));
                                fm.int(3, pid);
                                fm.int(4, infos[i].get_size());
                                fm.text(5, mime);
                                fm.int(6, QuickShareWire.random_id());
                                intro.message(1, fm);
                            }
                        }
                        yield wire.send_sharing(QuickShareWire.SHARING_INTRODUCTION, 2, intro, cancellable);
                        continue;
                    }
                    if (stype == QuickShareWire.SHARING_CANCEL) throw new QuickShareError.DECLINED(_("%s cancelled").printf(peer.name));
                    if (stype != QuickShareWire.SHARING_RESPONSE) continue;
                    var answer = frame.message(3);
                    if (answer == null || answer.uint(1) != QuickShareWire.RESPONSE_ACCEPT) throw new QuickShareError.DECLINED(_("%s declined").printf(peer.name));
                    break;
                }
                if (text != null) {
                    yield send_text_payload(wire, ids[0], text, cancellable);
                    progress(total, total);
                } else {
                    int64 before = 0;
                    for (int i = 0; i < files.size; i++) {
                        var input = yield files[i].read_async(Priority.DEFAULT, cancellable);
                        int64 base_done = before;
                        yield wire.send_file(ids[i], input, infos[i].get_size(), infos[i].get_display_name(), cancellable, (done, size) => progress(base_done + done, total));
                        before += infos[i].get_size();
                    }
                }
                yield wire.send_disconnection(cancellable);
            } finally {
                wire.close();
            }
        }

        private async void send_text_payload(QuickShareWire wire, int64 pid, string text, Cancellable? cancellable) throws Error {
            var header = new ProtoWriter();
            header.int(1, pid);
            header.uint(2, QuickShareWire.PAYLOAD_BYTES);
            header.int(3, text.data.length);
            header.flag(4, false);
            var chunk = new ProtoWriter();
            chunk.uint(1, 0);
            chunk.int(2, 0);
            chunk.bytes(3, text.data);
            var transfer = new ProtoWriter();
            transfer.uint(1, QuickShareWire.PACKET_DATA);
            transfer.message(2, header);
            transfer.message(3, chunk);
            yield wire.send_secure(QuickShareWire.offline(QuickShareWire.FRAME_PAYLOAD_TRANSFER, 4, transfer), cancellable);
            var last = new ProtoWriter();
            last.uint(1, QuickShareWire.CHUNK_LAST);
            last.int(2, text.data.length);
            var end = new ProtoWriter();
            end.uint(1, QuickShareWire.PACKET_DATA);
            end.message(2, header);
            end.message(3, last);
            yield wire.send_secure(QuickShareWire.offline(QuickShareWire.FRAME_PAYLOAD_TRANSFER, 4, end), cancellable);
        }
    }
}
