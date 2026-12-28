/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// What the calendar model needs of Evolution Data Server, small enough to stand in for in the tests

/* One query of one calendar. Signals arrive on the main loop; start and stop block, so they are not for it */
public interface DateTime.Widgets.CalendarQuery : Object {
    public signal void objects_added (GenericArray<ICal.Component> objects);
    public signal void objects_modified (GenericArray<ICal.Component> objects);
    public signal void objects_removed (GenericArray<ECal.ComponentId> ids);
    public signal void complete ();

    public abstract void start () throws Error;
    public abstract void stop ();
}

public interface DateTime.Widgets.CalendarClient : Object {
    public abstract async CalendarQuery query (string sexp) throws Error;

    /* The instances of an object between two times. Blocks: it may ask the server about time zones */
    public abstract void expand (ICal.Component object, time_t first, time_t end, GenericArray<ECal.Component> into);
}

public interface DateTime.Widgets.CalendarStore : Object {
    public signal void source_added (E.Source source);
    public signal void source_changed (E.Source source);
    public signal void source_removed (E.Source source);

    public abstract async void open () throws Error;
    public abstract GenericArray<E.Source> list (string extension);
    public abstract async CalendarClient connect_source (
        E.Source source, ECal.ClientSourceType type, Cancellable cancellable
    ) throws Error;
}

private class DateTime.Widgets.EdsQuery : Object, CalendarQuery {
    private ECal.ClientView view;
    private Mutex mutex = Mutex ();
    private bool started = false;
    private bool stopped = false;

    public EdsQuery (ECal.ClientView view) {
        this.view = view;
        // Methods, not closures: a closure would hold this object for as long as its own view lives
        view.objects_added.connect (on_added);
        view.objects_modified.connect (on_modified);
        view.objects_removed.connect (on_removed);
        view.complete.connect (on_complete);
    }

#if E_CAL_2_0
    private void on_added (SList<ICal.Component> objects) {
#else
    private void on_added (SList<weak ICal.Component> objects) {
#endif
        objects_added (copy (objects));
    }

#if E_CAL_2_0
    private void on_modified (SList<ICal.Component> objects) {
#else
    private void on_modified (SList<weak ICal.Component> objects) {
#endif
        objects_modified (copy (objects));
    }

#if E_CAL_2_0
    private void on_removed (SList<ECal.ComponentId?> cids) {
#else
    private void on_removed (SList<weak ECal.ComponentId?> cids) {
#endif
        var ids = new GenericArray<ECal.ComponentId> ();
        foreach (unowned var cid in cids) {
            if (cid != null) {
                ids.add (cid.copy ());
            }
        }

        objects_removed (ids);
    }

    // Its error is left out: null on success, which the binding would refuse
    private void on_complete () {
        complete ();
    }

    private static GenericArray<ICal.Component> copy (SList<ICal.Component> objects) {
        var copies = new GenericArray<ICal.Component> ();
        foreach (unowned var object in objects) {
            copies.add (object.clone ());
        }

        return copies;
    }

    public void start () throws Error {
        mutex.lock ();
        try {
            if (!stopped) {
                view.start ();
                started = true;
            }
        } finally {
            mutex.unlock ();
        }
    }

    public void stop () {
        mutex.lock ();
        stopped = true;
        if (started) {
            started = false;
            try {
                view.stop ();
            } catch (Error e) {
                warning (e.message);
            }
        }

        mutex.unlock ();
    }
}

private class DateTime.Widgets.EdsClient : Object, CalendarClient {
    private ECal.Client client;

    public EdsClient (ECal.Client client) {
        this.client = client;
    }

    public async CalendarQuery query (string sexp) throws Error {
        ECal.ClientView view;
        yield client.get_view (sexp, null, out view);
        return new EdsQuery (view);
    }

    public void expand (ICal.Component object, time_t first, time_t end, GenericArray<ECal.Component> into) {
#if E_CAL_2_0
        client.generate_instances_for_object_sync (object, first, end, null, (instance, start, stop) => {
            into.add (new ECal.Component.from_icalcomponent (instance));
            return true;
        });
#else
        client.generate_instances_for_object_sync (object, first, end, (component, start, stop) => {
            into.add (component);
            return true;
        });
#endif
    }
}

public class DateTime.Widgets.EdsStore : Object, CalendarStore {
    private E.SourceRegistry? registry = null;

    public async void open () throws Error {
        registry = yield new E.SourceRegistry (null);
        registry.source_added.connect (on_added);
        registry.source_changed.connect (on_changed);
        registry.source_removed.connect (on_removed);
    }

    private void on_added (E.Source source) {
        source_added (source);
    }

    private void on_changed (E.Source source) {
        source_changed (source);
    }

    private void on_removed (E.Source source) {
        source_removed (source);
    }

    public GenericArray<E.Source> list (string extension) {
        var sources = new GenericArray<E.Source> ();
        foreach (var source in registry.list_sources (extension)) {
            sources.add (source);
        }

        return sources;
    }

    public async CalendarClient connect_source (
        E.Source source, ECal.ClientSourceType type, Cancellable cancellable
    ) throws Error {
        return new EdsClient ((ECal.Client) yield ECal.Client.connect (source, type, -1, cancellable));
    }
}
