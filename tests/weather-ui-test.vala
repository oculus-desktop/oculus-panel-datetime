// The weather indicator, popover and radar against a stand-in for the weather services on this machine. Both buses
// are the test's own, the chosen place is from libgweather's own list, and no request leaves the computer.

// Never stopped: that waits half a minute for the panel's connections. Its watcher ends it with the test.
private static TestDBus bus;
private static string home;
private static string base_url;
private static Soup.Server server;
private static string requests;
private static bool failing = false;
private static bool warned = true;

private static Weather.Indicator indicator;
private static Weather.PopoverWidget popover;
private static Gtk.Widget panel;
private static Gtk.Window window;
private static Gtk.Application application;
private static FakeDesktop desktop;
private static string toggled;

private delegate bool Condition ();

private static void wait_for (Condition condition, string what) {
    var deadline = get_monotonic_time () + 10 * TimeSpan.SECOND;
    while (!condition ()) {
        if (get_monotonic_time () > deadline) {
            error ("Timed out waiting for %s. Requested: %s", what, requests);
        }

        MainContext.default ().iteration (false);
    }
}

private static void settle (uint milliseconds = 200) {
    var done = false;
    Timeout.add (milliseconds, () => {
        done = true;
        return Source.REMOVE;
    });
    while (!done) {
        MainContext.default ().iteration (true);
    }
}

// The session and login managers and the notification service, on a thread of their own
private class FakeDesktop : Object {
    private DBusConnection connection;
    private Mutex mutex = Mutex ();
    private string calls = "";
    private uint32 last_id = 0;

    public FakeDesktop () throws Error {
        connection = new DBusConnection.for_address_sync (
            Environment.get_variable ("DBUS_SESSION_BUS_ADDRESS"),
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION
        );
        connection.add_filter (filter);
        foreach (unowned var name in new string[] {
            "org.gnome.SessionManager", "org.freedesktop.Notifications", "org.freedesktop.login1",
            "org.freedesktop.Accounts"
        }) {
            connection.call_sync (
                "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                new Variant ("(su)", name, 0), null, DBusCallFlags.NONE, -1
            );
        }
    }

    public string asked () {
        mutex.lock ();
        var copy = calls;
        mutex.unlock ();
        return copy;
    }

    public void forget () {
        mutex.lock ();
        calls = "";
        mutex.unlock ();
    }

    private void emit (string path, string iface, string name, Variant arguments) {
        try {
            connection.emit_signal (null, path, iface, name, arguments);
        } catch (Error e) {
            error ("%s", e.message);
        }
    }

    public void presence (uint32 status) {
        emit ("/org/gnome/SessionManager/Presence", "org.gnome.SessionManager.Presence", "StatusChanged",
              new Variant ("(u)", status));
    }

    public void sleeping (bool value) {
        emit ("/org/freedesktop/login1", "org.freedesktop.login1.Manager", "PrepareForSleep",
              new Variant ("(b)", value));
    }

    private DBusMessage? filter (DBusConnection bus, owned DBusMessage message, bool incoming) {
        if (!incoming || message.get_message_type () != DBusMessageType.METHOD_CALL) {
            return message;
        }

        unowned var member = message.get_member ();
        var body = message.get_body ();
        var reply = new DBusMessage.method_reply (message);
        mutex.lock ();
        if (member.has_prefix ("FindUser")) {
            reply.set_body (new Variant ("(o)", "/org/freedesktop/Accounts/User"));
        } else if (member == "Get") {
            reply.set_body (new Variant ("(v)", new Variant.int32 (0)));
        } else if (member == "GetAll") {
            var values = new VariantBuilder (new VariantType ("a{sv}"));
            values.add ("{sv}", "Status", new Variant.uint32 (0));
            reply.set_body (new Variant.tuple ({ values.end () }));
        } else if (member == "Notify") {
            calls += "Notify %s;".printf (body.get_child_value (3).get_string ());
            reply.set_body (new Variant ("(u)", ++last_id));
        } else if (member == "GetCapabilities") {
            reply.set_body (new Variant.tuple ({ new Variant.strv ({ "actions", "body" }) }));
        } else if (member == "GetServerInformation") {
            reply.set_body (new Variant ("(ssss)", "test", "test", "1", "1.2"));
        } else {
            calls += member + ";";
        }

        mutex.unlock ();
        try {
            bus.send_message (reply, DBusSendMessageFlags.NONE, null);
        } catch (Error e) {
            error ("%s", e.message);
        }

        return null;
    }
}

private static string stamp (DateTime time) {
    return time.format ("%Y-%m-%dT%H:%M:%S+00:00");
}

private static string points () {
    var now = new DateTime.now_utc ();
    var day = new DateTime.utc (now.get_year (), now.get_month (), now.get_day_of_month (), 6, 30, 0);
    return """{"properties": {"forecast": "%s/forecast", "forecastHourly": "%s/hourly",
        "observationStations": "%s/stations",
        "relativeLocation": {"properties": {"city": "Testville", "state": "OK"}},
        "astronomicalData": {"sunrise": "%s", "sunset": "%s"}}}""".printf (
        base_url, base_url, base_url, stamp (day), stamp (day.add_hours (11))
    );
}

private static string hourly () {
    var now = new DateTime.now_utc ();
    string[] periods = {};
    for (int i = 0; i < 8; i++) {
        periods += """{"startTime": "%s", "endTime": "%s", "isDaytime": true, "temperature": %d,
            "relativeHumidity": {"value": 55}, "windSpeed": "16 km/h", "windDirection": "NW",
            "shortForecast": "Sunny", "icon": "https://x/icons/land/day/skc?size=small"}""".printf (
            stamp (now.add_hours (i)), stamp (now.add_hours (i + 1)), 10 + i
        );
    }

    return """{"properties": {"periods": [%s]}}""".printf (string.joinv (",", periods));
}

private static string forecast () {
    var now = new DateTime.now_utc ();
    var noon = new DateTime.utc (now.get_year (), now.get_month (), now.get_day_of_month (), 12, 0, 0);
    string[] periods = {};
    for (int i = 0; i < 6; i++) {
        periods += """{"startTime": "%s", "isDaytime": true, "temperature": 25, "shortForecast": "Rain",
            "icon": "https://x/icons/land/day/rain?size=small"}""".printf (stamp (noon.add_days (i)));
        periods += """{"startTime": "%s", "isDaytime": false, "temperature": 5, "shortForecast": "Clear",
            "icon": "https://x/icons/land/night/skc?size=small"}""".printf (stamp (noon.add_days (i).add_hours (7)));
    }

    return """{"properties": {"periods": [%s]}}""".printf (string.joinv (",", periods));
}

private static string observation () {
    return """{"properties": {"timestamp": "%s", "temperature": {"value": 20}, "windChill": {"value": 18},
        "textDescription": "Mostly Cloudy", "icon": "https://x/icons/land/day/bkn?size=small"}}""".printf (
        stamp (new DateTime.now_utc ())
    );
}

private static string alerts () {
    if (!warned) {
        return """{"features": []}""";
    }

    var now = new DateTime.now_utc ();
    return """{"features": [
        {"properties": {"id": "one", "event": "Tornado Warning", "severity": "Extreme", "urgency": "Immediate",
            "status": "Actual", "messageType": "Alert", "headline": "Take shelter now", "areaDesc": "Test County",
            "description": "A tornado\nwas seen.\n\nIt moves east.", "instruction": "Go to a basement.",
            "senderName": "NWS Testville", "sent": "%s", "expires": "%s"}},
        {"properties": {"id": "two", "event": "Wind Advisory", "severity": "Moderate", "urgency": "Expected",
            "status": "Actual", "messageType": "Alert", "sent": "%s", "expires": "%s"}}
    ]}""".printf (stamp (now), stamp (now.add_hours (2)), stamp (now), stamp (now.add_hours (3)));
}

private static uint8[] picture (int width, int height, uint32 colour) {
    var pixbuf = new Gdk.Pixbuf (Gdk.Colorspace.RGB, true, 8, width, height);
    pixbuf.fill (colour);
    uint8[] data;
    try {
        pixbuf.save_to_buffer (out data, "png");
    } catch (Error e) {
        error ("%s", e.message);
    }

    return data;
}

private static string radar_times () {
    var now = new DateTime.now_utc ();
    string[] stamps = {};
    // Every five minutes for an hour and a half, of which about every other one is shown
    for (int i = 18; i >= 0; i--) {
        stamps += stamp (now.add_minutes (-5 * i));
    }

    return "<WMS_Capabilities><Dimension name=\"time\" default=\"current\">%s</Dimension></WMS_Capabilities>".printf (
        string.joinv (",", stamps)
    );
}

private static void serve (Soup.Server s, Soup.ServerMessage message, string path, HashTable<string, string>? query) {
    var asked = query != null && query["request"] != null ? query["request"] : "";
    if (asked == "GetMap") {
        requests += "GetMap %s %sx%s;".printf (path, query["width"], query["height"]);
    } else {
        requests += "%s %s;".printf (path, asked);
    }

    if (failing || "/BAD/" in path) {
        message.set_status (500, null);
        return;
    }

    message.set_status (200, null);
    if (path.has_prefix ("/tile/")) {
        // A plain white map
        message.set_response ("image/png", Soup.MemoryUse.COPY, picture (256, 256, 0xffffffffu));
        return;
    }

    if (asked == "GetMap") {
        // Nothing falling
        message.set_response ("image/png", Soup.MemoryUse.COPY,
                              picture (int.parse (query["width"]), int.parse (query["height"]), 0x00000000u));
        return;
    }

    string body;
    if (path.has_prefix ("/points/")) {
        body = points ();
    } else if (path == "/hourly") {
        body = hourly ();
    } else if (path == "/forecast") {
        body = forecast ();
    } else if (path == "/stations") {
        body = """{"features": [{"properties": {"stationIdentifier": "BAD"}},
                                {"properties": {"stationIdentifier": "GOOD"}}]}""";
    } else if (path.has_prefix ("/stations/")) {
        body = observation ();
    } else if (path.has_prefix ("/alerts/")) {
        body = alerts ();
    } else if (asked == "GetCapabilities") {
        body = radar_times ();
    } else {
        message.set_status (404, null);
        return;
    }

    message.set_response ("application/json", Soup.MemoryUse.COPY, body.data);
}

private static void collect (Gtk.Widget root, Type type, GenericArray<Gtk.Widget> into) {
    if (root.get_type ().is_a (type)) {
        into.add (root);
    }

    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
        collect (child, type, into);
    }
}

private static GenericArray<Gtk.Widget> all (Gtk.Widget root, Type type) {
    var found = new GenericArray<Gtk.Widget> ();
    collect (root, type, found);
    return found;
}

private static string text_of (Gtk.Widget root) {
    var text = "";
    var labels = all (root, typeof (Gtk.Label));
    for (int i = 0; i < labels.length; i++) {
        text += ((Gtk.Label) labels[i]).label + "|";
    }

    return text;
}

private static Gtk.Button button (Gtk.Widget root, string name) {
    var buttons = all (root, typeof (Gtk.Button));
    for (int i = 0; i < buttons.length; i++) {
        var found = (Gtk.Button) buttons[i];
        if (found.tooltip_text == name || name + "|" in text_of (found)) {
            return found;
        }
    }

    error ("No button called %s", name);
}

private static string log_of (string name) {
    string text;
    try {
        FileUtils.get_contents (home + "/" + name, out text);
    } catch (FileError e) {
        return "";
    }

    return text;
}

private static void choose (double latitude, double longitude) {
    var city = GWeather.Location.get_world ().find_nearest_city (latitude, longitude);
    var settings = new Settings ("com.oculusdesktop.panel.weather");
    settings.set_value ("location", new Variant.maybe (null, new Variant.variant (city.serialize ())));
}

/* The cases share one indicator, as a panel does. Each that needs a report gets the service answering, Tulsa chosen
 * and its warnings showing, the session in use and the popover closed; and leaves it so */
private static bool reporting = false;

private static void report_up (void* fixture) {
    failing = false;
    warned = true;
    new Settings ("com.oculusdesktop.panel.weather").reset ("enabled");
    desktop.presence (0);
    choose (36.15, -95.99);
    // A case before may have left a report without warnings: waking up asks again. A wake-up while its last request is
    // still in flight is ignored, so keep waking until the warning shows
    int64 woken = 0;
    wait_for (() => {
        if (indicator.visible && "Tornado Warning" == panel.tooltip_text) {
            return true;
        }

        if (get_monotonic_time () - woken > TimeSpan.SECOND) {
            woken = get_monotonic_time ();
            desktop.sleeping (false);
        }

        return false;
    }, "the report");
    var units = new Settings ("org.gnome.GWeather4");
    units.set_string ("temperature-unit", "centigrade");
    units.set_string ("speed-unit", "kph");
    wait_for (() => "20°|" in text_of (panel), "centigrade");
    requests = "";
    reporting = true;
}

private static void report_down (void* fixture) {
    // GLib also calls this for a case that a filtered run leaves out, which was never set up
    if (!reporting) {
        return;
    }

    reporting = false;
    failing = false;
    indicator.closed ();
}

/* The radar on its own, in a window that goes afterwards */
private static Gtk.Window? radar_window = null;

private static void radar_up (void* fixture) {
    radar_window = new Gtk.Window () {
        default_width = 500,
        default_height = 500
    };
}

private static void radar_down (void* fixture) {
    if (radar_window == null) {
        return;
    }

    failing = false;
    radar_window.destroy ();
    radar_window = null;
}

private static void a_failing_service_shows_nothing () {
    failing = true;
    requests = "";
    choose (35.47, -97.52);
    wait_for (() => "/points/" in requests && "/alerts/active" in requests, "both requests");
    settle ();
    assert_false (indicator.visible);
    popover.update ();
    assert_true ("Weather is not available right now|" in text_of (popover));
    failing = false;
}

private static void the_panel_shows_the_weather_and_warnings () {
    requests = "";
    // Another place is asked about at once, whatever failed before
    choose (36.15, -95.99);
    wait_for (() => indicator.visible && "Tornado Warning" == panel.tooltip_text, "the weather");
    wait_for (() => "20°|" in text_of (panel) || "68°|" in text_of (panel), "the temperature");
    assert_true ("/stations/BAD/observations/latest" in requests);
    assert_true ("/stations/GOOD/observations/latest" in requests);
    wait_for (() => "Notify Tornado Warning;" in desktop.asked (), "the notification");
    assert_false ("Wind Advisory" in desktop.asked ());
}

private static void the_popover_lays_out_the_report () {
    var units = new Settings ("org.gnome.GWeather4");
    units.set_string ("temperature-unit", "centigrade");
    units.set_string ("speed-unit", "kph");
    wait_for (() => "20°|" in text_of (panel), "centigrade");

    indicator.opened ();
    var text = text_of (popover);
    // Alerts first, the most severe at the top
    assert_true (text.index_of ("Tornado Warning|") < text.index_of ("Wind Advisory|"));
    foreach (unowned var expected in new string[] {
        "20°|", "Mostly Cloudy|", "Feels like|18°|", "Wind|16 km/h NW|", "Humidity|55%|", "National Weather Service|",
        "25°|", "5°|", "Rain|"
    }) {
        assert_true (expected in text);
    }

    units.set_string ("temperature-unit", "fahrenheit");
    wait_for (() => "68°|" in text_of (popover), "fahrenheit");
    units.set_string ("temperature-unit", "centigrade");
    wait_for (() => "20°|" in text_of (popover), "centigrade");

    var clock = new Settings ("org.gnome.desktop.interface");
    clock.set_string ("clock-format", "24h");
    popover.update ();
    assert_true ("06:30|" in text_of (popover));
    assert_true ("17:30|" in text_of (popover));
    clock.set_string ("clock-format", "12h");
    popover.update ();
    assert_false ("17:30|" in text_of (popover));
}

private static Gtk.Expander first_expander () {
    return (Gtk.Expander) all (popover, typeof (Gtk.Expander))[0];
}

private static void a_notification_opens_its_alert () {
    indicator.closed ();
    popover.update ();
    assert_false (first_expander ().expanded);
    assert_false ("Go to a basement." in text_of (popover));

    toggled = "";
    var actions = DBusActionGroup.get (
        application.get_dbus_connection (), Weather.WeatherService.APP_ID, "/com/oculusdesktop/weather"
    );
    actions.list_actions ();
    settle ();
    // The key of a warning without a VTEC code is its identifier
    actions.activate_action ("show-alert", new Variant.string ("one"));
    wait_for (() => toggled == "weather", "the indicator to open");
    assert_true (first_expander ().expanded);
    // The service's hard wraps are undone, its paragraphs kept
    assert_true ("Test County\n\nA tornado was seen.\n\nIt moves east.\n\nGo to a basement.\n\nNWS Testville|"
                 in text_of (popover));

    // Left open across a refresh, and closed again with the popover
    popover.update ();
    assert_true (first_expander ().expanded);
    first_expander ().expanded = false;
    popover.update ();
    assert_false (first_expander ().expanded);
    assert_false ("Go to a basement." in text_of (popover));
    indicator.closed ();
}

private static uint32 pixel (Gtk.Widget widget) {
    var paintable = new Gtk.WidgetPaintable (widget);
    var snapshot = new Gtk.Snapshot ();
    var width = widget.get_width ();
    var height = widget.get_height ();
    paintable.snapshot (snapshot, width, height);
    var node = snapshot.free_to_node ();
    if (node == null) {
        return 0;
    }

    var bounds = Graphene.Rect ();
    bounds.init (0, 0, width, height);
    var texture = window.get_renderer ().render_texture (node, bounds);
    var data = new uint8[texture.width * texture.height * 4];
    texture.download (data, texture.width * 4);
    // Well inside the card, away from its corners and the marker in the middle
    var offset = (texture.height / 4 * texture.width + texture.width / 4) * 4;
    return data[offset + 1];
}

private static void the_radar_plays_over_the_map () {
    indicator.opened ();
    requests = "";
    button (popover, "Radar").clicked ();
    var radar = (Weather.RadarView) all (popover, typeof (Weather.RadarView))[0];
    wait_for (() => "GetMap /conus/conus_bref_qcd/ows 328x300;" in requests, "the radar pictures");
    wait_for (() => !("Loading…|" in text_of (radar)), "the time of the picture");
    assert_true ("/tile/7/" in requests);
    assert_true (" GetCapabilities;" in requests);

    // Rests on the newest picture, then starts again from the oldest
    var newest = text_of (radar);
    wait_for (() => text_of (radar) != newest, "the animation");
    button (radar, "Pause").clicked ();
    var held = text_of (radar);
    settle (1200);
    assert_cmpstr (text_of (radar), EQ, held);
    button (radar, "Play").clicked ();
    wait_for (() => text_of (radar) != held, "it to play again");

    // The light map is turned dark with the style
    var area = all (radar, typeof (Gtk.DrawingArea))[0];
    var gtk = Gtk.Settings.get_default ();
    wait_for (() => pixel (area) > 200, "the light map");
    gtk.gtk_interface_color_scheme = Gtk.InterfaceColorScheme.DARK;
    wait_for (() => pixel (area) < 90, "the dark map");
    gtk.gtk_interface_color_scheme = Gtk.InterfaceColorScheme.LIGHT;

    requests = "";
    button (radar, "Zoom in").clicked ();
    wait_for (() => "/tile/8/" in requests && "GetMap" in requests, "a closer map");
    requests = "";
    button (radar, "Zoom out").clicked ();
    wait_for (() => "GetMap" in requests, "the wider map again");
    // Kept from before, so not fetched twice
    assert_false ("/tile/7/" in requests);

    var closed = 0;
    var handler = popover.close_requested.connect (() => closed++);
    button (radar, "Open in a window").clicked ();
    wait_for (() => log_of ("radar.log").has_suffix ("\n"), "the radar window");
    assert_true ("Tulsa" in log_of ("radar.log"));
    assert_cmpint (closed, EQ, 1);

    button (popover, "Weather Settings…").clicked ();
    wait_for (() => "settings://time" in log_of ("uri.log"), "the settings");
    assert_cmpint (closed, EQ, 2);
    popover.disconnect (handler);

    button (popover, "Forecast").clicked ();
    indicator.closed ();
}

private static GenericArray<Object> labels_and_cards () {
    var found = new GenericArray<Object> ();
    foreach (var type in new Type[] { typeof (Gtk.Label), typeof (Gtk.Expander), typeof (Gtk.Image) }) {
        var widgets = all (popover, type);
        for (int i = 0; i < widgets.length; i++) {
            found.add (widgets[i]);
        }
    }

    return found;
}

/* A refresh that brings nothing new says nothing, and builds nothing */
private static void nothing_new_changes_nothing () {
    indicator.opened ();
    settle (500);
    var before = labels_and_cards ();
    var changes = 0;
    var handler = popover.service.changed.connect (() => changes++);
    popover.service.refresh ();
    popover.service.refresh ();
    indicator.opened ();
    popover.update ();
    assert_cmpint (changes, EQ, 0);
    var after = labels_and_cards ();
    assert_cmpuint (after.length, EQ, before.length);
    for (int i = 0; i < after.length; i++) {
        assert_true (after[i] == before[i]);
    }

    // What did change is changed where it stands
    var units = new Settings ("org.gnome.GWeather4");
    units.set_string ("temperature-unit", "fahrenheit");
    wait_for (() => "68°|" in text_of (popover), "fahrenheit");
    after = labels_and_cards ();
    assert_cmpuint (after.length, EQ, before.length);
    for (int i = 0; i < after.length; i++) {
        assert_true (after[i] == before[i]);
    }

    units.set_string ("temperature-unit", "centigrade");
    popover.service.disconnect (handler);
}

private static void a_dropped_popover_is_freed () {
    var freed = false;
    var other = new Weather.PopoverWidget (popover.service, popover.notifier);
    other.update ();
    other.weak_ref (() => freed = true);
    other = null;
    assert_true (freed);
}

private static void a_dropped_radar_is_freed () {
    var freed = false;
    var radar = new Weather.RadarView (true);
    radar.weak_ref (() => freed = true);
    radar = null;
    assert_true (freed);
}

private static void textures_in (Gsk.RenderNode node, GenericArray<Gdk.Texture> into) {
    if (node.get_node_type () == Gsk.RenderNodeType.TEXTURE_NODE) {
        into.add (((Gsk.TextureNode) node).get_texture ());
    } else if (node.get_node_type () == Gsk.RenderNodeType.CONTAINER_NODE) {
        var container = (Gsk.ContainerNode) node;
        for (uint i = 0; i < container.get_n_children (); i++) {
            textures_in (container.get_child (i), into);
        }
    } else if (node.get_node_type () == Gsk.RenderNodeType.TRANSFORM_NODE) {
        textures_in (((Gsk.TransformNode) node).get_child (), into);
    } else if (node.get_node_type () == Gsk.RenderNodeType.OPACITY_NODE) {
        textures_in (((Gsk.OpacityNode) node).get_child (), into);
    } else if (node.get_node_type () == Gsk.RenderNodeType.CLIP_NODE) {
        textures_in (((Gsk.ClipNode) node).get_child (), into);
    } else if (node.get_node_type () == Gsk.RenderNodeType.ROUNDED_CLIP_NODE) {
        textures_in (((Gsk.RoundedClipNode) node).get_child (), into);
    }
}

private static GenericArray<Gdk.Texture> drawn (Gtk.Widget widget) {
    var paintable = new Gtk.WidgetPaintable (widget);
    var snapshot = new Gtk.Snapshot ();
    paintable.snapshot (snapshot, widget.get_width (), widget.get_height ());
    var found = new GenericArray<Gdk.Texture> ();
    var node = snapshot.free_to_node ();
    if (node != null) {
        textures_in (node, found);
    }

    return found;
}

private static Weather.RadarView show_radar (double latitude, double longitude) {
    var radar = new Weather.RadarView (true);
    unowned var other = radar_window;
    other.child = radar;
    radar.set_position (latitude, longitude);
    other.present ();
    return radar;
}

/* Pictures are turned into textures once, not on every frame, and the clock's settings are opened once */
private static void the_radar_uploads_once () {
    var made = Weather.RadarView.clock_settings_made;
    var radar = show_radar (36.15, -95.99);
    wait_for (() => text_of (radar).contains (":"), "the pictures");
    var area = all (radar, typeof (Gtk.DrawingArea))[0];
    settle ();
    var first = drawn (area);
    assert_cmpuint (first.length, CompareOperator.GT, 1);
    var label = text_of (radar);
    wait_for (() => text_of (radar) != label, "another frame");
    wait_for (() => text_of (radar) == label, "the same frame again");
    settle ();
    var again = drawn (area);
    assert_cmpuint (again.length, EQ, first.length);
    for (int i = 0; i < again.length; i++) {
        assert_true (again[i] == first[i]);
    }

    assert_cmpuint (Weather.RadarView.clock_settings_made - made, CompareOperator.LE, 1);
}

private static void the_map_is_darkened_off_the_main_loop () {
    var before = Weather.RadarView.darkened_on_main;
    var gtk = Gtk.Settings.get_default ();
    gtk.gtk_interface_color_scheme = Gtk.InterfaceColorScheme.DARK;
    var radar = show_radar (36.15, -95.99);
    var area = all (radar, typeof (Gtk.DrawingArea))[0];
    wait_for (() => text_of (radar).contains (":"), "the pictures");
    // Long enough for the map to be drawn, not only the card behind it
    settle (600);
    wait_for (() => pixel (area) < 90, "the dark map");
    gtk.gtk_interface_color_scheme = Gtk.InterfaceColorScheme.LIGHT;
    assert_cmpuint (Weather.RadarView.darkened_on_main, EQ, before);
}

/* A kept tile on a slow disk does not hold up the panel */
private static void a_slow_tile_does_not_stall () {
    var radar = show_radar (33.45, -112.07);
    wait_for (() => text_of (radar).contains (":"), "the pictures");
    var folder = home + "/cache/com.oculusdesktop.weather/tiles";
    // The tile of the place itself, at the zoom the radar starts at
    var path = folder + "/7-24-51.jpg";
    assert_true (FileUtils.test (path, FileTest.EXISTS));
    radar_window.child = null;
    FileUtils.unlink (path);
    assert_cmpint (Posix.mkfifo (path, 0600), EQ, 0);

    var writer = new Thread<bool> ("tile", () => {
        Thread.usleep (300000);
        var data = picture (256, 256, 0xffffffffu);
        var stream = FileStream.open (path, "w");
        stream.write (data);
        return true;
    });
    var stall = new Test.Stall ();
    var slow = show_radar (33.45, -112.07);
    var ms = stall.finish (600);
    writer.join ();
    assert_true (ms < Test.Stall.LIMIT_MS);
    wait_for (() => text_of (slow).contains (":"), "the pictures again");
    FileUtils.unlink (path);
}

private static void the_radar_loads_right_after_boot () {
    var now = 30 * TimeSpan.SECOND;
    assert_true (Weather.RadarView.is_due (now, 0, 0));
    // What was loaded or failed just now still waits
    assert_false (Weather.RadarView.is_due (now, now - TimeSpan.SECOND, 0));
    assert_false (Weather.RadarView.is_due (now, 0, now - TimeSpan.SECOND));
    now = TimeSpan.HOUR;
    assert_true (Weather.RadarView.is_due (now, now - 6 * TimeSpan.MINUTE, 0));
    assert_false (Weather.RadarView.is_due (now, now - 4 * TimeSpan.MINUTE, 0));
    assert_true (Weather.RadarView.is_due (now, 0, now - 2 * TimeSpan.MINUTE));
}

private static void a_failed_radar_says_so () {
    var radar = new Weather.RadarView (true);
    unowned var other = radar_window;
    other.child = radar;
    failing = true;
    // A part of the country with a radar of its own, where no map is kept yet
    radar.set_position (61.2, -149.9);
    other.present ();
    wait_for (() => "Radar is not available|" in text_of (radar), "the failure");
    failing = false;

    requests = "";
    radar.set_position (21.3, -157.8);
    wait_for (() => "GetMap /hawaii/" in requests, "Hawaii");
    requests = "";
    radar.set_position (18.4, -66.1);
    wait_for (() => "GetMap /carib/" in requests, "the Caribbean");
    requests = "";
    radar.set_position (13.5, 144.8);
    wait_for (() => "GetMap /guam/" in requests, "Guam");

    // A window of another size gets pictures of that size, once it has settled
    settle ();
    requests = "";
    other.set_default_size (800, 640);
    wait_for (() => "GetMap" in requests, "pictures of the new size");
    assert_true ("x" in requests);
    assert_false (" 476x" in requests);
}

private static void waking_up_checks_for_warnings () {
    desktop.sleeping (true);
    settle ();
    requests = "";
    warned = false;
    desktop.forget ();
    desktop.sleeping (false);
    wait_for (() => "/alerts/active" in requests, "a new check");
    // The warning is over: its notification is taken down
    wait_for (() => "CloseNotification;" in desktop.asked (), "the notification to close");
    wait_for (() => panel.tooltip_text == "Testville, OK · Mostly Cloudy" || panel.tooltip_text.has_suffix (" · Mostly Cloudy"),
              "the warning to leave the panel");

    // Nothing is fetched while the session is idle, and becoming active checks again
    desktop.presence (3);
    settle ();
    requests = "";
    desktop.sleeping (false);
    settle (500);
    assert_false ("/alerts/active" in requests);
    desktop.presence (0);
    wait_for (() => "/alerts/active" in requests, "a check on return");
}

private static void abroad_the_radar_is_a_web_page () {
    // Idle, so that no forecast is asked of the service used outside the United States
    desktop.presence (3);
    settle ();
    requests = "";
    choose (48.85, 2.35);
    settle ();
    assert_false (indicator.visible);
    popover.update ();
    button (popover, "Open Radar").clicked ();
    wait_for (() => "rainviewer.com/map.html?loc=48." in log_of ("uri.log"), "the web radar");
    assert_cmpstr (requests, EQ, "");
}

private static void turned_off_it_asks_nothing () {
    var settings = new Settings ("com.oculusdesktop.panel.weather");
    requests = "";
    settings.set_boolean ("enabled", false);
    settle ();
    assert_false (indicator.visible);
    desktop.presence (0);
    settle (500);
    assert_cmpstr (requests, EQ, "");
}

private static int run_radar (string[] arguments, out string errors) {
    string[] argv = { Environment.get_variable ("RADAR_APP") };
    foreach (unowned var argument in arguments) {
        argv += argument;
    }

    int status;
    try {
        Process.spawn_sync (null, argv, null, 0, null, null, out errors, out status);
    } catch (SpawnError e) {
        error ("%s", e.message);
    }

    return status;
}

private static void the_radar_window_takes_a_position () {
    string errors;
    assert_cmpint (run_radar ({ "north", "west" }, out errors), NE, 0);
    assert_true ("Usage:" in errors);
    assert_cmpint (run_radar ({ "95", "0" }, out errors), NE, 0);

    requests = "";
    Subprocess child;
    try {
        child = new Subprocess (SubprocessFlags.NONE, Environment.get_variable ("RADAR_APP"), "40.0", "-105.0", "Here");
    } catch (Error e) {
        error ("%s", e.message);
    }

    wait_for (() => "GetMap /conus/" in requests, "the window's radar");
    var actions = DBusActionGroup.get (
        application.get_dbus_connection (), "com.oculusdesktop.weather.radar", "/com/oculusdesktop/weather/radar"
    );
    actions.list_actions ();
    settle ();
    actions.activate_action ("quit", null);
    var done = false;
    child.wait_async.begin (null, (obj, res) => done = true);
    wait_for (() => done, "the window to close");
    assert_true (child.get_successful ());
}

private static void write_file (string path, string text) {
    try {
        FileUtils.set_contents (path, text);
    } catch (FileError e) {
        error ("%s", e.message);
    }
}

public static int main (string[] args) {
    try {
        home = DirUtils.make_tmp ("weather-ui-XXXXXX");
    } catch (Error e) {
        error ("%s", e.message);
    }

    // Before anything asks GLib for a user folder
    Environment.set_variable ("HOME", home, true);
    Environment.set_variable ("XDG_DATA_HOME", home + "/data", true);
    Environment.set_variable ("XDG_CONFIG_HOME", home + "/config", true);
    Environment.set_variable ("XDG_CACHE_HOME", home + "/cache", true);
    Environment.set_variable ("TZ", "UTC", true);
    Environment.set_variable ("LC_ALL", "C.UTF-8", true);
    Environment.set_variable ("GIO_USE_NETWORK_MONITOR", "base", true);
    Environment.set_variable ("GTK_A11Y", "none", true);
    foreach (unowned var name in new string[] { "http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY" }) {
        Environment.unset_variable (name);
    }

    // Web and settings addresses, and the radar window, are opened by scripts which note what they were given
    DirUtils.create_with_parents (home + "/data/applications", 0700);
    DirUtils.create_with_parents (home + "/bin", 0700);
    write_file (home + "/bin/open-uri", "#!/bin/sh\necho \"$*\" >> '%s/uri.log'\n".printf (home));
    write_file (home + "/bin/com.oculusdesktop.weather.radar",
           "#!/bin/sh\necho \"$*\" >> '%s/radar.log'\n".printf (home));
    FileUtils.chmod (home + "/bin/open-uri", 0700);
    FileUtils.chmod (home + "/bin/com.oculusdesktop.weather.radar", 0700);
    write_file (home + "/data/applications/test-uri.desktop",
           "[Desktop Entry]\nType=Application\nName=Test\nExec=%s/bin/open-uri %%u\n".printf (home)
           + "MimeType=x-scheme-handler/settings;x-scheme-handler/https;\n");
    DirUtils.create_with_parents (home + "/config", 0700);
    write_file (home + "/config/mimeapps.list",
           "[Default Applications]\nx-scheme-handler/settings=test-uri.desktop\n"
           + "x-scheme-handler/https=test-uri.desktop\n");
    Environment.set_variable ("PATH", home + "/bin:" + Environment.get_variable ("PATH"), true);

    if (Environment.find_program_in_path ("dbus-daemon") == null) {
        return 77;
    }

    // Starting the bus unsets DISPLAY, which GTK still needs to reach Xvfb
    var display = Environment.get_variable ("DISPLAY");
    bus = new TestDBus (TestDBusFlags.NONE);
    bus.up ();
    if (display != null) {
        Environment.set_variable ("DISPLAY", display, true);
    }

    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", bus.get_bus_address (), true);
    if (!Gtk.init_check ()) {
        return 77;
    }

    requests = "";
    server = (Soup.Server) Object.new (typeof (Soup.Server));
    server.add_handler (null, serve);
    try {
        server.listen_local (0, Soup.ServerListenOptions.IPV4_ONLY);
    } catch (Error e) {
        error ("%s", e.message);
    }

    base_url = "http://127.0.0.1:%d".printf (server.get_uris ().data.get_port ());
    Environment.set_variable ("OCULUS_WEATHER_NWS_URL", base_url, true);
    Environment.set_variable ("OCULUS_WEATHER_RADAR_URL", base_url, true);
    Environment.set_variable ("OCULUS_WEATHER_MAP_URL", base_url, true);

    GLib.Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);

    try {
        desktop = new FakeDesktop ();
        application = new Gtk.Application ("com.oculusdesktop.weather.Test", ApplicationFlags.NON_UNIQUE);
        application.register ();
    } catch (Error e) {
        error ("%s", e.message);
    }

    GLib.Application.set_default (application);
    var toggle = new SimpleAction ("toggle-indicator", VariantType.STRING);
    toggle.activate.connect ((parameter) => toggled = parameter.get_string ());
    application.add_action (toggle);
    Granite.init ();

    var module = Module.open (null, ModuleFlags.LAZY);
    assert_null (get_indicator (module, Wingpanel.ServerType.GREETER));
    indicator = (Weather.Indicator) get_indicator (module, Wingpanel.ServerType.SESSION);
    panel = indicator.get_display_widget ();
    popover = (Weather.PopoverWidget) indicator.get_widget ();
    var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
    box.append (panel);
    box.append (popover);
    window = new Gtk.ApplicationWindow (application) {
        child = box
    };
    window.present ();
    settle (500);

    GLib.Test.add_func ("/weather-ui/service/failing", a_failing_service_shows_nothing);
    GLib.Test.add_func ("/weather-ui/service/report", the_panel_shows_the_weather_and_warnings);
    var popovers = new TestSuite ("popover-with-report");
    popovers.add (new TestCase ("report", report_up, (fixture) => the_popover_lays_out_the_report (), report_down));
    popovers.add (new TestCase (
        "notification", report_up, (fixture) => a_notification_opens_its_alert (), report_down
    ));
    popovers.add (new TestCase ("radar", report_up, (fixture) => the_radar_plays_over_the_map (), report_down));
    popovers.add (new TestCase ("unchanged", report_up, (fixture) => nothing_new_changes_nothing (), report_down));
    popovers.add (new TestCase ("freed", report_up, (fixture) => a_dropped_popover_is_freed (), report_down));
    TestSuite.get_root ().add_suite ((owned) popovers);
    GLib.Test.add_func ("/weather-ui/radar/just-booted", the_radar_loads_right_after_boot);
    var radars = new TestSuite ("radar-alone");
    radars.add (new TestCase ("failing", radar_up, (fixture) => a_failed_radar_says_so (), radar_down));
    radars.add (new TestCase ("textures", radar_up, (fixture) => the_radar_uploads_once (), radar_down));
    radars.add (new TestCase ("darken", radar_up, (fixture) => the_map_is_darkened_off_the_main_loop (), radar_down));
    radars.add (new TestCase ("slow-tile", radar_up, (fixture) => a_slow_tile_does_not_stall (), radar_down));
    radars.add (new TestCase ("freed", radar_up, (fixture) => a_dropped_radar_is_freed (), radar_down));
    TestSuite.get_root ().add_suite ((owned) radars);
    GLib.Test.add_func ("/weather-ui/radar/window", the_radar_window_takes_a_position);
    var session = new TestSuite ("session");
    session.add (new TestCase ("resume", report_up, (fixture) => waking_up_checks_for_warnings (), report_down));
    session.add (new TestCase ("abroad", report_up, (fixture) => abroad_the_radar_is_a_web_page (), report_down));
    session.add (new TestCase ("off", report_up, (fixture) => turned_off_it_asks_nothing (), report_down));
    TestSuite.get_root ().add_suite ((owned) session);
    var result = GLib.Test.run ();

    server.disconnect ();
    return result;
}
