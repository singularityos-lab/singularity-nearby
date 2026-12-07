namespace Singularity.Nearby {

    public class Owner : Object {
        public const string ACCOUNTS_BUS = "dev.sinty.Accounts";
        public const string ACCOUNTS_PATH = "/dev/sinty/Accounts";

        public string contacts_dir { get; construct; }
        public string email { get; private set; default = ""; }
        public string hash { get; private set; default = ""; }

        private Gee.HashMap<string, string> contacts = new Gee.HashMap<string, string>();
        private FileMonitor? monitor = null;
        private uint reload = 0;
        private uint watch = 0;

        public signal void changed();

        public Owner(string contacts_dir) {
            Object(contacts_dir: contacts_dir);
        }

        public static string default_contacts_dir() {
            return Path.build_filename(Environment.get_user_data_dir(), "singularity", "contacts");
        }

        public static string hash_of(string email) {
            string e = email.strip().down();
            if (e == "" || !e.contains("@")) return "";
            return Checksum.compute_for_string(ChecksumType.SHA256, "sinty-owner:" + e).substring(0, 32);
        }

        public static bool valid_hash(string h) {
            if (h.length != 32) return false;
            for (int i = 0; i < h.length; i++) if (!h[i].isxdigit()) return false;
            return true;
        }

        public void start() {
            load_contacts();
            try {
                var dir = File.new_for_path(contacts_dir);
                DirUtils.create_with_parents(contacts_dir, 0700);
                monitor = dir.monitor_directory(FileMonitorFlags.WATCH_MOVES, null);
                monitor.changed.connect(() => {
                    if (reload != 0) Source.remove(reload);
                    reload = Timeout.add(500, () => {
                        reload = 0;
                        load_contacts();
                        changed();
                        return Source.REMOVE;
                    });
                });
            } catch (Error e) {
                debug("nearby: contacts are not watched: %s", e.message);
            }
            watch = Bus.watch_name(BusType.SESSION, ACCOUNTS_BUS, BusNameWatcherFlags.NONE, (conn) => refresh.begin(conn), () => use_email(""));
        }

        public void use_email(string value) {
            string h = hash_of(value);
            if (h == hash) return;
            email = h != "" ? value.strip().down() : "";
            hash = h;
            changed();
        }

        private async void refresh(DBusConnection conn) {
            try {
                var reply = yield conn.call(ACCOUNTS_BUS, ACCOUNTS_PATH, ACCOUNTS_BUS, "ListAccounts", null,
                    new VariantType("(aa{sv})"), DBusCallFlags.NONE, 5000, null);
                string chosen = "";
                var list = reply.get_child_value(0);
                for (size_t i = 0; i < list.n_children(); i++) {
                    var dict = new VariantDict(list.get_child_value(i));
                    string provider = "", identity = "";
                    dict.lookup("provider", "s", out provider);
                    dict.lookup("identity", "s", out identity);
                    if (!identity.contains("@")) continue;
                    if (provider == "sinty") {
                        chosen = identity;
                        break;
                    }
                    if (chosen == "") chosen = identity;
                }
                use_email(chosen);
            } catch (Error e) {
                debug("nearby: no account: %s", e.message);
            }
        }

        public void load_contacts() {
            contacts.clear();
            scan(contacts_dir, 0);
        }

        private void scan(string dir, int depth) {
            if (depth > 3) return;
            Dir d;
            try {
                d = Dir.open(dir);
            } catch (FileError e) {
                return;
            }
            string? name;
            while ((name = d.read_name()) != null) {
                string path = Path.build_filename(dir, name);
                if (FileUtils.test(path, FileTest.IS_DIR)) {
                    scan(path, depth + 1);
                    continue;
                }
                if (!name.has_suffix(".vcf")) continue;
                read_card(path);
            }
        }

        private void read_card(string path) {
            string data;
            try {
                if (!FileUtils.get_contents(path, out data)) return;
            } catch (FileError e) {
                return;
            }
            string display = "";
            var emails = new Gee.ArrayList<string>();
            foreach (string raw in data.replace("\r\n ", "").replace("\n ", "").split("\n")) {
                string line = raw.strip();
                int colon = line.index_of_char(':');
                if (colon <= 0) continue;
                string key = line.substring(0, colon).up();
                string value = line.substring(colon + 1).strip();
                if (key == "FN") display = value.replace("\\,", ",");
                else if (key == "EMAIL" || key.has_prefix("EMAIL;")) emails.add(value);
                else if (key == "END" && value.up() == "VCARD") {
                    foreach (string e in emails) {
                        string h = hash_of(e);
                        if (h != "") contacts[h] = display != "" ? display : e;
                    }
                    display = "";
                    emails.clear();
                }
            }
        }

        public string? contact_name(string h) {
            return contacts[h];
        }

        public bool is_contact(string h) {
            return h != "" && contacts.has_key(h);
        }
    }
}
