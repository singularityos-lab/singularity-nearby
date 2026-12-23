namespace Singularity.Nearby {

    public errordomain QuickShareError {
        PROTOCOL,
        DECLINED,
        CANCELLED
    }

    public class QuickShareWire : Object {
        public const int MAX_FRAME = 5 * 1024 * 1024;
        public const int CHUNK = 512 * 1024;
        public const string NEXT_PROTOCOL = "AES_256_CBC-HMAC_SHA256";
        public const int CIPHER_P256_SHA512 = 100;

        public const int FRAME_CONNECTION_REQUEST = 1;
        public const int FRAME_CONNECTION_RESPONSE = 2;
        public const int FRAME_PAYLOAD_TRANSFER = 3;
        public const int FRAME_KEEP_ALIVE = 5;
        public const int FRAME_DISCONNECTION = 6;

        public const int PAYLOAD_BYTES = 1;
        public const int PAYLOAD_FILE = 2;
        public const int PACKET_DATA = 1;
        public const int CHUNK_LAST = 1;

        public const int SHARING_INTRODUCTION = 1;
        public const int SHARING_RESPONSE = 2;
        public const int SHARING_PAIRED_KEY_ENCRYPTION = 3;
        public const int SHARING_PAIRED_KEY_RESULT = 4;
        public const int SHARING_CANCEL = 6;

        public const int RESPONSE_ACCEPT = 1;
        public const int RESPONSE_REJECT = 2;

        public const int UKEY_CLIENT_INIT = 2;
        public const int UKEY_SERVER_INIT = 3;
        public const int UKEY_CLIENT_FINISH = 4;

        public const int OS_LINUX = 100;
        public const int MEDIUM_WIFI_LAN = 5;

        public IOStream stream { get; construct; }
        public bool is_client { get; construct; }
        public string auth_pin { get; private set; default = ""; }

        private Bytes? encrypt_key = null;
        private Bytes? decrypt_key = null;
        private Bytes? send_hmac = null;
        private Bytes? recv_hmac = null;
        private int32 send_seq = 0;
        private int32 recv_seq = 0;
        private Gee.HashMap<string, ByteArray> partial = new Gee.HashMap<string, ByteArray>();
        private bool writing = false;
        private Gee.ArrayQueue<QuickShareWaiter> writers = new Gee.ArrayQueue<QuickShareWaiter>();

        public QuickShareWire(IOStream stream, bool is_client) {
            Object(stream: stream, is_client: is_client);
        }

        public static Bytes cat(Bytes a, Bytes b) {
            var buf = new ByteArray();
            buf.append(a.get_data());
            buf.append(b.get_data());
            return ByteArray.free_to_bytes((owned) buf);
        }

        public static Bytes text_bytes(string s) {
            return new Bytes(s.data);
        }

        public static Bytes hex_bytes(string hex) {
            var b = new uint8[hex.length / 2];
            for (int i = 0; i < b.length; i++) b[i] = (uint8) ((hex[2 * i].xdigit_value() << 4) | hex[2 * i + 1].xdigit_value());
            return new Bytes(b);
        }

        public static string base64url(uint8[] data) {
            return Base64.encode(data).replace("+", "-").replace("/", "_").replace("=", "");
        }

        public static uint8[]? unbase64url(string text) {
            string s = text.replace("-", "+").replace("_", "/");
            while (s.length % 4 != 0) s += "=";
            uint8[] out_data = Base64.decode(s);
            return out_data.length > 0 ? out_data : null;
        }

        public static int64 random_id() {
            return (int64) (Random.next_int() & 0x7fffffff) << 31 | (int64) (Random.next_int() & 0x7fffffff);
        }

        public static string pin_of(Bytes auth) {
            int hash = 0;
            int multiplier = 1;
            foreach (uint8 b in auth.get_data()) {
                int signed_byte = b > 127 ? (int) b - 256 : (int) b;
                hash = (hash + signed_byte * multiplier) % 9973;
                multiplier = (multiplier * 31) % 9973;
            }
            return "%04d".printf(hash.abs());
        }

        public static uint8[] big_integer(Bytes coord) {
            unowned uint8[] c = coord.get_data();
            if (c.length > 0 && (c[0] & 0x80) != 0) {
                var out_data = new uint8[c.length + 1];
                out_data[0] = 0;
                Memory.copy(&out_data[1], c, c.length);
                return out_data;
            }
            return c;
        }

        public static Bytes coordinate(Bytes raw) throws QuickShareError {
            unowned uint8[] d = raw.get_data();
            int start = 0;
            while (d.length - start > 32 && d[start] == 0) start++;
            if (d.length - start > 32) throw new QuickShareError.PROTOCOL("public key coordinate too long");
            var out_data = new uint8[32];
            Memory.copy(&out_data[32 - (d.length - start)], &d[start], d.length - start);
            return new Bytes(out_data);
        }

        public static ProtoWriter public_key(Bytes x, Bytes y) {
            var ec = new ProtoWriter();
            ec.bytes(1, big_integer(x));
            ec.bytes(2, big_integer(y));
            var key = new ProtoWriter();
            key.uint(1, 1);
            key.message(2, ec);
            return key;
        }

        public static void read_public_key(ProtoReader key, out Bytes x, out Bytes y) throws Error {
            if (key.uint(1) != 1) throw new QuickShareError.PROTOCOL("not a P-256 key");
            var ec = key.message(2);
            if (ec == null) throw new QuickShareError.PROTOCOL("missing P-256 key");
            x = coordinate(ec.bytes_or_empty(1));
            y = coordinate(ec.bytes_or_empty(2));
        }

        public async Bytes read_frame(Cancellable? cancellable) throws Error {
            var header = new uint8[4];
            size_t got;
            yield stream.input_stream.read_all_async(header, Priority.DEFAULT, cancellable, out got);
            if (got != 4) throw new IOError.CLOSED("connection closed");
            uint32 len = ((uint32) header[0] << 24) | ((uint32) header[1] << 16) | ((uint32) header[2] << 8) | header[3];
            if (len > MAX_FRAME) throw new QuickShareError.PROTOCOL("frame of %u bytes", len);
            var body = new uint8[len];
            if (len > 0) {
                yield stream.input_stream.read_all_async(body, Priority.DEFAULT, cancellable, out got);
                if (got != len) throw new IOError.CLOSED("connection closed");
            }
            return new Bytes.take((owned) body);
        }

        public async void write_frame(uint8[] data, Cancellable? cancellable) throws Error {
            var buf = new ByteArray();
            uint32 len = data.length;
            buf.append({ (uint8) (len >> 24), (uint8) (len >> 16), (uint8) (len >> 8), (uint8) len });
            buf.append(data);
            while (writing) {
                var waiter = new QuickShareWaiter();
                waiter.resume = write_frame.callback;
                writers.offer(waiter);
                yield;
            }
            writing = true;
            try {
                size_t written;
                yield stream.output_stream.write_all_async(buf.data, Priority.DEFAULT, cancellable, out written);
            } finally {
                writing = false;
                var next = writers.poll();
                if (next != null) Idle.add((owned) next.resume);
            }
        }

        public static ProtoWriter offline(int type, int field, ProtoWriter? body) {
            var v1 = new ProtoWriter();
            v1.uint(1, type);
            if (body != null) v1.message(field, body);
            var frame = new ProtoWriter();
            frame.uint(1, 1);
            frame.message(2, v1);
            return frame;
        }

        public static ProtoReader parse_offline(Bytes data, out int type) throws Error {
            var frame = new ProtoReader(data);
            var v1 = frame.message(2);
            if (v1 == null) throw new QuickShareError.PROTOCOL("frame without a body");
            type = (int) v1.uint(1);
            return v1;
        }

        public static ProtoWriter connection_response(bool accept) {
            var os = new ProtoWriter();
            os.uint(1, OS_LINUX);
            var resp = new ProtoWriter();
            resp.uint(1, accept ? 0 : 1);
            resp.uint(3, accept ? RESPONSE_ACCEPT : RESPONSE_REJECT);
            resp.message(4, os);
            return offline(FRAME_CONNECTION_RESPONSE, 3, resp);
        }

        public void derive(Bytes client_init, Bytes server_init, Bytes shared) throws Error {
            var derived = NearbyCrypto.sha256(shared);
            var info = cat(client_init, server_init);
            var auth = NearbyCrypto.hkdf_sha256(derived, text_bytes("UKEY2 v1 auth"), info, 32);
            var next = NearbyCrypto.hkdf_sha256(derived, text_bytes("UKEY2 v1 next"), info, 32);
            var d2d_salt = hex_bytes("82AA55A0D397F88346CA1CEE8D3909B95F13FA7DEB1D4AB38376B8256DA85510");
            var sm_salt = hex_bytes("BF9D2A53C63616D75DB0A7165B91C1EF73E537F2427405FA23610A4BE657642E");
            var client_key = NearbyCrypto.hkdf_sha256(next, d2d_salt, text_bytes("client"), 32);
            var server_key = NearbyCrypto.hkdf_sha256(next, d2d_salt, text_bytes("server"), 32);
            var own = is_client ? client_key : server_key;
            var other = is_client ? server_key : client_key;
            encrypt_key = NearbyCrypto.hkdf_sha256(own, sm_salt, text_bytes("ENC:2"), 32);
            send_hmac = NearbyCrypto.hkdf_sha256(own, sm_salt, text_bytes("SIG:1"), 32);
            decrypt_key = NearbyCrypto.hkdf_sha256(other, sm_salt, text_bytes("ENC:2"), 32);
            recv_hmac = NearbyCrypto.hkdf_sha256(other, sm_salt, text_bytes("SIG:1"), 32);
            auth_pin = pin_of(auth);
        }

        public async void handshake_server(Bytes first, Cancellable? cancellable) throws Error {
            var init_msg = new ProtoReader(first);
            if (init_msg.uint(1) != UKEY_CLIENT_INIT) throw new QuickShareError.PROTOCOL("expected a client hello");
            var init = new ProtoReader(init_msg.bytes_or_empty(2));
            if (init.uint(1) != 1) throw new QuickShareError.PROTOCOL("UKEY2 version %llu", init.uint(1));
            if (init.text(4) != NEXT_PROTOCOL) throw new QuickShareError.PROTOCOL("unsupported cipher %s", init.text(4));
            Bytes? commitment = null;
            foreach (var c in init.messages(3)) {
                if (c.uint(1) == CIPHER_P256_SHA512) commitment = c.bytes(2);
            }
            if (commitment == null) throw new QuickShareError.PROTOCOL("no P-256 commitment");
            Bytes secret, x, y;
            NearbyCrypto.p256_generate(out secret, out x, out y);
            var server_init = new ProtoWriter();
            server_init.uint(1, 1);
            server_init.bytes(2, NearbyCrypto.random(32).get_data());
            server_init.uint(3, CIPHER_P256_SHA512);
            server_init.message(4, public_key(x, y));
            var server_msg = new ProtoWriter();
            server_msg.uint(1, UKEY_SERVER_INIT);
            server_msg.message(2, server_init);
            var server_bytes = server_msg.finish();
            yield write_frame(server_bytes.get_data(), cancellable);
            var finish_bytes = yield read_frame(cancellable);
            if (NearbyCrypto.sha512(finish_bytes).compare(commitment) != 0) throw new QuickShareError.PROTOCOL("the client changed its key");
            var finish_msg = new ProtoReader(finish_bytes);
            if (finish_msg.uint(1) != UKEY_CLIENT_FINISH) throw new QuickShareError.PROTOCOL("expected the client key");
            var finish = new ProtoReader(finish_msg.bytes_or_empty(2));
            var key = finish.message(1);
            if (key == null) throw new QuickShareError.PROTOCOL("missing client key");
            Bytes px, py;
            read_public_key(key, out px, out py);
            derive(first, server_bytes, NearbyCrypto.p256_shared(secret, x, y, px, py));
        }

        public async void handshake_client(Cancellable? cancellable) throws Error {
            Bytes secret, x, y;
            NearbyCrypto.p256_generate(out secret, out x, out y);
            var finish = new ProtoWriter();
            finish.message(1, public_key(x, y));
            var finish_msg = new ProtoWriter();
            finish_msg.uint(1, UKEY_CLIENT_FINISH);
            finish_msg.message(2, finish);
            var finish_bytes = finish_msg.finish();
            var commitment = new ProtoWriter();
            commitment.uint(1, CIPHER_P256_SHA512);
            commitment.bytes(2, NearbyCrypto.sha512(finish_bytes).get_data());
            var init = new ProtoWriter();
            init.uint(1, 1);
            init.bytes(2, NearbyCrypto.random(32).get_data());
            init.message(3, commitment);
            init.text(4, NEXT_PROTOCOL);
            var init_msg = new ProtoWriter();
            init_msg.uint(1, UKEY_CLIENT_INIT);
            init_msg.message(2, init);
            var init_bytes = init_msg.finish();
            yield write_frame(init_bytes.get_data(), cancellable);
            var server_bytes = yield read_frame(cancellable);
            var server_msg = new ProtoReader(server_bytes);
            if (server_msg.uint(1) != UKEY_SERVER_INIT) throw new QuickShareError.PROTOCOL("expected the server hello");
            var server_init = new ProtoReader(server_msg.bytes_or_empty(2));
            if (server_init.uint(3) != CIPHER_P256_SHA512) throw new QuickShareError.PROTOCOL("server chose cipher %llu", server_init.uint(3));
            var key = server_init.message(4);
            if (key == null) throw new QuickShareError.PROTOCOL("missing server key");
            Bytes px, py;
            read_public_key(key, out px, out py);
            yield write_frame(finish_bytes.get_data(), cancellable);
            derive(init_bytes, server_bytes, NearbyCrypto.p256_shared(secret, x, y, px, py));
        }

        public async void send_secure(ProtoWriter frame, Cancellable? cancellable) throws Error {
            send_seq++;
            var d2d = new ProtoWriter();
            d2d.bytes(1, frame.data);
            d2d.uint(2, (uint32) send_seq);
            var iv = NearbyCrypto.random(16);
            var body = NearbyCrypto.aes_cbc_encrypt(encrypt_key, iv, d2d.finish());
            var meta = new ProtoWriter();
            meta.uint(1, 13);
            meta.uint(2, 1);
            var header = new ProtoWriter();
            header.uint(1, 1);
            header.uint(2, 2);
            header.bytes(5, iv.get_data());
            header.message(6, meta);
            var hab = new ProtoWriter();
            hab.message(1, header);
            hab.bytes(2, body.get_data());
            var hab_bytes = hab.finish();
            var secure = new ProtoWriter();
            secure.bytes(1, hab_bytes.get_data());
            secure.bytes(2, NearbyCrypto.hmac_sha256(send_hmac, hab_bytes).get_data());
            yield write_frame(secure.data, cancellable);
        }

        public async Bytes read_secure(Cancellable? cancellable) throws Error {
            var data = yield read_frame(cancellable);
            var secure = new ProtoReader(data);
            var hab_bytes = secure.bytes_or_empty(1);
            var sig = secure.bytes_or_empty(2);
            if (NearbyCrypto.hmac_sha256(recv_hmac, hab_bytes).compare(sig) != 0) throw new QuickShareError.PROTOCOL("bad message signature");
            var hab = new ProtoReader(hab_bytes);
            var header = hab.message(1);
            if (header == null) throw new QuickShareError.PROTOCOL("message without header");
            var iv = header.bytes_or_empty(5);
            var plain = NearbyCrypto.aes_cbc_decrypt(decrypt_key, iv, hab.bytes_or_empty(2));
            var d2d = new ProtoReader(plain);
            int32 seq = (int32) d2d.uint(2);
            recv_seq++;
            if (seq != recv_seq) throw new QuickShareError.PROTOCOL("message %d arrived as %d", recv_seq, seq);
            return d2d.bytes_or_empty(1);
        }

        public async void send_bytes_payload(uint8[] data, Cancellable? cancellable) throws Error {
            int64 id = random_id();
            var header = new ProtoWriter();
            header.int(1, id);
            header.uint(2, PAYLOAD_BYTES);
            header.int(3, data.length);
            header.flag(4, false);
            var chunk = new ProtoWriter();
            chunk.uint(1, 0);
            chunk.int(2, 0);
            chunk.bytes(3, data);
            var transfer = new ProtoWriter();
            transfer.uint(1, PACKET_DATA);
            transfer.message(2, header);
            transfer.message(3, chunk);
            yield send_secure(offline(FRAME_PAYLOAD_TRANSFER, 4, transfer), cancellable);
            var last = new ProtoWriter();
            last.uint(1, CHUNK_LAST);
            last.int(2, data.length);
            var end = new ProtoWriter();
            end.uint(1, PACKET_DATA);
            end.message(2, header);
            end.message(3, last);
            yield send_secure(offline(FRAME_PAYLOAD_TRANSFER, 4, end), cancellable);
        }

        public async void send_sharing(int type, int field, ProtoWriter? body, Cancellable? cancellable) throws Error {
            var v1 = new ProtoWriter();
            v1.uint(1, type);
            if (body != null) v1.message(field, body);
            var frame = new ProtoWriter();
            frame.uint(1, 1);
            frame.message(2, v1);
            yield send_bytes_payload(frame.data, cancellable);
        }

        public async void send_paired_key_encryption(Cancellable? cancellable) throws Error {
            var body = new ProtoWriter();
            body.bytes(1, NearbyCrypto.random(72).get_data());
            body.bytes(2, NearbyCrypto.random(6).get_data());
            yield send_sharing(SHARING_PAIRED_KEY_ENCRYPTION, 4, body, cancellable);
        }

        public async void send_paired_key_result(Cancellable? cancellable) throws Error {
            var body = new ProtoWriter();
            body.uint(1, 3);
            yield send_sharing(SHARING_PAIRED_KEY_RESULT, 5, body, cancellable);
        }

        public async void send_keep_alive(Cancellable? cancellable) throws Error {
            var body = new ProtoWriter();
            body.flag(1, true);
            yield send_secure(offline(FRAME_KEEP_ALIVE, 6, body), cancellable);
        }

        public async void send_disconnection(Cancellable? cancellable) throws Error {
            var body = new ProtoWriter();
            body.flag(1, true);
            yield send_secure(offline(FRAME_DISCONNECTION, 7, body), cancellable);
        }

        public async void send_file(int64 payload_id, InputStream input, int64 size, string name, Cancellable? cancellable, SendProgress progress) throws Error {
            var header = new ProtoWriter();
            header.int(1, payload_id);
            header.uint(2, PAYLOAD_FILE);
            header.int(3, size);
            header.flag(4, false);
            header.text(5, name);
            int64 offset = 0;
            var buf = new uint8[CHUNK];
            while (offset < size) {
                size_t got;
                yield input.read_all_async(buf[0:(int) int64.min(CHUNK, size - offset)], Priority.DEFAULT, cancellable, out got);
                if (got == 0) throw new IOError.PARTIAL_INPUT(_("%s became shorter while sending").printf(name));
                var chunk = new ProtoWriter();
                chunk.uint(1, 0);
                chunk.int(2, offset);
                chunk.bytes(3, buf[0:got]);
                var transfer = new ProtoWriter();
                transfer.uint(1, PACKET_DATA);
                transfer.message(2, header);
                transfer.message(3, chunk);
                yield send_secure(offline(FRAME_PAYLOAD_TRANSFER, 4, transfer), cancellable);
                offset += (int64) got;
                progress(offset, size);
            }
            var last = new ProtoWriter();
            last.uint(1, CHUNK_LAST);
            last.int(2, offset);
            var end = new ProtoWriter();
            end.uint(1, PACKET_DATA);
            end.message(2, header);
            end.message(3, last);
            yield send_secure(offline(FRAME_PAYLOAD_TRANSFER, 4, end), cancellable);
        }

        public Bytes? collect_bytes(ProtoReader transfer, out int64 id) throws Error {
            var header = transfer.message(2);
            var chunk = transfer.message(3);
            id = header != null ? header.int(1) : 0;
            if (header == null || chunk == null) return null;
            string key = id.to_string();
            var buf = partial[key];
            if (buf == null) {
                buf = new ByteArray();
                partial[key] = buf;
            }
            var body = chunk.bytes(3);
            if (body != null) {
                if ((int64) buf.len + (int64) body.get_size() > MAX_FRAME) throw new QuickShareError.PROTOCOL("payload too large");
                buf.append(body.get_data());
            }
            if ((chunk.uint(1) & CHUNK_LAST) == 0) return null;
            partial.unset(key);
            return ByteArray.free_to_bytes((owned) buf);
        }

        public static ProtoReader? sharing_frame(Bytes data, out int type) throws Error {
            var frame = new ProtoReader(data);
            var v1 = frame.message(2);
            type = v1 != null ? (int) v1.uint(1) : 0;
            return v1;
        }

        public void close() {
            try {
                stream.close();
            } catch (Error e) {
            }
        }
    }

    public class QuickShareWaiter {
        public SourceFunc resume;
    }
}
