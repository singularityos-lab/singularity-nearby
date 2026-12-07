namespace Singularity.Nearby {

    public class LocalSend : ForeignProtocol {
        public const string VERSION = "2.1";
        public const string API = "/api/localsend/v2/";
        public const int MAX_JSON = 1024 * 1024;
        public const int SCAN_PARALLEL = 32;

        public int port { get; construct; }
        public string group { get; construct; }
        public TlsCertificate certificate { get; construct; }
        public string fingerprint { get; private set; }

        private Soup.Server? server = null;
        private Socket? udp = null;
        private SocketSource? udp_source = null;
        private Soup.Session session;
        private Gee.HashMap<string, LocalSendSession> sessions = new Gee.HashMap<string, LocalSendSession>();
        private Gee.HashMap<string, ForeignPeer> peers = new Gee.HashMap<string, ForeignPeer>();
        private uint announce_source = 0;
        private bool scanning = false;

        public LocalSend(ForeignHost host, TlsCertificate certificate, int port, string group) {
            Object(host: host, certificate: certificate, port: port, group: group);
        }

        construct {
            fingerprint = fingerprint_of(certificate);
            session = new Soup.Session();
            session.timeout = 0;
            session.idle_timeout = 30;
            session.user_agent = "Sinty";
        }

        public override string id { get { return "localsend"; } }

        public static string fingerprint_of(TlsCertificate cert) {
            return Checksum.compute_for_data(ChecksumType.SHA256, cert.certificate.data).up();
        }

        public static string normalize_fingerprint(string fp) {
            return fp.replace(":", "").strip().up();
        }

        public override bool start() {
            try {
                server = new Soup.Server("tls-certificate", certificate, "server-header", "Sinty");
                server.request_started.connect(on_request_started);
                server.add_handler(API + "register", on_register);
                server.add_handler(API + "info", on_info);
                server.add_handler("/api/localsend/v1/info", on_info);
                server.add_handler(API + "prepare-upload", on_prepare);
                server.add_handler(API + "upload", on_upload);
                server.add_handler(API + "cancel", on_cancel);
                server.listen(new InetSocketAddress(new InetAddress.any(SocketFamily.IPV4), (uint16) port), Soup.ServerListenOptions.HTTPS);
            } catch (Error e) {
                warning("localsend: cannot serve on %d: %s", port, e.message);
                server = null;
                return false;
            }
            open_multicast();
            visibility_changed();
            return true;
        }

        public override void stop() {
            if (announce_source != 0) Source.remove(announce_source);
            announce_source = 0;
            if (udp_source != null) udp_source.destroy();
            udp_source = null;
            if (udp != null) {
                try {
                    udp.close();
                } catch (Error e) {
                }
            }
            udp = null;
            foreach (var s in sessions.values) s.offer.cancel();
            sessions.clear();
            if (server != null) server.disconnect();
            server = null;
        }

        public override void visibility_changed() {
            if (announce_source != 0) Source.remove(announce_source);
            announce_source = 0;
            if (!host.visible_to_everyone()) return;
            announce(true);
            announce_source = Timeout.add_seconds(30, () => {
                announce(true);
                return Source.CONTINUE;
            });
        }

        public override void scan() {
            if (host.visible_to_everyone()) announce(true);
            else sweep.begin();
        }

        private Json.Object own_info(bool with_port) {
            var o = new Json.Object();
            o.set_string_member("alias", host.own_name());
            o.set_string_member("version", VERSION);
            o.set_string_member("deviceModel", "Sinty");
            string t = host.own_type();
            o.set_string_member("deviceType", t == "phone" || t == "tablet" ? "mobile" : "desktop");
            o.set_string_member("fingerprint", fingerprint);
            if (with_port) {
                o.set_int_member("port", port);
                o.set_string_member("protocol", "https");
            }
            o.set_boolean_member("download", false);
            return o;
        }

        private static string to_json(Json.Object o) {
            var node = new Json.Node(Json.NodeType.OBJECT);
            node.set_object(o);
            var gen = new Json.Generator();
            gen.set_root(node);
            return gen.to_data(null);
        }

        private static Json.Object? parse_object(uint8[] data) {
            if (data.length == 0 || data.length > MAX_JSON) return null;
            try {
                var parser = new Json.Parser();
                parser.load_from_data((string) data, data.length);
                var root = parser.get_root();
                if (root == null || root.get_node_type() != Json.NodeType.OBJECT) return null;
                return root.get_object();
            } catch (Error e) {
                return null;
            }
        }

        private static string kind_of(string device_type) {
            switch (device_type) {
                case "mobile": return "phone";
                case "web": return "computer";
                default: return "computer";
            }
        }

        private ForeignPeer? learn(Json.Object info, string address, int fallback_port) {
            string fp = normalize_fingerprint(info.get_string_member_with_default("fingerprint", ""));
            if (fp == "" || fp == fingerprint) return null;
            string alias = Packet.filter_name(info.get_string_member_with_default("alias", ""));
            if (alias == "") alias = _("LocalSend Device");
            string pid = "localsend:" + fp.substring(0, int.min(fp.length, 32)).down();
            var peer = peers[pid];
            if (peer == null) {
                peer = new ForeignPeer(pid, id);
                peers[pid] = peer;
            }
            peer.name = alias;
            peer.device_type = kind_of(info.get_string_member_with_default("deviceType", "desktop"));
            peer.address = address;
            int p = info.has_member("port") ? (int) info.get_int_member("port") : fallback_port;
            peer.port = p > 0 && p < 65536 ? p : port;
            peer.scheme = info.get_string_member_with_default("protocol", "https") == "http" ? "http" : "https";
            peer.fingerprint = fp;
            peer.touch();
            host.peer_seen(peer);
            return peer;
        }

        private void open_multicast() {
            try {
                udp = new Socket(SocketFamily.IPV4, SocketType.DATAGRAM, SocketProtocol.UDP);
                udp.set_option(1, 15, 1);
                udp.bind(new InetSocketAddress(new InetAddress.any(SocketFamily.IPV4), (uint16) port), true);
                udp.multicast_loopback = true;
                var g = new InetAddress.from_string(group);
                bool joined = false;
                foreach (string entry in NearbyNetif.list()) {
                    try {
                        udp.join_multicast_group(g, false, entry.split("\t")[0]);
                        joined = true;
                    } catch (Error e) {
                        debug("localsend: join on %s: %s", entry, e.message);
                    }
                }
                if (!joined) udp.join_multicast_group(g, false, null);
                udp_source = udp.create_source(IOCondition.IN, null);
                udp_source.set_callback((s, cond) => {
                    receive_multicast();
                    return Source.CONTINUE;
                });
                udp_source.attach(MainContext.get_thread_default());
            } catch (Error e) {
                warning("localsend: multicast on %d: %s", port, e.message);
                udp = null;
            }
        }

        private void receive_multicast() {
            if (udp == null) return;
            var buf = new uint8[65536];
            SocketAddress from;
            ssize_t n;
            try {
                n = udp.receive_from(out from, buf);
            } catch (Error e) {
                return;
            }
            var sender = from as InetSocketAddress;
            if (sender == null || n <= 0) return;
            var info = parse_object(buf[0:n]);
            if (info == null) return;
            string address = sender.address.to_string();
            var peer = learn(info, address, port);
            if (peer == null) return;
            bool asks = info.get_boolean_member_with_default("announce", false) || info.get_boolean_member_with_default("announcement", false);
            if (asks && host.visible_to_everyone()) register_with.begin(peer);
        }

        private void announce(bool asks) {
            var o = own_info(true);
            o.set_boolean_member("announce", asks);
            o.set_boolean_member("announcement", asks);
            uint8[] data = to_json(o).data;
            var target = new InetSocketAddress.from_string(group, (uint16) port);
            bool sent = false;
            foreach (string entry in NearbyNetif.list()) {
                string[] f = entry.split("\t");
                try {
                    var s = new Socket(SocketFamily.IPV4, SocketType.DATAGRAM, SocketProtocol.UDP);
                    s.multicast_ttl = 4;
                    s.multicast_loopback = true;
                    s.bind(new InetSocketAddress.from_string(f[1], 0), false);
                    s.send_to(target, data);
                    s.close();
                    sent = true;
                } catch (Error e) {
                    debug("localsend: announce on %s: %s", f[0], e.message);
                }
            }
            if (sent || udp == null) return;
            try {
                udp.send_to(target, data);
            } catch (Error e) {
                debug("localsend: announce: %s", e.message);
            }
        }

        private string url_of(ForeignPeer peer, string path) {
            string host_part = peer.address.contains(":") ? "[" + peer.address + "]" : peer.address;
            return "%s://%s:%d%s".printf(peer.scheme, host_part, peer.port, path);
        }

        private Soup.Message new_message(string method, string url, ForeignPeer? peer) throws Error {
            var msg = new Soup.Message(method, url);
            if (msg == null) throw new IOError.INVALID_ARGUMENT("bad address %s", url);
            string expected = peer != null ? peer.fingerprint : "";
            msg.accept_certificate.connect((cert, errors) => expected == "" || fingerprint_of(cert) == expected);
            return msg;
        }

        private async void register_with(ForeignPeer peer) {
            try {
                var msg = new_message("POST", url_of(peer, API + "register"), peer);
                msg.set_request_body_from_bytes("application/json", new Bytes(to_json(own_info(true)).data));
                var reply = yield session.send_and_read_async(msg, Priority.DEFAULT, null);
                if (msg.status_code != 200) return;
                var info = parse_object(reply.get_data());
                if (info != null) learn(info, peer.address, peer.port);
            } catch (Error e) {
                debug("localsend: register with %s: %s", peer.address, e.message);
            }
        }

        private async void sweep() {
            if (scanning) return;
            scanning = true;
            var targets = new Gee.ArrayList<string>();
            foreach (string entry in NearbyNetif.list()) {
                string[] f = entry.split("\t");
                string[] octets = f[1].split(".");
                if (octets.length != 4) continue;
                string prefix = "%s.%s.%s.".printf(octets[0], octets[1], octets[2]);
                for (int i = 1; i < 255; i++) {
                    string a = prefix + i.to_string();
                    if (a != f[1]) targets.add(a);
                }
            }
            var probe = new Soup.Session();
            probe.timeout = 2;
            for (int i = 0; i < targets.size; i += SCAN_PARALLEL) {
                int pending = 0;
                bool waiting = false;
                for (int j = i; j < int.min(i + SCAN_PARALLEL, targets.size); j++) {
                    pending++;
                    probe_one.begin(probe, targets[j], (o, r) => {
                        probe_one.end(r);
                        pending--;
                        if (pending == 0 && waiting) sweep.callback();
                    });
                }
                if (pending > 0) {
                    waiting = true;
                    yield;
                }
            }
            scanning = false;
        }

        private async void probe_one(Soup.Session probe, string address) {
            foreach (string scheme in new string[] { "https", "http" }) {
                try {
                    var msg = new Soup.Message("GET", "%s://%s:%d%sinfo".printf(scheme, address, port, API));
                    msg.accept_certificate.connect(() => true);
                    var reply = yield probe.send_and_read_async(msg, Priority.LOW, null);
                    if (msg.status_code != 200) return;
                    var info = parse_object(reply.get_data());
                    if (info == null) return;
                    if (!info.has_member("protocol")) info.set_string_member("protocol", scheme);
                    learn(info, address, port);
                    return;
                } catch (Error e) {
                    if (e is IOError.CONNECTION_REFUSED || e is IOError.TIMED_OUT || e is IOError.HOST_UNREACHABLE) return;
                }
            }
        }

        private static void reply_json(Soup.ServerMessage msg, uint status, Json.Object? body) {
            msg.set_status(status, null);
            if (body != null) msg.set_response("application/json", Soup.MemoryUse.COPY, to_json(body).data);
        }

        private void on_register(Soup.Server s, Soup.ServerMessage msg, string path, HashTable<string, string>? query) {
            if (msg.get_method() != "POST") {
                msg.set_status(405, null);
                return;
            }
            if (!host.visible_to_everyone()) {
                msg.set_status(403, null);
                return;
            }
            var info = parse_object(msg.get_request_body().flatten().get_data());
            if (info != null) learn(info, msg.get_remote_host(), port);
            reply_json(msg, 200, own_info(false));
        }

        private void on_info(Soup.Server s, Soup.ServerMessage msg, string path, HashTable<string, string>? query) {
            if (!host.visible_to_everyone()) {
                msg.set_status(403, null);
                return;
            }
            reply_json(msg, 200, own_info(false));
        }

        private void on_prepare(Soup.Server s, Soup.ServerMessage msg, string path, HashTable<string, string>? query) {
            if (msg.get_method() != "POST") {
                msg.set_status(405, null);
                return;
            }
            if (!host.visible_to_everyone()) {
                msg.set_status(403, null);
                return;
            }
            foreach (var other in sessions.values) {
                if (!other.finished) {
                    msg.set_status(409, null);
                    return;
                }
            }
            var body = parse_object(msg.get_request_body().flatten().get_data());
            if (body == null || !body.has_member("files") || body.get_member("files").get_node_type() != Json.NodeType.OBJECT) {
                msg.set_status(400, null);
                return;
            }
            var info = body.has_member("info") && body.get_member("info").get_node_type() == Json.NodeType.OBJECT ? body.get_object_member("info") : new Json.Object();
            string remote = msg.get_remote_host();
            var peer = learn(info, remote, port);
            string sender = Packet.filter_name(info.get_string_member_with_default("alias", ""));
            if (sender == "") sender = remote;
            var ls = new LocalSendSession(new IncomingOffer(id, sender), remote);
            ls.offer.device_type = kind_of(info.get_string_member_with_default("deviceType", "desktop"));
            if (peer != null) {
                ls.peer_id = peer.id;
                ls.offer.peer_id = peer.id;
            }
            var files = body.get_object_member("files");
            string text = "";
            int count = 0;
            files.foreach_member((o, key, node) => {
                if (node.get_node_type() != Json.NodeType.OBJECT) return;
                var f = node.get_object();
                count++;
                string type = f.get_string_member_with_default("fileType", "");
                string preview = f.has_member("preview") && f.get_member("preview").get_value_type() == typeof(string) ? f.get_string_member("preview") : "";
                if (type.has_prefix("text/plain") && preview != "") text = preview;
                var incoming = ls.offer.add_file(f.get_string_member_with_default("fileName", key), f.has_member("size") ? f.get_int_member("size") : -1);
                ls.files[key] = incoming;
            });
            if (count == 0) {
                msg.set_status(400, null);
                return;
            }
            bool message_only = count == 1 && text != "";
            if (message_only) {
                ls.offer.files.clear();
                ls.files.clear();
                ls.offer.text = text;
            }
            sessions[ls.id] = ls;
            msg.pause();
            ulong gone = msg.disconnected.connect(() => {
                if (ls.offer.decision == Decision.UNDECIDED) ls.offer.cancel();
            });
            host.offer(ls.offer);
            ls.offer.wait.begin((o, r) => {
                bool ok = ls.offer.wait.end(r);
                msg.disconnect(gone);
                if (!ok) {
                    ls.finished = true;
                    sessions.unset(ls.id);
                    msg.set_status(403, null);
                    msg.unpause();
                    return;
                }
                if (message_only) {
                    ls.finished = true;
                    sessions.unset(ls.id);
                    host.offer_text(ls.offer);
                    msg.set_status(204, null);
                    msg.unpause();
                    return;
                }
                var reply = new Json.Object();
                reply.set_string_member("sessionId", ls.id);
                var tokens = new Json.Object();
                foreach (var entry in ls.files.entries) {
                    string token = Uuid.string_random();
                    ls.tokens[entry.key] = token;
                    tokens.set_string_member(entry.key, token);
                }
                reply.set_object_member("files", tokens);
                ls.expire();
                reply_json(msg, 200, reply);
                msg.unpause();
            });
        }

        private LocalSendSession? session_for(HashTable<string, string>? query, string remote) {
            if (query == null) return null;
            string? sid = query.lookup("sessionId");
            if (sid == null) return null;
            var ls = sessions[sid];
            if (ls == null || ls.remote != remote) return null;
            return ls;
        }

        private void on_request_started(Soup.ServerMessage msg) {
            msg.got_headers.connect(() => {
                var uri = msg.get_uri();
                if (uri.get_path() != API + "upload") return;
                HashTable<string, string>? query = null;
                if (uri.get_query() != null) {
                    try {
                        query = Uri.parse_params(uri.get_query(), -1, "&", UriParamsFlags.NONE);
                    } catch (Error e) {
                    }
                }
                var ls = session_for(query, msg.get_remote_host());
                if (ls == null || ls.offer.decision != Decision.ACCEPTED) return;
                string? file_id = query.lookup("fileId");
                string? token = query.lookup("token");
                if (file_id == null || token == null || ls.tokens[file_id] != token || ls.receiving.has_key(file_id)) return;
                var incoming = ls.files[file_id];
                if (incoming == null || incoming.complete) return;
                FileOutputStream stream;
                try {
                    stream = File.new_for_path(incoming.staging).replace(null, false, FileCreateFlags.PRIVATE, null);
                } catch (Error e) {
                    warning("localsend: staging %s: %s", incoming.staging, e.message);
                    return;
                }
                var target = new LocalSendReceive(incoming, stream);
                ls.receiving[file_id] = target;
                msg.get_request_body().set_accumulate(false);
                msg.got_chunk.connect((chunk) => {
                    if (target.failed) return;
                    try {
                        size_t written;
                        target.stream.write_all(chunk.get_data(), out written, null);
                        target.done += (int64) written;
                        if (incoming.size >= 0 && target.done > incoming.size) throw new IOError.INVALID_DATA(_("%s is larger than announced").printf(incoming.filename));
                        host.offer_progress(ls.offer, incoming, target.done);
                    } catch (Error e) {
                        target.failed = true;
                        target.error = e.message;
                    }
                });
                msg.disconnected.connect(() => {
                    if (!incoming.complete && !target.closed) {
                        target.close();
                        ls.receiving.unset(file_id);
                        FileUtils.remove(incoming.staging);
                        incoming.failed = true;
                        host.offer_file_done(ls.offer, incoming, false, _("The sender stopped"));
                    }
                });
            });
        }

        private void on_upload(Soup.Server s, Soup.ServerMessage msg, string path, HashTable<string, string>? query) {
            if (msg.get_method() != "POST") {
                msg.set_status(405, null);
                return;
            }
            var ls = session_for(query, msg.get_remote_host());
            string? file_id = query != null ? query.lookup("fileId") : null;
            if (ls == null || file_id == null || !ls.receiving.has_key(file_id)) {
                msg.set_status(403, null);
                return;
            }
            var target = ls.receiving[file_id];
            target.close();
            var incoming = target.file;
            bool ok = !target.failed && (incoming.size < 0 || target.done == incoming.size);
            if (ok) {
                incoming.complete = true;
                host.offer_file_done(ls.offer, incoming, true, "");
                msg.set_status(200, null);
            } else {
                incoming.failed = true;
                FileUtils.remove(incoming.staging);
                host.offer_file_done(ls.offer, incoming, false, target.error != "" ? target.error : _("%s arrived incomplete").printf(incoming.filename));
                msg.set_status(500, null);
            }
            bool all = true;
            foreach (var f in ls.files.values) if (!f.complete && !f.failed) all = false;
            if (all) {
                ls.finished = true;
                sessions.unset(ls.id);
            }
        }

        private void on_cancel(Soup.Server s, Soup.ServerMessage msg, string path, HashTable<string, string>? query) {
            var ls = session_for(query, msg.get_remote_host());
            if (ls == null) {
                msg.set_status(200, null);
                return;
            }
            ls.finished = true;
            sessions.unset(ls.id);
            foreach (var entry in ls.files.entries) {
                var f = entry.value;
                if (f.complete || f.failed) continue;
                f.failed = true;
                var target = ls.receiving[entry.key];
                if (target != null) target.close();
                FileUtils.remove(f.staging);
                host.offer_file_done(ls.offer, f, false, _("The sender cancelled"));
            }
            ls.offer.cancel();
            msg.set_status(200, null);
        }

        public override async void send(ForeignPeer peer, Gee.List<File> files, string? text, Cancellable? cancellable, SendProgress progress) throws Error {
            var request = new Json.Object();
            request.set_object_member("info", own_info(true));
            var entries = new Json.Object();
            var ids = new Gee.ArrayList<string>();
            var sources = new Gee.HashMap<string, File>();
            var sizes = new Gee.HashMap<string, int64?>();
            int64 total = 0;
            if (text != null) {
                string fid = Uuid.string_random();
                var e = new Json.Object();
                e.set_string_member("id", fid);
                e.set_string_member("fileName", fid + ".txt");
                e.set_int_member("size", text.length);
                e.set_string_member("fileType", "text/plain");
                e.set_string_member("preview", text);
                entries.set_object_member(fid, e);
                ids.add(fid);
                sizes[fid] = text.length;
                total = text.length;
            } else {
                var infos = yield describe(files, out total);
                for (int i = 0; i < files.size; i++) {
                    string fid = Uuid.string_random();
                    var e = new Json.Object();
                    e.set_string_member("id", fid);
                    e.set_string_member("fileName", infos[i].get_display_name());
                    e.set_int_member("size", infos[i].get_size());
                    e.set_string_member("fileType", mime_of(infos[i]));
                    entries.set_object_member(fid, e);
                    ids.add(fid);
                    sources[fid] = files[i];
                    sizes[fid] = infos[i].get_size();
                }
            }
            request.set_object_member("files", entries);
            var prepare = new_message("POST", url_of(peer, API + "prepare-upload"), peer);
            prepare.set_request_body_from_bytes("application/json", new Bytes(to_json(request).data));
            var reply = yield session.send_and_read_async(prepare, Priority.DEFAULT, cancellable);
            switch (prepare.status_code) {
                case 200:
                    break;
                case 204:
                    progress(total, total);
                    return;
                case 401:
                    throw new IOError.PERMISSION_DENIED(_("%s asks for a PIN").printf(peer.name));
                case 403:
                    throw new IOError.PERMISSION_DENIED(_("%s declined").printf(peer.name));
                case 409:
                    throw new IOError.BUSY(_("%s is receiving from someone else").printf(peer.name));
                default:
                    throw new IOError.FAILED(_("%s answered %u").printf(peer.name, prepare.status_code));
            }
            var answer = parse_object(reply.get_data());
            if (answer == null || !answer.has_member("sessionId") || !answer.has_member("files")) throw new IOError.INVALID_DATA(_("%s gave an unexpected answer").printf(peer.name));
            string sid = answer.get_string_member("sessionId");
            var tokens = answer.get_object_member("files");
            int64 before = 0;
            try {
                foreach (string fid in ids) {
                    int64 size = sizes[fid];
                    if (!tokens.has_member(fid)) {
                        before += size;
                        continue;
                    }
                    string token = tokens.get_string_member(fid);
                    string query = "sessionId=%s&fileId=%s&token=%s".printf(Uri.escape_string(sid), Uri.escape_string(fid), Uri.escape_string(token));
                    var upload = new_message("POST", url_of(peer, API + "upload?" + query), peer);
                    InputStream body;
                    if (text != null) body = new MemoryInputStream.from_data(text.data);
                    else body = yield sources[fid].read_async(Priority.DEFAULT, cancellable);
                    upload.set_request_body("application/octet-stream", body, (ssize_t) size);
                    int64 base_done = before;
                    int64 sent = 0;
                    upload.wrote_body_data.connect((n) => {
                        sent += n;
                        progress(base_done + sent, total);
                    });
                    yield session.send_and_read_async(upload, Priority.DEFAULT, cancellable);
                    if (upload.status_code != 200) throw new IOError.FAILED(_("%s refused %s").printf(peer.name, fid));
                    before += size;
                    progress(before, total);
                }
            } catch (Error e) {
                try {
                    var cancel = new_message("POST", url_of(peer, API + "cancel?sessionId=" + Uri.escape_string(sid)), peer);
                    yield session.send_and_read_async(cancel, Priority.DEFAULT, null);
                } catch (Error e2) {
                }
                throw e;
            }
        }
    }

    public class LocalSendReceive : Object {
        public IncomingFile file;
        public FileOutputStream stream;
        public int64 done = 0;
        public bool failed = false;
        public bool closed = false;
        public string error = "";

        public LocalSendReceive(IncomingFile file, FileOutputStream stream) {
            this.file = file;
            this.stream = stream;
        }

        public void close() {
            if (closed) return;
            closed = true;
            try {
                stream.close();
            } catch (Error e) {
                failed = true;
                error = e.message;
            }
        }
    }

    public class LocalSendSession : Object {
        public const int IDLE_SECONDS = 600;

        public string id = Uuid.string_random();
        public IncomingOffer offer;
        public string remote;
        public string peer_id = "";
        public bool finished = false;
        public Gee.HashMap<string, IncomingFile> files = new Gee.HashMap<string, IncomingFile>();
        public Gee.HashMap<string, string> tokens = new Gee.HashMap<string, string>();
        public Gee.HashMap<string, LocalSendReceive> receiving = new Gee.HashMap<string, LocalSendReceive>();

        public LocalSendSession(IncomingOffer offer, string remote) {
            this.offer = offer;
            this.remote = remote;
        }

        public void expire() {
            Timeout.add_seconds(IDLE_SECONDS, () => {
                finished = true;
                return Source.REMOVE;
            });
        }
    }
}
