/*
 * Copyright (c) 2011-2019 elementary, Inc. (https://elementary.io)
 *
 * This program is free software; you can redistribute it and/or
 * modify it under the terms of the GNU General Public
 * License as published by the Free Software Foundation; either
 * version 3 of the License, or (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * General Public License for more details.
 *
 *  You should have received a copy of the GNU General Public License
 *  along with this program.  If not, see <http://www.gnu.org/licenses/>.
 */

namespace DateTime.Widgets {
    private delegate void Work ();

    /* Runs on a thread of its own, and returns to the main loop when done */
    private async void in_thread (owned Work work) {
        SourceFunc resume = in_thread.callback;
        new Thread<bool> ("calendar", () => {
            work ();
            Idle.add ((owned) resume, Priority.DEFAULT);
            return true;
        });
        yield;
    }

    private enum Change {
        ADDED,
        MODIFIED,
        REMOVED,
        COMPLETE
    }

    private class Job {
        public Change change;
        public GenericArray<ICal.Component> objects;
        public GenericArray<ECal.ComponentId> ids;
    }

    /* One calendar's query for one range. What it reports is taken in order, one thing at a time */
    private class Load : Object {
        public E.Source source;
        public CalendarClient client;
        public Gee.TreeMultiMap<string, ECal.Component> components;
        public CalendarQuery? query = null;
        public bool cancelled = false;
        public Queue<Job> jobs = new Queue<Job> ();
        public bool busy = false;

        public signal void reported ();

        public void listen (CalendarQuery query) {
            this.query = query;
            query.objects_added.connect (on_added);
            query.objects_modified.connect (on_modified);
            query.objects_removed.connect (on_removed);
            query.complete.connect (on_complete);
        }

        private void on_added (GenericArray<ICal.Component> objects) {
            push (new Job () { change = Change.ADDED, objects = objects });
        }

        private void on_modified (GenericArray<ICal.Component> objects) {
            push (new Job () { change = Change.MODIFIED, objects = objects });
        }

        private void on_removed (GenericArray<ECal.ComponentId> ids) {
            push (new Job () { change = Change.REMOVED, ids = ids });
        }

        private void on_complete () {
            push (new Job () { change = Change.COMPLETE });
        }

        private void push (owned Job job) {
            jobs.push_tail ((owned) job);
            reported ();
        }

        public void cancel () {
            cancelled = true;
            jobs.clear ();
            if (query != null) {
                stop.begin (query);
                query = null;
            }
        }

        private static async void stop (CalendarQuery query) {
            yield in_thread (() => query.stop ());
        }
    }

    public class CalendarModel : Object {
        /* The data_range is the range of dates for which this model is storing
         * data.
         *
         * There is no way to set the ranges publicly. They can only be modified by
         * changing one of the following properties: month_start, num_weeks, and
         * week_starts_on.
         */
        public Util.DateRange data_range { get; private set; }

        /* The first day of the month */
        public GLib.DateTime month_start { get; set; }

        /* The number of weeks to show in this model */
        public int num_weeks { get; private set; default = 6; }

        /* The start of week, ie. Monday=1 or Sunday=7 */
        public GLib.DateWeekday week_starts_on { get; set; }

        public HashTable<E.Source, Gee.TreeMultiMap<string, ECal.Component>> source_components { get; private set; }

        /* Notifies when events are added, updated, or removed */
        public signal void components_added (E.Source source, Gee.Collection<ECal.Component> components);
        public signal void components_updated (E.Source source, Gee.Collection<ECal.Component> components);
        public signal void components_removed (E.Source source, Gee.Collection<ECal.Component> components);
        /* A source's view has handed over all there is in the range: whatever else was shown is gone */
        public signal void source_loaded (E.Source source);

        private HashTable<string, CalendarClient> source_client;
        private HashTable<string, E.Source> sources;
        private HashTable<string, Load> loads;
        // The sources being connected to, each with what cancels the attempt
        private HashTable<string, Cancellable> connecting = new HashTable<string, Cancellable> (str_hash, str_equal);
        public ECal.ClientSourceType source_type { get; construct; }
        public CalendarStore store { get; construct; }

        private static HashTable<ECal.ClientSourceType, CalendarModel> calendar_model;

        public static CalendarModel get_default (ECal.ClientSourceType source_type) {
            lock (calendar_model) {
                if (calendar_model == null) {
                    calendar_model = new HashTable<ECal.ClientSourceType, CalendarModel> (direct_hash, direct_equal);
                }

                if (!calendar_model.contains (source_type)) {
                    calendar_model.@set (source_type, new CalendarModel (source_type));
                }
            }

            return calendar_model.@get (source_type);
        }

        public CalendarModel (ECal.ClientSourceType source_type, CalendarStore? store = null) {
            Object (source_type: source_type, store: store ?? new EdsStore ());
        }

        construct {
            source_client = new HashTable<string, CalendarClient> (str_hash, str_equal);
            sources = new HashTable<string, E.Source> (str_hash, str_equal);
            source_components = new HashTable<E.Source, Gee.TreeMultiMap<string, ECal.Component> > (Util.source_hash_func, Util.source_equal_func);
            loads = new HashTable<string, Load> (str_hash, str_equal);

            int week_start = Posix.NLTime.FIRST_WEEKDAY.to_string ().data[0];
            if (week_start >= 1 && week_start <= 7) {
                week_starts_on = (GLib.DateWeekday) (week_start - 1);
            }

            month_start = Util.get_start_of_month ();
            compute_ranges ();
            notify["month-start"].connect (on_parameter_changed);
            open.begin ();
        }

        private async void open () {
            try {
                yield store.open ();
                store.source_removed.connect (remove_source);
                store.source_added.connect (on_source_added);
                store.source_changed.connect (on_source_changed);

                var extension = source_type == ECal.ClientSourceType.TASKS
                    ? E.SOURCE_EXTENSION_TASK_LIST : E.SOURCE_EXTENSION_CALENDAR;
                foreach (var source in store.list (extension)) {
                    add_source_async.begin (source);
                }
            } catch (GLib.Error error) {
                critical (error.message);
            }
        }

        private void on_source_added (E.Source source) {
            add_source_async.begin (source);
        }

        // Ticked or unticked, enabled or disabled
        private void on_source_changed (E.Source source) {
            if (is_wanted (source)) {
                add_source_async.begin (source);
            } else {
                remove_source (source);
            }
        }

        private bool is_wanted (E.Source source) {
            var extension = source_type == ECal.ClientSourceType.TASKS
                ? E.SOURCE_EXTENSION_TASK_LIST : E.SOURCE_EXTENSION_CALENDAR;
            return source.has_extension (extension) && source.enabled
                && ((E.SourceSelectable) source.get_extension (extension)).selected;
        }

        private void load_all_sources () {
            foreach (var id in source_client.get_keys ()) {
                load_source (sources[id]);
            }
        }

        private void remove_source (E.Source source) {
            unowned string uid = source.get_uid ();
            var attempt = connecting.get (uid);
            if (attempt != null) {
                attempt.cancel ();
                connecting.remove (uid);
            }

            if (!source_client.contains (uid)) {
                return;
            }

            debug ("Removing source '%s'", source.dup_display_name ());
            stop_load (uid);
            source_client.remove (uid);
            sources.remove (uid);

            // Not there yet when the source goes before its first load
            var loaded = source_components.get (source);
            if (loaded != null) {
                components_removed (source, loaded.get_values ().read_only_view);
                source_components.remove (source);
            }
        }

        private void stop_load (string uid) {
            var load = loads.get (uid);
            if (load != null) {
                load.cancel ();
                loads.remove (uid);
            }
        }

        public void change_month (int relative) {
            month_start = month_start.add_months (relative);
        }

        public void change_year (int relative) {
            month_start = month_start.add_years (relative);
        }

        /* --- Helper Methods ---// */

        private void compute_ranges () {
            int weeks;
            data_range = range_of (month_start, out weeks);
            num_weeks = weeks;
        }

        /* The days a grid of one month covers, without changing what the model is showing */
        public Util.DateRange range_of (GLib.DateTime month_start, out int weeks) {
            var month_end = month_start.add_full (0, 1, -1);

            int dow = month_start.get_day_of_week ();
            int wso = (int)week_starts_on;
            int offset = 0;

            if (wso < dow) {
                offset = dow - wso;
            } else if (wso > dow) {
                offset = 7 + dow - wso;
            }

            var data_range_first = month_start.add_days (-offset);

            dow = month_end.get_day_of_week ();
            wso = (int)(week_starts_on + 6);

            /* WSO must be between 1 and 7 */
            if (wso > 7) {
                wso = wso - 7;
            }

            offset = 0;

            if (wso < dow) {
                offset = 7 + wso - dow;
            } else if (wso > dow) {
                offset = wso - dow;
            }

            var data_range_last = month_end.add_days (offset);

            var range = new Util.DateRange (data_range_first, data_range_last);
            weeks = range.to_list ().size / 7;

            debug (@"Date ranges: ($data_range_first <= $month_start < $month_end <= $data_range_last)");
            return range;
        }

        /* The grid's last day is included: the range ends where the day after it begins */
        private time_t range_end () {
            return (time_t) data_range.last_dt.add_days (1).to_unix ();
        }

        private void load_source (E.Source source) {
            // The query of the range asked for before is of no more use
            stop_load (source.get_uid ());

            /* create empty source-component map */
            var components = new Gee.TreeMultiMap<string, ECal.Component> (
                (GLib.CompareDataFunc<ECal.Component>?) GLib.strcmp,
                (GLib.CompareDataFunc<ECal.Component>?) Util.calcomponent_compare_func
            );
            source_components.set (source, components);
            /* query client view */
            var iso_first = ECal.isodate_from_time_t ((time_t)data_range.first_dt.to_unix ());
            var iso_last = ECal.isodate_from_time_t (range_end ());

            var query = @"(occur-in-time-range? (make-time \"$iso_first\") (make-time \"$iso_last\"))";
            if (source_type == ECal.ClientSourceType.TASKS) {
                query = @"AND (NOT is-completed?) (due-in-time-range? (make-time \"$iso_first\") (make-time \"$iso_last\"))";
            }

            var load = new Load () {
                source = source,
                client = source_client.get (source.get_uid ()),
                components = components
            };
            load.reported.connect (on_reported);
            loads.set (source.dup_uid (), load);
            run.begin (load, query);
        }

        private async void run (Load load, string sexp) {
            CalendarQuery query;
            try {
                debug ("Getting client-view for source '%s'", load.source.dup_display_name ());
                query = yield load.client.query (sexp);
            } catch (Error e) {
                critical ("Error loading client-view from source '%s': %s", load.source.dup_display_name (), e.message);
                return;
            }

            // A later load, or the source's removal, may have overtaken this one: replies come in any order
            if (load.cancelled) {
                return;
            }

            load.listen (query);
            string? failure = null;
            yield in_thread (() => {
                try {
                    query.start ();
                } catch (Error e) {
                    failure = e.message;
                }
            });

            if (failure != null) {
                critical (failure);
            }
        }

        private void on_reported (Load load) {
            if (!load.busy) {
                take.begin (load);
            }
        }

        private async void take (Load load) {
            load.busy = true;
            while (!load.cancelled && !load.jobs.is_empty ()) {
                var job = load.jobs.pop_head ();
                switch (job.change) {
                    case Change.ADDED:
                        var instances = yield expand (load, job.objects);
                        if (!load.cancelled) {
                            apply_added (load, job.objects, instances);
                        }
                        break;
                    case Change.MODIFIED:
                        var instances = yield expand (load, job.objects);
                        if (!load.cancelled) {
                            apply_modified (load, job.objects, instances);
                        }
                        break;
                    case Change.REMOVED:
                        apply_removed (load, job.ids);
                        break;
                    case Change.COMPLETE:
                        source_loaded (load.source);
                        break;
                }
            }

            load.busy = false;
        }

        private async GenericArray<GenericArray<ECal.Component>> expand (Load load, GenericArray<ICal.Component> objects) {
            var client = load.client;
            var first = (time_t) data_range.first_dt.to_unix ();
            var end = range_end ();
            var instances = new GenericArray<GenericArray<ECal.Component>> ();
            yield in_thread (() => {
                foreach (unowned var object in objects.data) {
                    var found = new GenericArray<ECal.Component> ();
                    client.expand (object, first, end, found);
                    instances.add (found);
                }
            });

            return instances;
        }

        private async void add_source_async (E.Source source) {
            var uid = source.dup_uid ();
            if (!is_wanted (source) || source_client.contains (uid) || connecting.contains (uid)) {
                return;
            }

            debug ("Adding source '%s'", source.dup_display_name ());
            var attempt = new Cancellable ();
            connecting.insert (uid, attempt);
            try {
                // A calendar on a slow or unreachable server must not hold up the panel
                var client = yield store.connect_source (source, source_type, attempt);
                // Unless the source was removed or unticked while connecting
                if (connecting.get (uid) == attempt) {
                    connecting.remove (uid);
                    source_client.insert (uid, client);
                    sources.insert (uid, source);
                    load_source (source);
                }
            } catch (Error e) {
                if (connecting.get (uid) == attempt) {
                    connecting.remove (uid);
                    critical (e.message);
                }
            }
        }

        private void debug_component (E.Source source, ECal.Component component) {
            unowned ICal.Component comp = component.get_icalcomponent ();
            debug (@"Component ['$(comp.get_summary())', $(source.dup_display_name()), $(comp.get_uid()))]");
        }

        /* --- Signal Handlers ---// */
        private void on_parameter_changed () {
            var shown = data_range;
            compute_ranges ();
            // The same days need no new queries
            if (!data_range.equals (shown)) {
                load_all_sources ();
            }
        }

        private void apply_added (
            Load load, GenericArray<ICal.Component> objects, GenericArray<GenericArray<ECal.Component>> instances
        ) {
            debug (@"Received $(objects.length) added component(s) for source '%s'", load.source.dup_display_name ());
            var added_components = new Gee.ArrayList<ECal.Component> ((Gee.EqualDataFunc<ECal.Component>?) Util.calcomponent_equal_func);
            for (int i = 0; i < objects.length; i++) {
                unowned string uid = objects[i].get_uid ();
                foreach (var component in instances[i].data) {
                    debug_component (load.source, component);
                    load.components.set (uid, component);
                    added_components.add (component);
                }
            }

            components_added (load.source, added_components.read_only_view);
        }

        private void apply_modified (
            Load load, GenericArray<ICal.Component> objects, GenericArray<GenericArray<ECal.Component>> instances
        ) {
            debug (@"Received $(objects.length) modified component(s) for source '%s'", load.source.dup_display_name ());
            var updated_components = new Gee.ArrayList<ECal.Component> ((Gee.EqualDataFunc<ECal.Component>?) Util.calcomponent_equal_func);

            // The stored instances are copies: take what the object is now
            for (int i = 0; i < objects.length; i++) {
                unowned string uid = objects[i].get_uid ();
                var id = new ECal.Component.from_icalcomponent (objects[i].clone ()).get_id ();
                components_removed (load.source, remove_instances (load.source, uid, id.get_rid ()));

                var changed = new GenericArray<ICal.Component> ();
                changed.add (objects[i]);
                var changed_instances = new GenericArray<GenericArray<ECal.Component>> ();
                changed_instances.add (instances[i]);
                apply_added (load, changed, changed_instances);
                updated_components.add_all (load.components.get (uid));
            }

            components_updated (load.source, updated_components.read_only_view);
        }

        /* Forgets one instance of an object, or all of them when rid is null */
        private Gee.Collection<ECal.Component> remove_instances (E.Source source, string uid, string? rid) {
            var components = source_components.get (source);
            var removed = new Gee.ArrayList<ECal.Component> ((Gee.EqualDataFunc<ECal.Component>?) Util.calcomponent_equal_func);

            foreach (var component in components.get (uid)) {
                if (rid == null || component.get_id ().get_rid () == rid) {
                    debug_component (source, component);
                    removed.add (component);
                }
            }

            foreach (var component in removed) {
                components.remove (uid, component);
            }

            return removed;
        }

        private void apply_removed (Load load, GenericArray<ECal.ComponentId> cids) {
            var source = load.source;
            debug (@"Received $(cids.length) removed component(s) for source '%s'", source.dup_display_name ());
            var removed_components = new Gee.ArrayList<ECal.Component> ((Gee.EqualDataFunc<ECal.Component>?) Util.calcomponent_equal_func);

            foreach (unowned var cid in cids.data) {
                removed_components.add_all (remove_instances (source, cid.get_uid (), cid.get_rid ()));
            }

            components_removed (source, removed_components.read_only_view);
        }
    }
}
