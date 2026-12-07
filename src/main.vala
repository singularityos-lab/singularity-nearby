using Singularity.Nearby;

int open_link(string link) {
    try {
        var bus = Bus.get_sync(BusType.SESSION);
        bus.call_sync("dev.sinty.Nearby", "/dev/sinty/Nearby/Collab", "dev.sinty.Collab1", "OpenLink",
            new Variant("(s)", link), null, DBusCallFlags.NONE, 15000, null);
        return 0;
    } catch (Error e) {
        printerr("%s\n", e.message);
        return 1;
    }
}

int main(string[] args) {
    Intl.setlocale(LocaleCategory.ALL, "");
    if (args.length == 3 && args[1] == "--join") return open_link(args[2]);
    var system = SystemConfig.load();
    if (!system.enabled) {
        message("nearby: disabled in %s", system.source ?? "nearby.conf");
        return 0;
    }
    var config = new UserConfig(Environment.get_variable("SINGULARITY_NEARBY_DIR") ?? UserConfig.default_dir());
    try {
        config.load();
    } catch (Error e) {
        critical("nearby: cannot load the settings: %s", e.message);
        return 1;
    }
    var loop = new MainLoop();
    Service? service = null;
    Bus.own_name(BusType.SESSION, "dev.sinty.Nearby", BusNameOwnerFlags.NONE,
        (conn) => {
            try {
                service = new Service(conn, config, system);
                conn.register_object("/dev/sinty/Nearby", service);
                conn.register_object("/dev/sinty/Nearby/Collab", service.collab);
                service.start();
            } catch (Error e) {
                critical("nearby: cannot start: %s", e.message);
                loop.quit();
            }
        },
        () => {},
        () => {
            warning("nearby: lost or could not own dev.sinty.Nearby");
            loop.quit();
        });
    Unix.signal_add(Posix.Signal.TERM, () => {
        loop.quit();
        return Source.REMOVE;
    });
    Unix.signal_add(Posix.Signal.INT, () => {
        loop.quit();
        return Source.REMOVE;
    });
    loop.run();
    if (service != null) service.collab.save_now();
    return 0;
}
