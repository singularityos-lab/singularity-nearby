namespace Singularity.Nearby {

    public class AppAudioCarry : Object {
        public static string path() {
            return Path.build_filename(Environment.get_user_config_dir(), "singularity", "app-audio.json");
        }

        public static string[] keys(string app_id) {
            string[] result = { app_id };
            var info = new DesktopAppInfo(app_id + ".desktop");
            string? exec = info != null ? info.get_executable() : null;
            if (exec != null && exec != "") {
                string base_name = Path.get_basename(exec);
                if (base_name != app_id) result += base_name;
            }
            return result;
        }

        private static Json.Object load() {
            try {
                string text;
                if (FileUtils.get_contents(path(), out text)) {
                    var node = Json.from_string(text);
                    if (node != null && node.get_node_type() == Json.NodeType.OBJECT) return node.get_object();
                }
            } catch (Error e) {
                debug("nearby: app audio: %s", e.message);
            }
            return new Json.Object();
        }

        public static string export(string app_id) {
            var root = load();
            if (!root.has_member("apps")) return "";
            var apps = root.get_object_member("apps");
            foreach (string key in keys(app_id)) {
                if (!apps.has_member(key)) continue;
                var source = apps.get_object_member(key);
                var o = new Json.Object();
                if (source.has_member("volume")) o.set_double_member("volume", source.get_double_member("volume"));
                if (source.has_member("max")) o.set_double_member("max", source.get_double_member("max"));
                if (o.get_size() == 0) continue;
                var node = new Json.Node(Json.NodeType.OBJECT);
                node.set_object(o);
                return Json.to_string(node, false);
            }
            return "";
        }

        public static void import(string app_id, string text) {
            if (text == "") return;
            try {
                var node = Json.from_string(text);
                if (node == null || node.get_node_type() != Json.NodeType.OBJECT) return;
                var carried = node.get_object();
                var root = load();
                if (!root.has_member("apps")) root.set_object_member("apps", new Json.Object());
                var apps = root.get_object_member("apps");
                foreach (string key in keys(app_id)) {
                    var target = apps.has_member(key) ? apps.get_object_member(key) : new Json.Object();
                    if (carried.has_member("volume")) target.set_double_member("volume", carried.get_double_member("volume").clamp(0, 100));
                    if (carried.has_member("max")) target.set_double_member("max", carried.get_double_member("max").clamp(5, 100));
                    apps.set_object_member(key, target);
                }
                var out_node = new Json.Node(Json.NodeType.OBJECT);
                out_node.set_object(root);
                DirUtils.create_with_parents(Path.get_dirname(path()), 0700);
                FileUtils.set_contents(path(), Json.to_string(out_node, true));
            } catch (Error e) {
                warning("nearby: cannot keep the volume of %s: %s", app_id, e.message);
            }
        }
    }
}
