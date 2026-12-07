namespace Singularity.Nearby {

    public errordomain ProtoError {
        INVALID
    }

    public class ProtoWriter {
        private ByteArray buf = new ByteArray();

        private void raw_varint(uint64 v) {
            while (v >= 0x80) {
                buf.append({ (uint8) ((v & 0x7f) | 0x80) });
                v >>= 7;
            }
            buf.append({ (uint8) v });
        }

        private void key(int field, int wire) {
            raw_varint(((uint64) field << 3) | (uint64) wire);
        }

        public unowned ProtoWriter uint(int field, uint64 v) {
            key(field, 0);
            raw_varint(v);
            return this;
        }

        public unowned ProtoWriter int(int field, int64 v) {
            return uint(field, (uint64) v);
        }

        public unowned ProtoWriter flag(int field, bool v) {
            return uint(field, v ? 1 : 0);
        }

        public unowned ProtoWriter bytes(int field, uint8[] v) {
            key(field, 2);
            raw_varint(v.length);
            buf.append(v);
            return this;
        }

        public unowned ProtoWriter text(int field, string v) {
            return bytes(field, v.data);
        }

        public unowned ProtoWriter message(int field, ProtoWriter m) {
            return bytes(field, m.data);
        }

        public uint8[] data {
            get { return buf.data; }
        }

        public Bytes finish() {
            return new Bytes(buf.data);
        }
    }

    public class ProtoReader {
        private Gee.HashMap<int, Gee.ArrayList<uint64?>> numbers = new Gee.HashMap<int, Gee.ArrayList<uint64?>>();
        private Gee.HashMap<int, Gee.ArrayList<Bytes>> chunks = new Gee.HashMap<int, Gee.ArrayList<Bytes>>();

        public ProtoReader(Bytes data) throws ProtoError {
            unowned uint8[] d = data.get_data();
            size_t p = 0;
            while (p < d.length) {
                uint64 k = read_varint(d, ref p);
                int field = (int) (k >> 3);
                int wire = (int) (k & 7);
                if (field <= 0) throw new ProtoError.INVALID("field number");
                switch (wire) {
                    case 0:
                        add_number(field, read_varint(d, ref p));
                        break;
                    case 1:
                        if (p + 8 > d.length) throw new ProtoError.INVALID("short fixed64");
                        uint64 v = 0;
                        for (int i = 7; i >= 0; i--) v = (v << 8) | d[p + i];
                        add_number(field, v);
                        p += 8;
                        break;
                    case 2:
                        uint64 len = read_varint(d, ref p);
                        if (len > d.length - p) throw new ProtoError.INVALID("short field");
                        add_chunk(field, new Bytes(d[p:p + (size_t) len]));
                        p += (size_t) len;
                        break;
                    case 5:
                        if (p + 4 > d.length) throw new ProtoError.INVALID("short fixed32");
                        add_number(field, (uint64) d[p] | ((uint64) d[p + 1] << 8) | ((uint64) d[p + 2] << 16) | ((uint64) d[p + 3] << 24));
                        p += 4;
                        break;
                    default:
                        throw new ProtoError.INVALID("wire type %d".printf(wire));
                }
            }
        }

        private static uint64 read_varint(uint8[] d, ref size_t p) throws ProtoError {
            uint64 v = 0;
            int shift = 0;
            while (true) {
                if (p >= d.length || shift > 63) throw new ProtoError.INVALID("varint");
                uint8 b = d[p++];
                v |= (uint64) (b & 0x7f) << shift;
                if ((b & 0x80) == 0) return v;
                shift += 7;
            }
        }

        private void add_number(int field, uint64 v) {
            if (!numbers.has_key(field)) numbers[field] = new Gee.ArrayList<uint64?>();
            numbers[field].add(v);
        }

        private void add_chunk(int field, Bytes b) {
            if (!chunks.has_key(field)) chunks[field] = new Gee.ArrayList<Bytes>();
            chunks[field].add(b);
        }

        public bool has(int field) {
            return numbers.has_key(field) || chunks.has_key(field);
        }

        public uint64 uint(int field, uint64 fallback = 0) {
            var list = numbers[field];
            return list != null && list.size > 0 ? list[list.size - 1] : fallback;
        }

        public int64 int(int field, int64 fallback = 0) {
            return numbers.has_key(field) ? (int64) uint(field) : fallback;
        }

        public bool flag(int field) {
            return uint(field) != 0;
        }

        public Bytes? bytes(int field) {
            var list = chunks[field];
            return list != null && list.size > 0 ? list[list.size - 1] : null;
        }

        public Bytes bytes_or_empty(int field) {
            return bytes(field) ?? new Bytes({});
        }

        public string text(int field, string fallback = "") {
            var b = bytes(field);
            if (b == null) return fallback;
            unowned uint8[] d = b.get_data();
            return ((string) d).make_valid((ssize_t) d.length);
        }

        public ProtoReader? message(int field) throws ProtoError {
            var b = bytes(field);
            return b != null ? new ProtoReader(b) : null;
        }

        public Gee.List<ProtoReader> messages(int field) throws ProtoError {
            var out_list = new Gee.ArrayList<ProtoReader>();
            var list = chunks[field];
            if (list != null) foreach (var b in list) out_list.add(new ProtoReader(b));
            return out_list;
        }
    }
}
