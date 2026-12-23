namespace Singularity.Nearby {

    public delegate void SendProgress(int64 done, int64 total);

    public class ForeignPeer : Object {
        public const int64 STALE_SECONDS = 120;

        public string id { get; construct; }
        public string protocol { get; construct; }
        public string name { get; set; default = ""; }
        public string device_type { get; set; default = "phone"; }
        public string address { get; set; default = ""; }
        public int port { get; set; default = 0; }
        public string scheme { get; set; default = "https"; }
        public string fingerprint { get; set; default = ""; }
        public Bytes? endpoint_info { get; set; default = null; }
        public int64 seen { get; set; default = 0; }

        public ForeignPeer(string id, string protocol) {
            Object(id: id, protocol: protocol);
            touch();
        }

        public void touch() {
            seen = get_monotonic_time();
        }

        public bool stale {
            get { return get_monotonic_time() - seen > STALE_SECONDS * TimeSpan.SECOND; }
        }

        public HashTable<string, Variant> to_dict() {
            var d = new HashTable<string, Variant>(str_hash, str_equal);
            d["id"] = id;
            d["name"] = name;
            d["type"] = device_type;
            d["icon"] = Device.icon_for(device_type);
            d["reachable"] = true;
            d["paired"] = false;
            d["pair-state"] = "none";
            d["protocol"] = protocol;
            d["address"] = address;
            d["can-receive"] = true;
            d["plugins"] = new string[] { "share" };
            return d;
        }
    }

    public class IncomingOffer : Object {
        public string id { get; construct; }
        public string protocol { get; construct; }
        public string sender { get; construct; }
        public string device_type { get; set; default = "phone"; }
        public string text { get; set; default = ""; }
        public string pin { get; set; default = ""; }
        public string peer_id { get; set; default = ""; }
        public Decision decision { get; private set; default = Decision.UNDECIDED; }
        public Gee.ArrayList<IncomingFile> files { get; default = new Gee.ArrayList<IncomingFile>(); }
        public Cancellable cancellable { get; default = new Cancellable(); }

        private SourceFunc? waiting = null;

        public signal void decided();

        public IncomingOffer(string protocol, string sender) {
            Object(id: Uuid.string_random(), protocol: protocol, sender: sender);
        }

        public string device_id {
            owned get { return peer_id != "" ? peer_id : protocol + ":" + sender; }
        }

        public IncomingFile add_file(string name, int64 size) {
            string fid = Uuid.string_random();
            var f = new IncomingFile(fid, Files.safe_name(name), size, Path.build_filename(Files.staging_dir(), fid + ".part"));
            files.add(f);
            return f;
        }

        public int64 total_size {
            get {
                int64 t = 0;
                foreach (var f in files) t += int64.max(0, f.size);
                return t;
            }
        }

        public string summary() {
            if (files.size == 0) return text;
            if (files.size == 1) return files[0].filename;
            return ngettext("%d file", "%d files", files.size).printf(files.size);
        }

        public void decide(bool accept) {
            if (decision != Decision.UNDECIDED) return;
            decision = accept ? Decision.ACCEPTED : Decision.DECLINED;
            decided();
            if (waiting != null) {
                var cb = (owned) waiting;
                waiting = null;
                Idle.add((owned) cb);
            }
        }

        public async bool wait() {
            if (decision == Decision.UNDECIDED) {
                waiting = wait.callback;
                yield;
            }
            return decision == Decision.ACCEPTED;
        }

        public void cancel() {
            cancellable.cancel();
            decide(false);
        }
    }

    public interface ForeignHost : Object {
        public abstract string own_name();
        public abstract string own_type();
        public abstract string own_id();
        public abstract bool visible_to_everyone();
        public abstract void peer_seen(ForeignPeer peer);
        public abstract void offer(IncomingOffer offer);
        public abstract void offer_progress(IncomingOffer offer, IncomingFile file, int64 done);
        public abstract void offer_file_done(IncomingOffer offer, IncomingFile file, bool ok, string detail);
        public abstract void offer_text(IncomingOffer offer);
    }

    public abstract class ForeignProtocol : Object {
        public ForeignHost host { get; construct; }

        public abstract string id { get; }
        public abstract bool start();
        public abstract void stop();
        public abstract void visibility_changed();
        public abstract void scan();
        public abstract async void send(ForeignPeer peer, Gee.List<File> files, string? text, Cancellable? cancellable, SendProgress progress) throws Error;

        protected static async Gee.List<FileInfo> describe(Gee.List<File> files, out int64 total) throws Error {
            var infos = new Gee.ArrayList<FileInfo>();
            total = 0;
            foreach (var f in files) {
                var info = yield f.query_info_async(FileAttribute.STANDARD_SIZE + "," + FileAttribute.STANDARD_DISPLAY_NAME + "," + FileAttribute.STANDARD_TYPE + "," + FileAttribute.STANDARD_CONTENT_TYPE,
                    FileQueryInfoFlags.NONE, Priority.DEFAULT, null);
                if (info.get_file_type() != FileType.REGULAR) throw new IOError.NOT_REGULAR_FILE(_("%s is not a file").printf(info.get_display_name()));
                total += info.get_size();
                infos.add(info);
            }
            return infos;
        }

        protected static string mime_of(FileInfo info) {
            string? ct = info.get_content_type();
            string? mime = ct != null ? ContentType.get_mime_type(ct) : null;
            return mime ?? "application/octet-stream";
        }
    }
}
