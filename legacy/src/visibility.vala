namespace Singularity.Nearby {

    public class Visibility : Object {
        public const string NOBODY = "nobody";
        public const string DEVICES = "devices";
        public const string CONTACTS = "contacts";
        public const string EVERYONE = "everyone";
        public const int64 EVERYONE_SECONDS = 600;

        public UserConfig config { get; construct; }
        private uint expiry = 0;

        public signal void changed();

        public Visibility(UserConfig config) {
            Object(config: config);
        }

        public static bool valid(string mode) {
            return mode == NOBODY || mode == DEVICES || mode == CONTACTS || mode == EVERYONE;
        }

        public string mode {
            owned get { return config.visibility; }
        }

        public int64 everyone_until {
            get { return config.visibility == EVERYONE ? config.visibility_until : 0; }
        }

        public bool everyone { get { return config.visibility == EVERYONE; } }
        public bool contacts { get { return config.visibility == CONTACTS || everyone; } }
        public bool own_devices { get { return config.visibility != NOBODY; } }

        public void start() {
            if (config.visibility == EVERYONE) {
                int64 left = config.visibility_until - get_real_time() / TimeSpan.SECOND;
                if (left <= 0) end_everyone();
                else arm(left);
            }
        }

        public bool set_mode(string wanted) {
            if (!valid(wanted)) return false;
            if (expiry != 0) Source.remove(expiry);
            expiry = 0;
            if (wanted == EVERYONE) {
                if (config.visibility != EVERYONE) config.visibility_after = config.visibility;
                config.visibility = EVERYONE;
                config.visibility_until = get_real_time() / TimeSpan.SECOND + EVERYONE_SECONDS;
                arm(EVERYONE_SECONDS);
            } else {
                config.visibility = wanted;
                config.visibility_until = 0;
                config.visibility_after = wanted;
            }
            save();
            changed();
            return true;
        }

        private void arm(int64 seconds) {
            expiry = Timeout.add_seconds((uint) seconds.clamp(1, EVERYONE_SECONDS), () => {
                expiry = 0;
                end_everyone();
                return Source.REMOVE;
            });
        }

        private void end_everyone() {
            string back = config.visibility_after;
            config.visibility = valid(back) && back != EVERYONE ? back : CONTACTS;
            config.visibility_until = 0;
            save();
            changed();
        }

        private void save() {
            try {
                config.save();
            } catch (Error e) {
                warning("nearby: cannot save visibility: %s", e.message);
            }
        }
    }
}
