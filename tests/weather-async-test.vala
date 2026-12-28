// What the weather indicator must not do on the main loop: wait for a service, a disk or a long parse

private static TestDBus bus;
private static string home;

private static void wait_for (owned Condition condition, string what) {
    var deadline = get_monotonic_time () + 10 * TimeSpan.SECOND;
    while (!condition ()) {
        if (get_monotonic_time () > deadline) {
            error ("Timed out waiting for %s", what);
        }

        MainContext.default ().iteration (false);
    }
}

private delegate bool Condition ();

private static void settle (uint milliseconds = 200) {
    var end = get_monotonic_time () + milliseconds * TimeSpan.MILLISECOND;
    while (get_monotonic_time () < end) {
        MainContext.default ().iteration (false);
        Thread.usleep (500);
    }
}

// Another process that already has the Weather name, and takes its time to answer
private class SlowOwner : Object {
    private DBusConnection connection;
    public int delay = 0;

    public SlowOwner () throws Error {
        connection = new DBusConnection.for_address_sync (
            Environment.get_variable ("DBUS_SESSION_BUS_ADDRESS"),
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION
        );
        connection.add_filter (filter);
        connection.call_sync (
            "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
            new Variant ("(su)", Weather.WeatherService.APP_ID, 0), null, DBusCallFlags.NONE, -1
        );
    }

    private DBusMessage? filter (DBusConnection bus, owned DBusMessage message, bool incoming) {
        if (!incoming || message.get_message_type () != DBusMessageType.METHOD_CALL) {
            return message;
        }

        Thread.usleep (AtomicInt.get (ref delay) * 1000);
        var reply = new DBusMessage.method_reply (message);
        if (message.get_member () == "DescribeAll") {
            reply.set_body (new Variant.tuple ({ new VariantBuilder (new VariantType ("a{s(bgav)}")).end () }));
        }

        try {
            bus.send_message (reply, DBusSendMessageFlags.NONE, null);
        } catch (Error e) {
            error ("%s", e.message);
        }

        return null;
    }
}

private class SlowPlaces : Object, Weather.Places {
    private Weather.Places real = new Weather.GWeatherPlaces ();
    public int delay = 0;
    public int lookups = 0;

    public GWeather.Location? nearest (double latitude, double longitude) {
        AtomicInt.inc (ref lookups);
        Thread.usleep (delay * 1000);
        return real.nearest (latitude, longitude);
    }

    public GWeather.Location? restore (Variant stored) {
        AtomicInt.inc (ref lookups);
        Thread.usleep (delay * 1000);
        return real.restore (stored);
    }
}

private static SlowOwner owner;

private static void a_slow_name_owner_does_not_stall () {
    AtomicInt.set (ref owner.delay, 300);
    var stall = new Test.Stall ();
    var notifier = new Weather.Notifier ();
    var ms = stall.finish (800);
    AtomicInt.set (ref owner.delay, 0);
    assert_true (ms < Test.Stall.LIMIT_MS);
    assert_nonnull (notifier);
}

private static void a_slow_record_does_not_stall () {
    var folder = home + "/data/" + Weather.WeatherService.APP_ID;
    var path = folder + "/alerts.ini";
    DirUtils.create_with_parents (folder, 0700);
    assert_cmpint (Posix.mkfifo (path, 0600), CompareOperator.EQ, 0);
    var writer = new Thread<bool> ("record", () => {
        Thread.usleep (300000);
        var stream = FileStream.open (path, "w");
        stream.puts ("[one]\nrank=45\nids=one;\n");
        return true;
    });
    var stall = new Test.Stall ();
    var notifier = new Weather.Notifier ();
    var ms = stall.finish (800);
    writer.join ();
    assert_true (ms < Test.Stall.LIMIT_MS);
    assert_nonnull (notifier);
    FileUtils.unlink (path);
}

private static void the_record_is_written_afterwards () {
    var path = home + "/record.ini";
    var tracker = new Weather.AlertTracker (path);
    var alert = new Weather.Alert () {
        id = "a", event = "Tornado Warning", severity = "Extreme", urgency = "Immediate", status = "Actual"
    };
    var list = new Gee.ArrayList<Weather.Alert> ();
    list.add (alert);
    Gee.ArrayList<Weather.AlertTracker.Announcement> announce;
    string[] withdraw;
    tracker.update (list, out announce, out withdraw);
    // Not while the main loop waits
    assert_false (FileUtils.test (path, FileTest.EXISTS));
    wait_for (() => FileUtils.test (path, FileTest.EXISTS), "the record");
}

private static void choose (double latitude, double longitude) {
    var city = GWeather.Location.get_world ().find_nearest_city (latitude, longitude);
    var settings = new Settings ("com.oculusdesktop.panel.weather");
    settings.set_value ("location", new Variant.maybe (null, new Variant.variant (city.serialize ())));
}

private static void looking_up_places_does_not_stall () {
    choose (36.15, -95.99);
    var places = new SlowPlaces () { delay = 300 };
    var notifier = new Weather.Notifier ();
    settle ();
    var stall = new Test.Stall ();
    var service = new Weather.WeatherService (notifier, places);
    var ms = stall.finish (800);
    assert_true (ms < Test.Stall.LIMIT_MS);
    wait_for (() => service.latitude > 36 && service.latitude < 37, "the place");
    assert_true (service.in_nws_area);

    // The same choice is not looked up again
    var lookups = AtomicInt.get (ref places.lookups);
    service.refresh (0);
    settle (500);
    assert_cmpint (AtomicInt.get (ref places.lookups), CompareOperator.EQ, lookups);
    new Settings ("com.oculusdesktop.panel.weather").reset ("location");
}

private static void a_refresh_that_changes_nothing_is_silent () {
    var settings = new Settings ("com.oculusdesktop.panel.weather");
    settings.set_boolean ("enabled", false);
    var service = new Weather.WeatherService (new Weather.Notifier ());
    settle (500);
    var changes = 0;
    service.changed.connect (() => changes++);
    service.refresh ();
    service.refresh ();
    service.refresh ();
    assert_cmpint (changes, CompareOperator.EQ, 0);
    settings.reset ("enabled");
}

private static void a_long_forecast_does_not_stall () {
    // Served from a thread of its own, so that only the reading of it is on this loop
    var context = new MainContext ();
    var loop = new MainLoop (context);
    var port = 0;
    var now = new DateTime.now_utc ().format ("%Y-%m-%dT%H:%M:%S+00:00");
    string[] periods = {};
    for (int i = 0; i < 40000; i++) {
        periods += """{"startTime": "%s", "endTime": "2099-01-01T00:00:00+00:00", "temperature": 1,
            "windSpeed": "1 km/h", "shortForecast": "Sunny", "icon": "https://x/icons/land/day/skc?size=small"}""".printf (now);
    }

    var hourly = """{"properties": {"periods": [%s]}}""".printf (string.joinv (",", periods));
    var server = new Thread<bool> ("server", () => {
        context.push_thread_default ();
        var soup = (Soup.Server) Object.new (typeof (Soup.Server));
        soup.add_handler (null, (s, message, path) => {
            var base_url = "http://127.0.0.1:%d".printf (AtomicInt.get (ref port));
            var body = path.has_prefix ("/points/")
                ? """{"properties": {"forecast": "%s/forecast", "forecastHourly": "%s/hourly"}}""".printf (base_url, base_url)
                : path == "/hourly" ? hourly : """{"properties": {"periods": []}}""";
            message.set_status (200, null);
            message.set_response ("application/json", Soup.MemoryUse.COPY, body.data);
        });
        try {
            soup.listen_local (0, Soup.ServerListenOptions.IPV4_ONLY);
        } catch (Error e) {
            error ("%s", e.message);
        }

        AtomicInt.set (ref port, soup.get_uris ().data.get_port ());
        loop.run ();
        soup.disconnect ();
        context.pop_thread_default ();
        return true;
    });
    while (AtomicInt.get (ref port) == 0) {
        Thread.usleep (1000);
    }

    Environment.set_variable ("OCULUS_WEATHER_NWS_URL", "http://127.0.0.1:%d".printf (port), true);
    var done = false;
    var stall = new Test.Stall ();
    new Weather.NwsProvider ().fetch.begin (36.0, -96.0, new Cancellable (), (obj, result) => {
        try {
            var report = ((Weather.NwsProvider) obj).fetch.end (result);
            assert_cmpint (report.hours.size, CompareOperator.GT, 0);
        } catch (Error e) {
            error ("%s", e.message);
        }

        done = true;
    });
    wait_for (() => done, "the forecast");
    var ms = stall.finish (10);
    loop.quit ();
    server.join ();
    assert_true (ms < Test.Stall.LIMIT_MS);
}

public static int main (string[] args) {
    try {
        home = DirUtils.make_tmp ("weather-async-XXXXXX");
    } catch (Error e) {
        error ("%s", e.message);
    }

    // Before anything asks GLib for a user folder
    Environment.set_variable ("HOME", home, true);
    Environment.set_variable ("XDG_DATA_HOME", home + "/data", true);
    Environment.set_variable ("XDG_CACHE_HOME", home + "/cache", true);
    Environment.set_variable ("XDG_RUNTIME_DIR", home, true);
    Environment.set_variable ("GIO_USE_NETWORK_MONITOR", "base", true);
    foreach (unowned var name in new string[] { "http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY" }) {
        Environment.unset_variable (name);
    }

    if (Environment.find_program_in_path ("dbus-daemon") == null) {
        return 77;
    }

    // Never stopped: its watcher ends it with the test
    bus = new TestDBus (TestDBusFlags.NONE);
    bus.up ();
    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", bus.get_bus_address (), true);
    // Nothing is asked of a real weather service
    Environment.set_variable ("OCULUS_WEATHER_NWS_URL", "http://127.0.0.1:9", true);

    GLib.Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);
    try {
        owner = new SlowOwner ();
    } catch (Error e) {
        error ("%s", e.message);
    }

    GLib.Test.add_func ("/weather-async/name-owner", a_slow_name_owner_does_not_stall);
    GLib.Test.add_func ("/weather-async/record-read", a_slow_record_does_not_stall);
    GLib.Test.add_func ("/weather-async/record-written", the_record_is_written_afterwards);
    GLib.Test.add_func ("/weather-async/places", looking_up_places_does_not_stall);
    GLib.Test.add_func ("/weather-async/unchanged", a_refresh_that_changes_nothing_is_silent);
    GLib.Test.add_func ("/weather-async/long-forecast", a_long_forecast_does_not_stall);
    return GLib.Test.run ();
}
