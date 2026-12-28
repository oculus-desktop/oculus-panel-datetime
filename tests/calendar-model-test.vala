// The calendar model against a stand-in for Evolution Data Server

private delegate bool Condition ();

private static void wait_for (Condition condition, string what) {
    var deadline = get_monotonic_time () + 5 * TimeSpan.SECOND;
    while (!condition ()) {
        if (get_monotonic_time () > deadline) {
            error ("Timed out waiting for %s", what);
        }

        MainContext.default ().iteration (false);
    }
}

private static void settle (uint milliseconds = 100) {
    var end = get_monotonic_time () + milliseconds * TimeSpan.MILLISECOND;
    while (get_monotonic_time () < end) {
        MainContext.default ().iteration (false);
        Thread.usleep (500);
    }
}

private class FakeQuery : Object, DateTime.Widgets.CalendarQuery {
    public uint block_ms = 0;
    public int starts = 0;
    public int stops = 0;

    public void start () throws Error {
        Thread.usleep (block_ms * 1000);
        AtomicInt.inc (ref starts);
    }

    public void stop () {
        Thread.usleep (block_ms * 1000);
        AtomicInt.inc (ref stops);
    }
}

private class FakeClient : Object, DateTime.Widgets.CalendarClient {
    public uint expand_ms = 0;
    public uint start_ms = 0;
    public int queries = 0;
    // Only weakly held here: the model is what keeps a query alive
    public unowned FakeQuery? last = null;
    public FakeQuery? held = null;
    public bool hold = true;

    public async DateTime.Widgets.CalendarQuery query (string sexp) throws Error {
        queries++;
        var query = new FakeQuery () { block_ms = start_ms };
        last = query;
        held = hold ? query : null;
        return query;
    }

    public void expand (ICal.Component object, time_t first, time_t end, GenericArray<ECal.Component> into) {
        Thread.usleep (expand_ms * 1000);
        into.add (new ECal.Component.from_icalcomponent (object.clone ()));
    }
}

private class FakeStore : Object, DateTime.Widgets.CalendarStore {
    public GenericArray<E.Source> sources = new GenericArray<E.Source> ();
    public FakeClient client = new FakeClient ();
    public int connects = 0;
    private GenericArray<Waiting> waiting = new GenericArray<Waiting> ();

    private class Waiting {
        public SourceFunc resume;
    }

    public async void open () throws Error {
    }

    public GenericArray<E.Source> list (string extension) {
        return sources;
    }

    public async DateTime.Widgets.CalendarClient connect_source (
        E.Source source, ECal.ClientSourceType type, Cancellable cancellable
    ) throws Error {
        connects++;
        var call = new Waiting ();
        call.resume = connect_source.callback;
        waiting.add (call);
        yield;
        cancellable.set_error_if_cancelled ();
        return client;
    }

    public void answer () {
        while (waiting.length > 0) {
            var call = waiting[0];
            waiting.remove_index (0);
            call.resume ();
        }
    }
}

private static E.Source calendar () {
    try {
        var source = new E.Source (null, null);
        source.get_extension (E.SOURCE_EXTENSION_CALENDAR);
        return source;
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private static void choose (E.Source source, bool selected) {
    ((E.SourceCalendar) source.get_extension (E.SOURCE_EXTENSION_CALENDAR)).selected = selected;
}

private static DateTime.Widgets.CalendarModel model_of (FakeStore store) {
    var model = new DateTime.Widgets.CalendarModel (ECal.ClientSourceType.EVENTS, store);
    settle (20);
    return model;
}

/* One calendar, connected and queried */
private static DateTime.Widgets.CalendarModel loaded (FakeStore store, out E.Source source) {
    source = calendar ();
    store.sources.add (source);
    var model = model_of (store);
    store.answer ();
    wait_for (() => store.client.last != null && AtomicInt.get (ref store.client.last.starts) == 1, "the query");
    return model;
}

private static GenericArray<ICal.Component> objects (string uid) {
    var stamp = new GLib.DateTime.now_utc ().format ("%Y%m%dT120000Z");
    var list = new GenericArray<ICal.Component> ();
    list.add (new ICal.Component.from_string (
        "BEGIN:VEVENT\r\nUID:%s\r\nSUMMARY:%s\r\nDTSTART:%s\r\nDTEND:%s\r\nEND:VEVENT\r\n".printf (uid, uid, stamp, stamp)
    ));
    return list;
}

private static uint count (DateTime.Widgets.CalendarModel model, E.Source source) {
    var components = model.source_components.get (source);
    return components == null ? 0 : components.size;
}

private static void removed_while_connecting () {
    var store = new FakeStore ();
    var source = calendar ();
    store.sources.add (source);
    var model = model_of (store);
    store.source_removed (source);
    store.answer ();
    settle ();
    assert_cmpint (store.client.queries, CompareOperator.EQ, 0);
    assert_null (model.source_components.get (source));
}

private static void deselected_while_connecting () {
    var store = new FakeStore ();
    var source = calendar ();
    store.sources.add (source);
    var model = model_of (store);
    choose (source, false);
    store.source_changed (source);
    store.answer ();
    settle ();
    assert_cmpint (store.client.queries, CompareOperator.EQ, 0);
    assert_null (model.source_components.get (source));
}

private static void disabled_and_enabled_again () {
    var store = new FakeStore ();
    E.Source source;
    var model = loaded (store, out source);
    store.client.last.objects_added (objects ("a"));
    wait_for (() => count (model, source) == 1, "the event");

    var removed = 0;
    model.components_removed.connect (() => removed++);
    choose (source, false);
    store.source_changed (source);
    assert_cmpint (removed, CompareOperator.EQ, 1);
    assert_null (model.source_components.get (source));

    choose (source, true);
    store.source_changed (source);
    store.answer ();
    wait_for (() => store.client.queries == 2, "the calendar back");
}

private static void added_twice_connects_once () {
    var store = new FakeStore ();
    var model = model_of (store);
    var source = calendar ();
    store.source_added (source);
    store.source_added (source);
    store.answer ();
    settle ();
    store.source_added (source);
    store.answer ();
    settle ();
    assert_cmpint (store.connects, CompareOperator.EQ, 1);
    assert_cmpint (store.client.queries, CompareOperator.EQ, 1);
    assert_nonnull (model);
}

private static void one_query_per_range () {
    var store = new FakeStore ();
    E.Source source;
    var model = loaded (store, out source);
    model.month_start = Util.get_start_of_month ();
    model.change_month (0);
    settle ();
    assert_cmpint (store.client.queries, CompareOperator.EQ, 1);
    model.change_month (1);
    settle ();
    assert_cmpint (store.client.queries, CompareOperator.EQ, 2);
}

private static void expanding_does_not_stall () {
    var store = new FakeStore ();
    E.Source source;
    var model = loaded (store, out source);
    store.client.expand_ms = 300;
    var stall = new Test.Stall ();
    store.client.last.objects_added (objects ("slow"));
    var ms = stall.finish (500);
    assert_true (ms < Test.Stall.LIMIT_MS);
    wait_for (() => count (model, source) == 1, "the event");
}

private static void changes_keep_their_order () {
    var store = new FakeStore ();
    E.Source source;
    var model = loaded (store, out source);
    store.client.expand_ms = 100;
    var loaded_after = -1;
    model.source_loaded.connect (() => loaded_after = (int) count (model, source));
    store.client.last.objects_added (objects ("a"));
    var ids = new GenericArray<ECal.ComponentId> ();
    ids.add (new ECal.ComponentId ("a", null));
    store.client.last.objects_removed (ids);
    store.client.last.objects_added (objects ("b"));
    store.client.last.complete ();
    wait_for (() => loaded_after != -1, "the load to finish");
    assert_cmpint (loaded_after, CompareOperator.EQ, 1);
}

private static void removed_while_expanding () {
    var store = new FakeStore ();
    E.Source source;
    var model = loaded (store, out source);
    store.client.expand_ms = 100;
    var added = 0;
    model.components_added.connect (() => added++);
    store.client.last.objects_added (objects ("late"));
    store.source_removed (source);
    settle (300);
    assert_cmpint (added, CompareOperator.EQ, 0);
    assert_null (model.source_components.get (source));
}

private static void starting_and_stopping_do_not_stall () {
    var store = new FakeStore ();
    store.client.start_ms = 300;
    var source = calendar ();
    store.sources.add (source);
    var model = model_of (store);
    var stall = new Test.Stall ();
    store.answer ();
    var ms = stall.finish (500);
    assert_true (ms < Test.Stall.LIMIT_MS);

    wait_for (() => AtomicInt.get (ref store.client.last.starts) == 1, "the start");
    unowned var first = store.client.last;
    var old = store.client.held;
    stall = new Test.Stall ();
    model.change_month (1);
    ms = stall.finish (500);
    assert_true (ms < Test.Stall.LIMIT_MS);
    wait_for (() => AtomicInt.get (ref first.stops) == 1, "the old query to stop");
}

private static void old_queries_are_freed () {
    var store = new FakeStore ();
    store.client.hold = false;
    E.Source source;
    var model = loaded (store, out source);
    var freed = false;
    store.client.last.weak_ref (() => freed = true);
    model.change_month (1);
    wait_for (() => freed, "the old query to be freed");
}

public static int main (string[] args) {
    GLib.Test.init (ref args);
    GLib.Test.add_func ("/calendar-model/removed-while-connecting", removed_while_connecting);
    GLib.Test.add_func ("/calendar-model/deselected-while-connecting", deselected_while_connecting);
    GLib.Test.add_func ("/calendar-model/disabled-and-enabled", disabled_and_enabled_again);
    GLib.Test.add_func ("/calendar-model/added-twice", added_twice_connects_once);
    GLib.Test.add_func ("/calendar-model/one-query-per-range", one_query_per_range);
    GLib.Test.add_func ("/calendar-model/expanding-stall", expanding_does_not_stall);
    GLib.Test.add_func ("/calendar-model/order", changes_keep_their_order);
    GLib.Test.add_func ("/calendar-model/removed-while-expanding", removed_while_expanding);
    GLib.Test.add_func ("/calendar-model/start-stop-stall", starting_and_stopping_do_not_stall);
    GLib.Test.add_func ("/calendar-model/released", old_queries_are_freed);
    return GLib.Test.run ();
}
