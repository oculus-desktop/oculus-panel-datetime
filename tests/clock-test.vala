// The clock, calendar and event list against a private calendar store: Evolution Data Server is started on a bus of
// the test's own, with all its folders under a temporary directory.

// Never stopped: that waits half a minute for the panel's connections. Its watcher ends it with the test.
private static TestDBus bus;
private static string home;
private static DateTime.Indicator indicator;
private static Gtk.Widget panel;
private static Gtk.Widget popover;
private static Gtk.Window window;
private static FakeSystem services;
private static E.SourceRegistry registry;
private static ECal.Client events;
private static ECal.Client tasks;
private static GLib.DateTime today;

private delegate bool Condition ();

private static void wait_for (Condition condition, string what) {
    var deadline = get_monotonic_time () + 20 * TimeSpan.SECOND;
    while (!condition ()) {
        if (get_monotonic_time () > deadline) {
            error ("Timed out waiting for %s", what);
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

// The accounts, login and time services, on a thread of their own
private class FakeSystem : Object {
    private DBusConnection connection;
    private string format = "24h";
    private Mutex mutex = Mutex ();
    // How long each answer takes, in milliseconds
    public int delay = 0;

    public FakeSystem () throws Error {
        connection = new DBusConnection.for_address_sync (
            Environment.get_variable ("DBUS_SYSTEM_BUS_ADDRESS"),
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION
        );
        connection.add_filter (filter);
        own ("org.freedesktop.Accounts");
        own ("org.freedesktop.login1");
    }

    public void own (string name) throws Error {
        connection.call_sync (
            "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
            new Variant ("(su)", name, 0), null, DBusCallFlags.NONE, -1
        );
    }

    public void release (string name) throws Error {
        connection.call_sync (
            "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "ReleaseName",
            new Variant ("(s)", name), null, DBusCallFlags.NONE, -1
        );
    }

    public void time_format (string value) throws Error {
        mutex.lock ();
        format = value;
        mutex.unlock ();
        var changed = new VariantBuilder (new VariantType ("a{sv}"));
        changed.add ("{sv}", "TimeFormat", new Variant.string (value));
        connection.emit_signal (
            null, "/org/freedesktop/Accounts/User", "org.freedesktop.DBus.Properties", "PropertiesChanged",
            new Variant.tuple ({
                new Variant.string ("io.elementary.pantheon.AccountsService"), changed.end (), new Variant.strv ({})
            })
        );
    }

    public void resume () throws Error {
        connection.emit_signal (
            null, "/org/freedesktop/login1", "org.freedesktop.login1.Manager", "PrepareForSleep",
            new Variant ("(b)", false)
        );
    }

    private DBusMessage? filter (DBusConnection bus, owned DBusMessage message, bool incoming) {
        if (!incoming || message.get_message_type () != DBusMessageType.METHOD_CALL) {
            return message;
        }

        unowned var member = message.get_member ();
        Thread.usleep (AtomicInt.get (ref delay) * 1000);
        var reply = new DBusMessage.method_reply (message);
        mutex.lock ();
        var value = new Variant.string (format);
        mutex.unlock ();
        if (member.has_prefix ("FindUser")) {
            reply.set_body (new Variant ("(o)", "/org/freedesktop/Accounts/User"));
        } else if (member == "Get") {
            // Granite asks the same object about the style too
            var property = message.get_body ().get_child_value (1).get_string ();
            reply.set_body (new Variant ("(v)", property == "TimeFormat" ? value : new Variant.int32 (0)));
        } else if (member == "GetAll") {
            var values = new VariantBuilder (new VariantType ("a{sv}"));
            values.add ("{sv}", "TimeFormat", value);
            values.add ("{sv}", "PrefersColorScheme", new Variant.int32 (0));
            values.add ("{sv}", "PrefersAccentColor", new Variant.int32 (0));
            reply.set_body (new Variant.tuple ({ values.end () }));
        }

        try {
            bus.send_message (reply, DBusSendMessageFlags.NONE, null);
        } catch (Error e) {
            error ("%s", e.message);
        }

        return null;
    }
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

private static void click (Gtk.Widget widget, int presses) {
    var controllers = widget.observe_controllers ();
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        var gesture = controllers.get_item (i) as Gtk.GestureClick;
        if (gesture != null) {
            gesture.pressed (presses, 1, 1);
        }
    }
}

private static void press (Gtk.Widget widget, uint keyval) {
    var controllers = widget.observe_controllers ();
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        var keys = controllers.get_item (i) as Gtk.EventControllerKey;
        if (keys != null) {
            bool handled;
            Signal.emit_by_name (keys, "key-pressed", keyval, 0u, (Gdk.ModifierType) 0, out handled);
        }
    }
}

private static void write_file (string path, string text) {
    try {
        DirUtils.create_with_parents (Path.get_dirname (path), 0700);
        FileUtils.set_contents (path, text);
    } catch (FileError e) {
        error ("%s", e.message);
    }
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

// The dialog that says a program could not be started, which is closed again
private static bool dialog_says (string title) {
    var windows = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < windows.get_n_items (); i++) {
        var dialog = windows.get_item (i) as Granite.MessageDialog;
        if (dialog != null && dialog.primary_text == title) {
            dialog.response (Gtk.ResponseType.CANCEL);
            return true;
        }
    }

    return false;
}

private static string stamp (GLib.DateTime day, int hour) {
    return "%sT%02d0000Z".printf (day.format ("%Y%m%d"), hour);
}

private static string create (ECal.Client client, string ical) {
    try {
        string uid;
        client.create_object_sync (new ICal.Component.from_string (ical), ECal.OperationFlags.NONE, out uid);
        return uid;
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private static string event (string title, GLib.DateTime day, int from, int to) {
    return "BEGIN:VEVENT\r\nSUMMARY:%s\r\nDTSTART:%s\r\nDTEND:%s\r\nEND:VEVENT\r\n".printf (
        title, stamp (day, from), stamp (day, to)
    );
}

private static DateTime.Widgets.GridDay day_cell (GLib.DateTime date) {
    // The carousel holds a grid for each month around the one shown: take the one of the date's month
    var grids = all (popover, typeof (DateTime.Widgets.Grid));
    for (int g = 0; g < grids.length; g++) {
        var grid = (DateTime.Widgets.Grid) grids[g];
        if (grid.grid_range.first_dt.add_days (10).get_month () != date.get_month ()) {
            continue;
        }

        var days = all (grid, typeof (DateTime.Widgets.GridDay));
        for (int i = 0; i < days.length; i++) {
            var day = (DateTime.Widgets.GridDay) days[i];
            if (day.date.format ("%F") == date.format ("%F")) {
                return day;
            }
        }
    }

    error ("%s is not shown", date.format ("%F"));
}

private static uint dots (GLib.DateTime date) {
    return all (day_cell (date), typeof (Gtk.Image)).length;
}

private static Gtk.ListBox list () {
    return (Gtk.ListBox) all (popover, typeof (Gtk.ListBox))[0];
}

private static GenericArray<Gtk.Widget> rows () {
    return all (list (), typeof (DateTime.ComponentRow));
}

private static string agenda () {
    var text = "";
    for (int i = 0; list ().get_row_at_index (i) != null; i++) {
        var row = list ().get_row_at_index (i);
        if (row.get_header () != null) {
            text += "[" + ((Granite.HeaderLabel) row.get_header ()).label + "]";
        }

        var labels = all (row.child, typeof (Gtk.Label));
        text += ((Gtk.Label) labels[0]).label;
        if (labels.length > 1) {
            text += " " + ((Gtk.Label) labels[1]).label;
        }

        text += ";";
    }

    return text;
}

private static DateTime.ComponentRow row_called (string title) {
    var found = rows ();
    for (int i = 0; i < found.length; i++) {
        if (title + "|" in text_of (found[i])) {
            return (DateTime.ComponentRow) found[i];
        }
    }

    error ("No row for %s in %s", title, agenda ());
}

private static void choose_day (GLib.DateTime date) {
    day_cell (date).grab_focus_force ();
    settle ();
}

/* What a case adds to the calendar store, taken out again after it */
private static string[] added_events;

private static string add_event (string ical) {
    var uid = create (events, ical);
    added_events += uid;
    return uid;
}

/* Each calendar case starts with the popover open on today and what the store held before the panel started, and the
 * panel's settings as they come */
private static bool calendar_is_up = false;
/* Opening the popover loads the month anew, so it stays open from case to case until one closes it */
private static bool popover_open = false;

private static void calendar_up (void* fixture) {
    added_events = {};
    foreach (unowned var key in DateTime.Indicator.settings.settings_schema.list_keys ()) {
        DateTime.Indicator.settings.reset (key);
    }

    FileUtils.unlink (home + "/calendar.log");
    FileUtils.unlink (home + "/uri.log");
    if (!popover_open) {
        indicator.opened ();
        popover_open = true;
    }

    wait_for (() => dots (today) == 3, "the dots");
    choose_day (today);
    wait_for (() => rows ().length == 4, "today's list: %s".printf (agenda ()));
    calendar_is_up = true;
}

private static void calendar_down (void* fixture) {
    // GLib also calls this for a case that a filtered run leaves out, which was never set up
    if (!calendar_is_up) {
        return;
    }

    calendar_is_up = false;
    foreach (unowned var uid in added_events) {
        try {
            events.remove_object_sync (uid, null, ECal.ObjModType.ALL, ECal.OperationFlags.NONE);
        } catch (Error e) {
            // The case removed it itself
        }
    }
}

private static void the_panel_shows_the_time () throws Error {
    var settings = DateTime.Indicator.settings;
    settings.set_string ("clock-format", "ISO8601");
    var labels = all (panel, typeof (Gtk.Label));
    var date = (Gtk.Label) labels[0];
    var time = (Gtk.Label) labels[1];
    wait_for (() => date.label == new GLib.DateTime.now_local ().format ("%F"), "the date");
    assert_true ("tnum" in time.label);

    // The account's choice of clock is followed, also when it changes
    var manager = DateTime.Services.TimeManager.get_default ();
    wait_for (() => !manager.is_12h, "24 hours");
    assert_false ("M</span>" in time.label);
    services.time_format ("12h");
    wait_for (() => "M</span>" in time.label, "12 hours");
    services.time_format ("24h");
    wait_for (() => !("M</span>" in time.label), "24 hours again");

    var minutes = 0;
    var handler = manager.minute_changed.connect (() => minutes++);
    services.resume ();
    wait_for (() => minutes > 0, "the time after waking up");

    // With seconds shown, it ticks faster than once a minute
    minutes = 0;
    settings.set_boolean ("clock-show-seconds", true);
    wait_for (() => minutes > 1, "the seconds");
    assert_true (manager.format ("%S") in time.label);
    settings.set_boolean ("clock-show-seconds", false);

    // And while the time is being set
    minutes = 0;
    services.own ("org.freedesktop.timedate1");
    wait_for (() => minutes > 1, "quick updates");
    services.release ("org.freedesktop.timedate1");
    settle (700);
    minutes = 0;
    settle (1200);
    assert_cmpint (minutes, CompareOperator.LE, 1);
    manager.disconnect (handler);

    var revealer = (Gtk.Revealer) all (panel, typeof (Gtk.Revealer))[0];
    settings.set_boolean ("clock-show-date", false);
    assert_false (revealer.reveal_child);
    settings.set_boolean ("clock-show-date", true);
    assert_true (revealer.reveal_child);
}

private static void the_calendar_shows_what_is_stored () {
    // Written to the store before the panel started
    wait_for (() => dots (today) == 3, "the dots");
    choose_day (today);
    wait_for (() => rows ().length == 4, "the list, which has %s".printf (agenda ()));
    var text = agenda ();
    assert_true (text.has_prefix ("[All Day]Holiday;[During the Day]"));
    assert_true ("Dentist <small>14:00 – 15:00</small>;" in text);
    assert_true ("Call the bank <small>Due by 17:00</small>;" in text);
    assert_true ("Stand-up <small>09:00 – 10:00</small>;" in text);
    assert_false ("Old chore" in text);

    assert_cmpstr (((Gtk.Image) all (row_called ("Dentist"), typeof (Gtk.Image))[0]).icon_name, CompareOperator.EQ,
                   "office-calendar-symbolic");
    assert_cmpstr (((Gtk.Image) all (row_called ("Call the bank"), typeof (Gtk.Image))[0]).icon_name,
                   CompareOperator.EQ, "office-task-symbolic");
}

private static void changes_in_the_store_appear () throws Error {
    var uid = add_event (event ("Lunch", today, 12, 13));
    wait_for (() => "Lunch <small>12:00 – 13:00</small>;" in agenda (), "a new event");

    var changed = new ICal.Component.from_string (event ("Long lunch", today, 12, 14));
    changed.set_uid (uid);
    events.modify_object_sync (changed, ECal.ObjModType.ALL, ECal.OperationFlags.NONE);
    wait_for (() => "Long lunch <small>12:00 – 14:00</small>;" in agenda (), "the changed event: " + agenda ());
    assert_cmpuint (rows ().length, CompareOperator.EQ, 5);

    events.remove_object_sync (uid, null, ECal.ObjModType.ALL, ECal.OperationFlags.NONE);
    wait_for (() => !("lunch" in agenda ().down ()), "the event to go: " + agenda ());
    assert_cmpuint (rows ().length, CompareOperator.EQ, 4);

    // A day with nothing on it says so
    var other = today.get_day_of_month () > 14 ? today.add_days (-7) : today.add_days (7);
    choose_day (other);
    wait_for (() => rows ().length == 0, "an empty day");
    assert_cmpuint (dots (other), CompareOperator.EQ, 0);
    uid = add_event (event ("Visit", other, 8, 9));
    wait_for (() => dots (other) == 1, "its dot");
    events.remove_object_sync (uid, null, ECal.ObjModType.ALL, ECal.OperationFlags.NONE);
    wait_for (() => dots (other) == 0, "the dot to go");
    choose_day (today);
    wait_for (() => rows ().length == 4, "today again");
}

private static void removals_during_a_reload_are_seen () throws Error {
    var other = today.get_day_of_month () > 14 ? today.add_days (-7) : today.add_days (7);
    var uid = add_event (event ("Cancelled", other, 8, 9));
    choose_day (other);
    wait_for (() => dots (other) == 1 && rows ().length == 1, "its dot and row");

    // Gone from the store, and the month asked for again before the panel has heard of it
    events.remove_object_sync (uid, null, ECal.ObjModType.ALL, ECal.OperationFlags.NONE);
    var model = DateTime.Widgets.CalendarModel.get_default (ECal.ClientSourceType.EVENTS);
    model.change_month (1);
    model.change_month (-1);
    wait_for (() => dots (other) == 0, "its dot to go");
    wait_for (() => rows ().length == 0, "its row to go: " + agenda ());
    assert_cmpuint (dots (today), CompareOperator.EQ, 3);
    choose_day (today);
}

private static void a_new_calendar_is_picked_up () throws Error {
    var source = new E.Source (null, null);
    source.display_name = "Club";
    source.parent = "local-stub";
    var calendar = (E.SourceCalendar) source.get_extension (E.SOURCE_EXTENSION_CALENDAR);
    calendar.backend_name = "local";
    calendar.color = "#00ff00";
    calendar.selected = true;
    registry.commit_source_sync (source);
    E.Source? stored = null;
    wait_for (() => (stored = registry.ref_source (source.uid)) != null, "the calendar");
    var client = (ECal.Client) ECal.Client.connect_sync (stored, ECal.ClientSourceType.EVENTS, 10, null);
    create (client, event ("Chess", today, 19, 20));
    wait_for (() => "Chess <small>19:00 – 20:00</small>;" in agenda (), "its event: " + agenda ());
    stored.remove_sync (null);
    wait_for (() => !("Chess" in agenda ()), "its event to go: " + agenda ());
}

private static void rows_and_days_open_the_apps () {
    var closed = 0;
    var handler = indicator.close.connect (() => closed++);
    var row = row_called ("Dentist");
    list ().row_activated (row);
    wait_for (() => log_of ("calendar.log") == "--show-day %s\n".printf (today.format ("%F")), "the calendar app");
    assert_cmpint (closed, CompareOperator.EQ, 1);

    FileUtils.unlink (home + "/calendar.log");
    click (day_cell (today), 2);
    wait_for (() => log_of ("calendar.log") != "", "a double click");
    FileUtils.unlink (home + "/calendar.log");
    press (day_cell (today), Gdk.Key.Return);
    wait_for (() => log_of ("calendar.log") != "", "the Return key");
    assert_cmpint (closed, CompareOperator.EQ, 3);

    FileUtils.unlink (home + "/calendar.log");
    click (panel, 1);
    wait_for (() => log_of ("calendar.log") != "", "a middle click");

    // Without the calendar app, that is said
    FileUtils.rename (home + "/bin/com.oculusdesktop.calendar", home + "/bin/away");
    click (panel, 1);
    wait_for (() => dialog_says ("Unable To Launch Calendar"), "the panel's dialog");
    list ().row_activated (row_called ("Dentist"));
    wait_for (() => dialog_says ("Unable To Launch Calendar"), "the list's dialog");
    FileUtils.rename (home + "/bin/away", home + "/bin/com.oculusdesktop.calendar");

    // Tasks open their own app, or say that it is missing
    closed = 0;
    list ().row_activated (row_called ("Call the bank"));
    wait_for (() => dialog_says ("Unable To launch Tasks"), "the tasks dialog");
    assert_cmpint (closed, CompareOperator.EQ, 1);

    var buttons = all (popover, typeof (Wingpanel.PopoverMenuItem));
    ((Wingpanel.PopoverMenuItem) buttons[0]).clicked ();
    wait_for (() => "settings://time" in log_of ("uri.log"), "the settings");
    indicator.disconnect (handler);
}

private static void months_can_be_turned () {
    var view = (DateTime.Widgets.CalendarView) all (popover, typeof (DateTime.Widgets.CalendarView))[0];
    var buttons = all (view, typeof (Gtk.Button));
    var back = (Gtk.Button) buttons[0];
    var now = (Gtk.Button) buttons[1];
    var next = (Gtk.Button) buttons[2];
    var title = (Gtk.Label) all (view, typeof (Gtk.Label))[0];
    var month = Util.get_start_of_month ();
    assert_cmpstr (title.label, CompareOperator.EQ, month.format ("%OB, %Y"));

    // Past the grids made at the start, in both directions
    for (int i = 1; i <= 3; i++) {
        next.clicked ();
        var expected = month.add_months (i).format ("%OB, %Y");
        wait_for (() => title.label == expected, expected);
        settle ();
    }

    assert_null (view.selected_date);
    wait_for (() => rows ().length == 0, "the list to empty");
    now.clicked ();
    wait_for (() => title.label == month.format ("%OB, %Y"), "this month");
    wait_for (() => rows ().length == 4, "today's list: " + agenda ());
    // The carousel lays out the page it added on arriving before the next press means anything
    settle ();

    for (int i = 1; i <= 3; i++) {
        back.clicked ();
        var expected = month.add_months (-i).format ("%OB, %Y");
        wait_for (() => title.label == expected, expected);
        settle ();
    }

    now.clicked ();
    wait_for (() => title.label == month.format ("%OB, %Y"), "this month again");
    // The list fills only once the month's load is in, which the check after closing must not overtake
    wait_for (() => rows ().length == 4, "today's list again: " + agenda ());
    settle (500);
    assert_true (day_cell (today).has_css_class (Granite.CssClass.ACCENT));

    var weeks = (Gtk.Revealer) all (view, typeof (Gtk.Revealer))[0];
    DateTime.Indicator.settings.set_boolean ("show-weeks", true);
    assert_true (weeks.reveal_child);
    DateTime.Indicator.settings.set_boolean ("show-weeks", false);
    assert_false (weeks.reveal_child);

    // Nothing is listened to once closed
    indicator.closed ();
    var before = agenda ();
    add_event (event ("Unseen", today, 6, 7));
    settle (1000);
    assert_cmpstr (agenda (), CompareOperator.EQ, before);
    indicator.opened ();
    wait_for (() => "Unseen" in agenda () || view.selected_date != null, "a fresh list");
    indicator.closed ();
    popover_open = false;
}

// The cell of a day in the grid of this month, whether or not the day is of this month
private static DateTime.Widgets.GridDay cell_this_month (GLib.DateTime date) {
    var grids = all (popover, typeof (DateTime.Widgets.Grid));
    for (int g = 0; g < grids.length; g++) {
        var grid = (DateTime.Widgets.Grid) grids[g];
        if (grid.grid_range.first_dt.add_days (10).get_month () != today.get_month ()) {
            continue;
        }

        var days = all (grid, typeof (DateTime.Widgets.GridDay));
        for (int i = 0; i < days.length; i++) {
            var day = (DateTime.Widgets.GridDay) days[i];
            if (day.date.format ("%F") == date.format ("%F")) {
                return day;
            }
        }
    }

    error ("%s is not shown", date.format ("%F"));
}

private static uint dots_this_month (GLib.DateTime date) {
    return all (cell_this_month (date), typeof (Gtk.Image)).length;
}

private static void the_grid_marks_every_day_an_event_covers () throws Error {
    var model = DateTime.Widgets.CalendarModel.get_default (ECal.ClientSourceType.EVENTS);
    var last = model.data_range.last_dt;
    var before = dots_this_month (last);
    // A repeating event: its instances are worked out for the days the grid shows
    var uid = add_event ("BEGIN:VEVENT\r\nSUMMARY:Late show\r\nDTSTART:%s\r\nDTEND:%s\r\nRRULE:FREQ=DAILY;COUNT=2\r\nEND:VEVENT\r\n"
        .printf (stamp (last.add_days (-1), 20), stamp (last.add_days (-1), 21)));
    wait_for (() => dots_this_month (last) == before + 1, "the dot on the last day of the grid");
    events.remove_object_sync (uid, null, ECal.ObjModType.ALL, ECal.OperationFlags.NONE);
    wait_for (() => dots_this_month (last) == before, "its dot to go");

    // Two days that are not today, both in the grid
    var first = today.add_days (today.get_day_of_month () > 14 ? -10 : 8);
    var second = first.add_days (1);
    uid = add_event ("BEGIN:VEVENT\r\nSUMMARY:Trip\r\nDTSTART:%s\r\nDTEND:%s\r\nEND:VEVENT\r\n".printf (
        stamp (first, 12), stamp (second, 12)));
    wait_for (() => dots_this_month (first) == 1 && dots_this_month (second) == 1, "a dot on both days");
    assert_cmpuint (dots_this_month (second.add_days (1)), CompareOperator.EQ, 0);
    events.remove_object_sync (uid, null, ECal.ObjModType.ALL, ECal.OperationFlags.NONE);
    wait_for (() => dots_this_month (first) == 0 && dots_this_month (second) == 0, "both dots to go");
    indicator.closed ();
    popover_open = false;
}

/* A new month re-uses the grids on hand and loads once */
private static void a_new_month_loads_once () {
    var model = DateTime.Widgets.CalendarModel.get_default (ECal.ClientSourceType.EVENTS);
    var view = (DateTime.Widgets.CalendarView) all (popover, typeof (DateTime.Widgets.CalendarView))[0];
    var loads = 0;
    var handler = model.notify["month-start"].connect (() => loads++);
    var middle = (DateTime.Widgets.Grid) carousel ().get_nth_page (1);
    var next_month = Util.get_start_of_month ().add_months (1);

    view.refresh (new GLib.DateTime.now_local ().add_months (1));
    assert_cmpint (loads, CompareOperator.EQ, 1);
    assert_true (carousel ().get_nth_page (1) == middle);
    assert_cmpstr (middle.month.format ("%F"), CompareOperator.EQ, next_month.format ("%F"));
    settle (500);
    assert_cmpstr (middle.month.format ("%F"), CompareOperator.EQ, next_month.format ("%F"));
    view.refresh ();
    assert_cmpint (loads, CompareOperator.EQ, 2);
    wait_for (() => dots (today) == 3, "the dots back");
    model.disconnect (handler);
}

/* A slow accounts or login service must not hold up the panel */
private static void the_clock_waits_for_no_service () {
    AtomicInt.set (ref services.delay, 200);
    var stall = new Test.Stall ();
    var manager = new DateTime.Services.TimeManager ();
    var ms = stall.finish (900);
    AtomicInt.set (ref services.delay, 0);
    assert_true (ms < Test.Stall.LIMIT_MS);
    assert_nonnull (manager);
}

private static GenericArray<Gtk.Widget> month_grids () {
    return all (popover, typeof (DateTime.Widgets.Grid));
}

private static Adw.Carousel carousel () {
    return (Adw.Carousel) all (popover, typeof (Adw.Carousel))[0];
}

/* Opening the popover again on the same day keeps what was built */
private static void reopening_rebuilds_nothing () {
    settle (500);
    var before = month_grids ();
    var first = before[0];
    var middle = before[1];
    var model = DateTime.Widgets.CalendarModel.get_default (ECal.ClientSourceType.EVENTS);
    var loads = 0;
    var handler = model.notify["month-start"].connect (() => loads++);
    indicator.closed ();
    indicator.opened ();
    settle (500);
    assert_true (month_grids ()[0] == first);
    assert_true (month_grids ()[1] == middle);
    assert_cmpint (loads, CompareOperator.EQ, 0);
    assert_cmpuint (rows ().length, CompareOperator.EQ, 4);
    model.disconnect (handler);
}

private static void turning_months_keeps_few_pages () {
    var view = (DateTime.Widgets.CalendarView) all (popover, typeof (DateTime.Widgets.CalendarView))[0];
    var buttons = all (view, typeof (Gtk.Button));
    var next = (Gtk.Button) buttons[2];
    var title = (Gtk.Label) all (view, typeof (Gtk.Label))[0];
    var month = Util.get_start_of_month ();
    var freed = false;
    carousel ().get_nth_page (0).weak_ref (() => freed = true);
    for (int i = 1; i <= 8; i++) {
        next.clicked ();
        var expected = month.add_months (i).format ("%OB, %Y");
        wait_for (() => title.label == expected, expected);
        settle (400);
    }

    assert_cmpuint (carousel ().n_pages, CompareOperator.LE, 5);
    wait_for (() => freed, "a dropped page to be freed");
    ((Gtk.Button) buttons[1]).clicked ();
    wait_for (() => title.label == month.format ("%OB, %Y"), "this month");
    wait_for (() => rows ().length == 4, "today's list: " + agenda ());
    settle (500);
}

/* Each component's times are read once, not once for every day shown */
private static void days_are_worked_out_once () {
    var other = today.get_day_of_month () > 14 ? today.add_days (-7) : today.add_days (7);
    Util.spans_computed = 0;
    add_event (event ("Once", other, 8, 9));
    wait_for (() => dots (other) == 1, "its dot");
    settle ();
    // One for each month's grid on hand, and the list's for the day chosen
    assert_cmpuint (Util.spans_computed, CompareOperator.LE, 12);
}

/* A popover nobody sees draws no dots; they are there when it is shown */
private static void a_hidden_grid_waits () {
    var other = today.get_day_of_month () > 14 ? today.add_days (-7) : today.add_days (7);
    var model = DateTime.Widgets.CalendarModel.get_default (ECal.ClientSourceType.EVENTS);
    // What an earlier case left there is gone first
    wait_for (() => dots (other) == 0, "an empty day");
    popover.visible = false;
    var added = 0;
    var handler = model.components_added.connect (() => added++);
    add_event (event ("Later", other, 8, 9));
    wait_for (() => added > 0, "the model to hear of it");
    settle ();
    assert_cmpuint (dots (other), CompareOperator.EQ, 0);
    popover.visible = true;
    wait_for (() => dots (other) == 1, "its dot once shown");
    model.disconnect (handler);
}

private static void the_list_keeps_its_rows () {
    var dentist = row_called ("Dentist");
    add_event (event ("Lunch", today, 12, 13));
    wait_for (() => rows ().length == 5, "the new event: " + agenda ());
    assert_true (row_called ("Dentist") == dentist);
}

/* A row that stays while the all-day ones above it go loses its heading with them */
private static void headings_follow_the_rows () throws Error {
    var other = today.get_day_of_month () > 14 ? today.add_days (-7) : today.add_days (7);
    var whole = add_event ("BEGIN:VEVENT\r\nSUMMARY:Fair\r\nDTSTART;VALUE=DATE:%s\r\nDTEND;VALUE=DATE:%s\r\nEND:VEVENT\r\n"
        .printf (other.format ("%Y%m%d"), other.add_days (1).format ("%Y%m%d")));
    add_event (event ("Talk", other, 8, 9));
    choose_day (other);
    wait_for (() => agenda () == "[All Day]Fair;[During the Day]Talk <small>08:00 – 09:00</small>;",
              "both rows: " + agenda ());
    events.remove_object_sync (whole, null, ECal.ObjModType.ALL, ECal.OperationFlags.NONE);
    wait_for (() => rows ().length == 1, "the whole day to go: " + agenda ());
    settle ();
    assert_cmpstr (agenda (), CompareOperator.EQ, "Talk <small>08:00 – 09:00</small>;");
    choose_day (today);
}

/* The button for today, from a month so far off that today's page was dropped */
private static void today_is_chosen_from_far_away (bool shown) {
    var view = (DateTime.Widgets.CalendarView) all (popover, typeof (DateTime.Widgets.CalendarView))[0];
    var buttons = all (view, typeof (Gtk.Button));
    var next = (Gtk.Button) buttons[2];
    var title = (Gtk.Label) all (view, typeof (Gtk.Label))[0];
    var month = Util.get_start_of_month ();
    for (int i = 1; i <= 6; i++) {
        next.clicked ();
        var expected = month.add_months (i).format ("%OB, %Y");
        wait_for (() => title.label == expected, expected);
        settle (400);
    }

    wait_for (() => rows ().length == 0, "the list to empty");
    GLib.DateTime? heard = null;
    var handler = view.selection_changed.connect ((date) => heard = date);
    view.visible = shown;
    ((Gtk.Button) buttons[1]).clicked ();
    assert_nonnull (heard);
    assert_cmpstr (heard.format ("%F"), CompareOperator.EQ, today.format ("%F"));
    assert_cmpstr (view.selected_date.format ("%F"), CompareOperator.EQ, today.format ("%F"));
    assert_cmpstr (title.label, CompareOperator.EQ, month.format ("%OB, %Y"));
    view.visible = true;
    wait_for (() => rows ().length == 4, "today's list: " + agenda ());
    settle (500);
    var cell = day_cell (today);
    assert_true ((cell.get_state_flags () & Gtk.StateFlags.SELECTED) != 0);
    if (shown) {
        assert_true (cell.get_root ().get_focus () == cell);
    }
    view.disconnect (handler);
}

/* Opened as the panel does it, telling the indicator before the popover is shown: the keyboard starts on today */
private static void today_has_the_focus_on_opening () {
    var box = (Gtk.Box) popover.get_parent ();
    indicator.closed ();
    popover_open = false;
    box.remove (popover);
    var bubble = new Gtk.Popover () {
        child = popover
    };
    bubble.set_parent (panel);

    for (int open = 1; open <= 3; open++) {
        indicator.opened ();
        bubble.popup ();
        settle (700);
        var focus = window.get_focus () as DateTime.Widgets.GridDay;
        assert_nonnull (focus);
        assert_cmpstr (focus.date.format ("%F"), CompareOperator.EQ, today.format ("%F"));
        assert_true ((focus.get_state_flags () & Gtk.StateFlags.SELECTED) != 0);
        // Another day is left focused for the next opening
        if (open == 2) {
            choose_day (today.add_days (today.get_day_of_month () > 14 ? -7 : 7));
        }

        bubble.popdown ();
        indicator.closed ();
        settle ();
    }

    bubble.child = null;
    bubble.unparent ();
    box.append (popover);
}

private static void days_are_counted () {
    var first = new GLib.DateTime.local (2026, 2, 27, 0, 0, 0);
    var range = new Util.DateRange (first, first.add_days (2));
    var seen = "";
    foreach (var date in range) {
        seen += date.format ("%d;");
    }

    assert_cmpstr (seen, CompareOperator.EQ, "27;28;01;");
    assert_cmpint (range.to_list ().size, CompareOperator.EQ, 3);
    assert_true (range.to_list ().contains (first.add_days (1)));
    assert_true (range.equals (new Util.DateRange (first, first.add_days (2))));
    assert_false (range.equals (new Util.DateRange (first, first.add_days (3))));
    var visited = 0;
    assert_false (range.foreach ((date) => ++visited < 2));
    assert_cmpint (visited, CompareOperator.EQ, 2);

    var days = "";
    new Util.DateIterator (range).foreach ((date) => {
        days += date.format ("%d;");
        return true;
    });
    assert_cmpstr (days, CompareOperator.EQ, "27;28;01;");

    assert_cmpstr (Util.strip_time (new GLib.DateTime.local (2026, 3, 4, 17, 45, 9)).format ("%F %T"),
                   CompareOperator.EQ, "2026-03-04 00:00:00");
    assert_cmpstr (Util.get_start_of_month (new GLib.DateTime.local (2026, 3, 4, 17, 45, 9)).format ("%F %T"),
                   CompareOperator.EQ, "2026-03-01 00:00:00");

    assert_true (Util.is_the_all_day (first, first.add_days (1)));
    assert_false (Util.is_the_all_day (first, first.add_hours (2)));
    assert_false (Util.is_the_all_day (first.add_hours (2), first.add_hours (26)));
}

private static void times_keep_their_zone () {
    var floating = Util.ical_to_date_time (new ICal.Time.from_string ("20260304T101500"));
    assert_cmpstr (floating.format ("%F %T"), CompareOperator.EQ, "2026-03-04 10:15:00");
    var date = Util.ical_to_date_time (new ICal.Time.from_string ("20260304"));
    assert_cmpstr (date.format ("%F %T"), CompareOperator.EQ, "2026-03-04 00:00:00");

    var zoned = new ICal.Time.from_string ("20260704T120000");
    zoned.set_timezone (ICal.Timezone.get_builtin_timezone ("Europe/Paris"));
    assert_cmpstr (Util.ical_to_date_time (zoned).to_utc ().format ("%T"), CompareOperator.EQ, "10:00:00");
}

private static ECal.Component component (string ical) {
    return new ECal.Component.from_icalcomponent (new ICal.Component.from_string (ical));
}

private static void events_belong_to_the_days_they_cover () {
    var day = new GLib.DateTime.local (2026, 3, 4, 0, 0, 0);
    var trip = component (
        "BEGIN:VEVENT\r\nUID:trip\r\nDTSTART:20260303T120000Z\r\nDTEND:20260306T120000Z\r\nEND:VEVENT\r\n"
    );
    assert_false (Util.calcomp_is_on_day (trip, day.add_days (-2)));
    for (int i = -1; i <= 2; i++) {
        assert_true (Util.calcomp_is_on_day (trip, day.add_days (i)));
    }

    assert_false (Util.calcomp_is_on_day (trip, day.add_days (3)));

    var task = component ("BEGIN:VTODO\r\nUID:task\r\nDUE:20260304T170000Z\r\nEND:VTODO\r\n");
    assert_cmpint (Util.calcomponent_compare_func (trip, trip), CompareOperator.EQ, 0);
    assert_cmpint (Util.calcomponent_compare_func (task, trip), CompareOperator.LT, 0);
    assert_cmpint (Util.calcomponent_compare_func (null, trip), CompareOperator.GT, 0);
    assert_cmpint (Util.calcomponent_compare_func (trip, null), CompareOperator.LT, 0);
    assert_cmpint (Util.calcomponent_compare_func (null, null), CompareOperator.EQ, 0);
    assert_true (Util.calcomponent_equal_func (trip, trip));
    assert_false (Util.calcomponent_equal_func (trip, task));
}

private static void store_source (string uid, string section, string colour) {
    write_file (
        "%s/config/evolution/sources/%s.source".printf (home, uid),
        "[Data Source]\nDisplayName=%s\nEnabled=true\nParent=local-stub\n\n".printf (uid)
        + "[%s]\nBackendName=local\nColor=%s\nSelected=true\n".printf (section, colour)
    );
}

public static int main (string[] args) {
    try {
        home = DirUtils.make_tmp ("clock-XXXXXX");
    } catch (Error e) {
        error ("%s", e.message);
    }

    // Before anything asks GLib for a user folder, and before the bus starts: what it activates inherits these
    Environment.set_variable ("HOME", home, true);
    Environment.set_variable ("XDG_DATA_HOME", home + "/data", true);
    Environment.set_variable ("XDG_CONFIG_HOME", home + "/config", true);
    Environment.set_variable ("XDG_CACHE_HOME", home + "/cache", true);
    Environment.set_variable ("XDG_RUNTIME_DIR", home + "/run", true);
    DirUtils.create_with_parents (home + "/run", 0700);
    Environment.set_variable ("TZ", "UTC", true);
    Environment.set_variable ("LC_ALL", "C.UTF-8", true);
    Environment.set_variable ("GTK_A11Y", "none", true);

    // The calendar app and web addresses are scripts which note what they were given
    write_file (home + "/bin/com.oculusdesktop.calendar",
                "#!/bin/sh\necho \"$*\" >> '%s/calendar.log'\n".printf (home));
    write_file (home + "/bin/open-uri", "#!/bin/sh\necho \"$*\" >> '%s/uri.log'\n".printf (home));
    FileUtils.chmod (home + "/bin/com.oculusdesktop.calendar", 0700);
    FileUtils.chmod (home + "/bin/open-uri", 0700);
    write_file (home + "/data/applications/test-uri.desktop",
                "[Desktop Entry]\nType=Application\nName=Test\nExec=%s/bin/open-uri %%u\n".printf (home)
                + "MimeType=x-scheme-handler/settings;\n");
    write_file (home + "/config/mimeapps.list",
                "[Default Applications]\nx-scheme-handler/settings=test-uri.desktop\n");
    Environment.set_variable ("PATH", home + "/bin:" + Environment.get_variable ("PATH"), true);

    const string SERVICES = "/usr/share/dbus-1/services/";
    if (Environment.find_program_in_path ("dbus-daemon") == null
        || !FileUtils.test ("/usr/share/dbus-1/services/org.gnome.evolution.dataserver.Calendar8.service", FileTest.EXISTS)) {
        return 77;
    }

    store_source ("test-work", "Calendar", "#ff0000");
    store_source ("test-errands", "Task List", "#0000ff");
    today = Util.strip_time (new GLib.DateTime.now_local ());

    // Starting the bus unsets DISPLAY, which GTK still needs to reach Xvfb
    var display = Environment.get_variable ("DISPLAY");
    bus = new TestDBus (TestDBusFlags.NONE);
    // Only the calendar store is started on demand, not whatever else is installed
    foreach (unowned var name in new string[] { "Sources5", "Calendar8", "AddressBook10" }) {
        var file = "org.gnome.evolution.dataserver.%s.service".printf (name);
        string contents;
        try {
            FileUtils.get_contents (SERVICES + file, out contents);
        } catch (FileError e) {
            error ("%s", e.message);
        }

        write_file (home + "/services/" + file, contents);
    }

    bus.add_service_dir (home + "/services");
    bus.up ();
    if (display != null) {
        Environment.set_variable ("DISPLAY", display, true);
    }

    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", bus.get_bus_address (), true);
    if (!Gtk.init_check ()) {
        return 77;
    }

    GLib.Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);

    try {
        services = new FakeSystem ();
        registry = new E.SourceRegistry.sync (null);
        events = (ECal.Client) ECal.Client.connect_sync (
            registry.ref_source ("test-work"), ECal.ClientSourceType.EVENTS, 10, null
        );
        tasks = (ECal.Client) ECal.Client.connect_sync (
            registry.ref_source ("test-errands"), ECal.ClientSourceType.TASKS, 10, null
        );
    } catch (Error e) {
        error ("%s", e.message);
    }

    create (events, event ("Dentist", today, 14, 15));
    create (events, "BEGIN:VEVENT\r\nSUMMARY:Holiday\r\nDTSTART;VALUE=DATE:%s\r\nDTEND;VALUE=DATE:%s\r\nEND:VEVENT\r\n"
        .printf (today.format ("%Y%m%d"), today.add_days (1).format ("%Y%m%d")));
    create (events, event ("Stand-up", today, 9, 10));
    create (tasks, "BEGIN:VTODO\r\nSUMMARY:Call the bank\r\nDTSTART:%s\r\nDUE:%s\r\nEND:VTODO\r\n".printf (
        stamp (today, 17), stamp (today, 17)));
    create (tasks, "BEGIN:VTODO\r\nSUMMARY:Old chore\r\nDTSTART:%s\r\nDUE:%s\r\nSTATUS:COMPLETED\r\n".printf (
        stamp (today, 8), stamp (today, 8)) + "COMPLETED:%s\r\nEND:VTODO\r\n".printf (stamp (today, 8)));

    Granite.init ();
    var module = Module.open (null, ModuleFlags.LAZY);
    assert_null (get_indicator (module, Wingpanel.ServerType.GREETER));
    indicator = (DateTime.Indicator) get_indicator (module, Wingpanel.ServerType.SESSION);
    panel = indicator.get_display_widget ();
    popover = indicator.get_widget ();
    var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
    box.append (panel);
    box.append (popover);
    window = new Gtk.Window () {
        child = box
    };
    window.present ();
    settle (500);

    GLib.Test.add_func ("/clock/dates/range", days_are_counted);
    GLib.Test.add_func ("/clock/dates/zones", times_keep_their_zone);
    GLib.Test.add_func ("/clock/dates/events", events_belong_to_the_days_they_cover);
    var panel_suite = new TestSuite ("panel");
    panel_suite.add (new TestCase ("time", calendar_up, (fixture) => {
        try {
            the_panel_shows_the_time ();
        } catch (Error e) {
            error ("%s", e.message);
        }
    }, calendar_down));
    panel_suite.add (new TestCase ("services", calendar_up, (fixture) => the_clock_waits_for_no_service (),
                                   calendar_down));
    TestSuite.get_root ().add_suite ((owned) panel_suite);
    var calendar = new TestSuite ("calendar");
    calendar.add (new TestCase ("stored", calendar_up, (fixture) => the_calendar_shows_what_is_stored (), calendar_down));
    calendar.add (new TestCase ("changes", calendar_up, (fixture) => {
        try {
            changes_in_the_store_appear ();
        } catch (Error e) {
            error ("%s", e.message);
        }
    }, calendar_down));
    calendar.add (new TestCase ("reload", calendar_up, (fixture) => {
        try {
            removals_during_a_reload_are_seen ();
        } catch (Error e) {
            error ("%s", e.message);
        }
    }, calendar_down));
    calendar.add (new TestCase ("sources", calendar_up, (fixture) => {
        try {
            a_new_calendar_is_picked_up ();
        } catch (Error e) {
            error ("%s", e.message);
        }
    }, calendar_down));
    calendar.add (new TestCase ("refresh", calendar_up, (fixture) => a_new_month_loads_once (), calendar_down));
    calendar.add (new TestCase ("reopen", calendar_up, (fixture) => reopening_rebuilds_nothing (), calendar_down));
    calendar.add (new TestCase ("list", calendar_up, (fixture) => the_list_keeps_its_rows (), calendar_down));
    calendar.add (new TestCase ("headings", calendar_up, (fixture) => {
        try {
            headings_follow_the_rows ();
        } catch (Error e) {
            error ("%s", e.message);
        }
    }, calendar_down));
    calendar.add (new TestCase ("spans", calendar_up, (fixture) => days_are_worked_out_once (), calendar_down));
    calendar.add (new TestCase ("hidden", calendar_up, (fixture) => a_hidden_grid_waits (), calendar_down));
    calendar.add (new TestCase ("pages", calendar_up, (fixture) => turning_months_keeps_few_pages (), calendar_down));
    calendar.add (new TestCase ("far-today", calendar_up, (fixture) => today_is_chosen_from_far_away (true),
                                calendar_down));
    calendar.add (new TestCase ("far-today-hidden", calendar_up, (fixture) => today_is_chosen_from_far_away (false),
                                calendar_down));
    calendar.add (new TestCase ("focus", calendar_up, (fixture) => today_has_the_focus_on_opening (), calendar_down));
    calendar.add (new TestCase ("apps", calendar_up, (fixture) => rows_and_days_open_the_apps (), calendar_down));
    calendar.add (new TestCase ("months", calendar_up, (fixture) => months_can_be_turned (), calendar_down));
    calendar.add (new TestCase ("grid", calendar_up, (fixture) => {
        try {
            the_grid_marks_every_day_an_event_covers ();
        } catch (Error e) {
            error ("%s", e.message);
        }
    }, calendar_down));
    TestSuite.get_root ().add_suite ((owned) calendar);
    var result = GLib.Test.run ();

    return result;
}
