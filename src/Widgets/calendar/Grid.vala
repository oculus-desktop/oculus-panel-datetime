/*
 * Copyright 2011–2020 elementary, Inc. (https://elementary.io)
 *
 * This program is free software; you can redistribute it and/or
 * modify it under the terms of the GNU General Public
 * License as published by the Free Software Foundation; either
 * version 2 of the License, or (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * General Public License for more details.
 *
 * You should have received a copy of the GNU General Public
 * License along with this program; if not, write to the
 * Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
 * Boston, MA 02110-1301 USA.
 *
 * Authored by: Maxwell Barvian
 *              Corentin Noël <corentin@elementaryos.org>
 */

namespace DateTime.Widgets {
/**
 * Represents the entire date grid as a table.
 */
    public class Grid : Gtk.Grid {
        public Util.DateRange grid_range { get; private set; }
        /* The month this grid is the page of */
        public GLib.DateTime month { get; private set; }

        // Set while the dots lag behind the models, which they do for as long as nobody can see them
        private bool stale = true;
        private uint sync_source = 0;

        /*
         * Event emitted when the day is double clicked or the ENTER key is pressed.
         */
        public signal void on_event_add (GLib.DateTime date);

        public signal void selection_changed (GLib.DateTime new_date);

        private Gee.HashMap<uint, GridDay> data;
        private GridDay selected_gridday;
        private Gtk.Label[] header_labels;
        private Gtk.Revealer[] week_labels;

        private static Widgets.CalendarModel events_model;
        private static Widgets.CalendarModel tasks_model;

        static construct {
            events_model = Widgets.CalendarModel.get_default (ECal.ClientSourceType.EVENTS);
            tasks_model = Widgets.CalendarModel.get_default (ECal.ClientSourceType.TASKS);
        }

        construct {
            header_labels = new Gtk.Label[7];
            for (int c = 0; c < 7; c++) {
                header_labels[c] = new Gtk.Label (null);
                header_labels[c].add_css_class (Granite.STYLE_CLASS_H4_LABEL);

                attach (header_labels[c], c + 2, 0);
            }

            var week_sep = new Gtk.Separator (Gtk.Orientation.VERTICAL) {
                margin_start = 9,
                margin_end = 3
            };

            var week_sep_revealer = new Gtk.Revealer () {
                transition_type = Gtk.RevealerTransitionType.SLIDE_LEFT,
                child = week_sep
            };

            hexpand = true;
            attach (week_sep_revealer, 1, 1, 1, 6);

            DateTime.Indicator.settings.bind ("show-weeks", week_sep_revealer, "reveal-child", GLib.SettingsBindFlags.DEFAULT);

            data = new Gee.HashMap<uint, GridDay> ();

            events_model.components_added.connect (add_component_dots);
            tasks_model.components_added.connect (add_component_dots);

            events_model.components_removed.connect (remove_component_dots);
            tasks_model.components_removed.connect (remove_component_dots);

            events_model.source_loaded.connect (refresh_source_dots);
            tasks_model.source_loaded.connect (refresh_source_dots);

            map.connect (on_map);
        }

        private void on_map () {
            // Not from here: this can be in the middle of the layout of what holds the grid
            if (stale && sync_source == 0) {
                sync_source = Idle.add (sync_dots, Priority.DEFAULT);
            }
        }

        private bool sync_dots () {
            sync_source = 0;
            if (!stale || !get_mapped ()) {
                return Source.REMOVE;
            }

            stale = false;
            foreach (var day in data.values) {
                day.clear_component_dots ();
            }

            foreach (var model in new Widgets.CalendarModel[] { events_model, tasks_model }) {
                model.source_components.@foreach ((source, components) => {
                    add_component_dots (source, components.get_values ());
                });
            }

            return Source.REMOVE;
        }

        // Whether the dots can be left for when the grid is shown
        private bool put_off () {
            if (!get_mapped ()) {
                stale = true;
            }

            return stale;
        }

        /* Every day the component covers gets a dot, as the list of a day has it */
        private void add_component_dots (E.Source source, Gee.Collection<ECal.Component> components) {
            if (put_off ()) {
                return;
            }

            unowned var zone = Util.system_zone ();
            foreach (var component in components) {
                var span = Util.calcomp_span (component, zone);
                foreach (var day in data.values) {
                    if (span.covers (day.first_second, day.next_second)) {
                        day.add_component_dot (source, component.get_icalcomponent ());
                    }
                }
            }
        }

        private void remove_component_dots (E.Source source, Gee.Collection<ECal.Component> components) {
            if (put_off ()) {
                return;
            }

            foreach (var component in components) {
                unowned string uid = component.get_icalcomponent ().get_uid ();
                foreach (var day in data.values) {
                    day.remove_component_dot (uid);
                }
            }

            // Other instances of what went may still be there
            var model = events_model.source_components.contains (source) ? events_model : tasks_model;
            var left = model.source_components.get (source);
            if (left != null) {
                var uids = new Gee.HashSet<string> ();
                foreach (var component in components) {
                    uids.add (component.get_icalcomponent ().get_uid ());
                }

                foreach (var uid in uids) {
                    add_component_dots (source, left.get (uid));
                }
            }
        }

        /* A reload says nothing of what was removed meanwhile: drop the dots of its days that nothing backs */
        private void refresh_source_dots (Widgets.CalendarModel model, E.Source source) {
            if (put_off ()) {
                return;
            }

            unowned var zone = Util.system_zone ();
            var components = model.source_components.get (source).get_values ();
            var on_day = new Gee.HashMap<uint, Gee.HashSet<string>> ();
            foreach (var component in components) {
                var span = Util.calcomp_span (component, zone);
                foreach (var entry in data.entries) {
                    if (span.covers (entry.value.first_second, entry.value.next_second)) {
                        if (!on_day.has_key (entry.key)) {
                            on_day[entry.key] = new Gee.HashSet<string> ();
                        }

                        on_day[entry.key].add (component.get_icalcomponent ().get_uid ());
                    }
                }
            }

            int64 first, next, unused;
            Util.day_bounds (model.data_range.first_dt, out first, out unused);
            Util.day_bounds (model.data_range.last_dt, out unused, out next);
            foreach (var entry in data.entries) {
                var day = entry.value;
                if (day.first_second < first || day.first_second >= next) {
                    continue;
                }

                var uids = on_day.has_key (entry.key) ? on_day[entry.key] : new Gee.HashSet<string> ();
                day.keep_component_dots (source.uid, uids);
                // A day that was full may have room now
                foreach (var component in components) {
                    if (component.get_icalcomponent ().get_uid () in uids) {
                        day.add_component_dot (source, component.get_icalcomponent ());
                    }
                }
            }
        }

        private void on_day_event_add (GLib.DateTime date) {
            on_event_add (date);
        }

        private void on_focus_enter (Gtk.EventControllerFocus controller) {
            on_day_focus_in ((GridDay) controller.widget);
        }

        private void on_day_focus_in (GridDay day) {
            debug ("on_day_focus_in %s", day.date.to_string ());
            if (selected_gridday != null) {
                selected_gridday.set_selected (false);
            }

            var selected_date = day.date;
            selected_gridday = day;
            day.set_selected (true);
            day.set_state_flags (Gtk.StateFlags.FOCUSED, false);
            selection_changed (selected_date);

        }

        public void set_focus_to_today () {
            if (grid_range == null) {
                return;
            }
            Gee.List<GLib.DateTime> dates = grid_range.to_list ();
            for (int i = 0; i < dates.size; i++) {
                var date = dates[i];
                GridDay? day = data[day_hash (date)];
                if (day != null && day.name == "today") {
                    day.grab_focus_force ();
                    // A grid that is not on screen yet cannot take the focus: today is chosen all the same
                    if (selected_gridday != day) {
                        on_day_focus_in (day);
                    }

                    return;
                }
            }
        }

        /**
         * Sets the given range to be displayed in the grid. Note that the number of days
         * must remain the same.
         */
        public void set_range (Util.DateRange new_range, GLib.DateTime month_start) {
            month = month_start;
            stale = true;
            var today = new GLib.DateTime.now_local ();

            Gee.List<GLib.DateTime> old_dates;

            if (grid_range == null) {
                old_dates = new Gee.ArrayList<GLib.DateTime> ();
            } else {
                old_dates = grid_range.to_list ();
            }

            var new_dates = new_range.to_list ();

            var data_new = new Gee.HashMap<uint, GridDay> ();

            /* Assert that a valid number of weeks should be displayed */
            assert (new_dates.size % 7 == 0);

            /* Create new widgets for the new range */

            var date = Util.strip_time (today);
            date = date.add_days (events_model.week_starts_on - date.get_day_of_week ());
            foreach (var label in header_labels) {
                label.label = date.format ("%a");
                date = date.add_days (1);
            }

            int i = 0;
            int col = 0, row = 1;

            for (i = 0; i < new_dates.size; i++) {
                var new_date = new_dates[i];
                GridDay day;

                if (i < old_dates.size) {
                    /* A widget already exists for this date, just change it */

                    var old_date = old_dates[i];
                    day = update_day (data[day_hash (old_date)], new_date, today, month_start);
                } else {
                    /* Still update_day to get the color of etc. right */
                    day = update_day (new GridDay (new_date), new_date, today, month_start);
                    // Methods: closures would tie the grid to its own days, and every grid ever shown would stay
                    day.on_event_add.connect (on_day_event_add);

                    var focus_controller = new Gtk.EventControllerFocus ();
                    focus_controller.enter.connect (on_focus_enter);
                    day.add_controller (focus_controller);

                    attach (day, col + 2, row);
                }

                col = (col + 1) % 7;
                row = (col == 0) ? row + 1 : row;
                data_new.set (day_hash (new_date), day);
            }

            /* Remove the widgets that are no longer used */
            while (i < old_dates.size) {
                /* There are widgets remaining that are no longer used, remove them */
                var old_date = old_dates[i];
                var old_day = data.get (day_hash (old_date));

                remove (old_day);
                i++;
            }

            data.clear ();
            data.set_all (data_new);

            grid_range = new_range;

            // A grid already on screen is not mapped again
            if (get_mapped ()) {
                on_map ();
            }
        }

        /**
         * Updates the given GridDay so that it shows the given date. Changes to its style etc.
         */
        private GridDay update_day (GridDay day, GLib.DateTime new_date, GLib.DateTime today, GLib.DateTime month_start) {
            update_today_style (day, new_date, today);
            if (new_date.get_month () == month_start.get_month ()) {
                day.sensitive_container (true);
            } else {
                day.sensitive_container (false);
            }

            day.date = new_date;
            Util.day_bounds (new_date, out day.first_second, out day.next_second);

            return day;
        }

        public void update_weeks (GLib.DateTime date, int nr_of_weeks) {
            if (week_labels != null) {
                foreach (unowned Gtk.Widget widget in week_labels) {
                    remove (widget);
                }
            }

            var next = date;
            // Find the beginning of the week which is apparently always a monday
            int days_to_add = (8 - next.get_day_of_week ()) % 7;
            next = next.add_days (days_to_add);

            week_labels = new Gtk.Revealer[nr_of_weeks];
            for (int c = 0; c < nr_of_weeks; c++) {
                var week_label = new Gtk.Label (next.get_week_of_year ().to_string ()) {
                    margin_bottom = 6,
                    width_chars = 2
                };
                week_label.add_css_class (Granite.STYLE_CLASS_H4_LABEL);

                week_labels[c] = new Gtk.Revealer () {
                    transition_type = Gtk.RevealerTransitionType.SLIDE_LEFT,
                    child = week_label
                };

                DateTime.Indicator.settings.bind ("show-weeks", week_labels[c], "reveal-child", GLib.SettingsBindFlags.DEFAULT);

                attach (week_labels[c], 0, c + 1);

                next = next.add_weeks (1);
            }
        }

        /* Leaves no day chosen, as a grid just made has it */
        public void clear_selection () {
            if (selected_gridday != null) {
                selected_gridday.set_selected (false);
                selected_gridday = null;
            }
        }

        public void update_today (GLib.DateTime today) {
            if (grid_range == null) return;
            Gee.List<GLib.DateTime> dates = grid_range.to_list ();

            int i = 0;
            for (i = 0; i < dates.size; i++) {
                var date = dates[i];
                GridDay? day = data[day_hash (date)];
                if (day == null) return;
                update_today_style (day, date, today);
            }
        }

        private void update_today_style (GridDay day, GLib.DateTime date, GLib.DateTime today) {
            if (date.get_day_of_year () == today.get_day_of_year () && date.get_year () == today.get_year ()) {
                day.name = "today";
                day.add_css_class (Granite.CssClass.ACCENT);
                day.receives_default = true;
            } else if (day.name == "today") {
                day.name = "";
                day.remove_css_class (Granite.CssClass.ACCENT);
                day.receives_default = false;
            }
        }

        private uint day_hash (GLib.DateTime date) {
            return date.get_year () * 10000 + date.get_month () * 100 + date.get_day_of_month ();
        }

    }
}
