/*
 * Copyright 2011-2019 elementary, Inc. (https://elementary.io)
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
 * Authored by: Corentin Noël <corentin@elementaryos.org>
 */

namespace Util {

    public GLib.DateTime get_start_of_month (owned GLib.DateTime? date = null) {
        if (date == null) {
            date = new GLib.DateTime.now_local ();
        }

        return new GLib.DateTime.local (date.get_year (), date.get_month (), 1, 0, 0, 0);
    }

    public GLib.DateTime strip_time (GLib.DateTime datetime) {
        return datetime.add_full (0, 0, 0, -datetime.get_hour (), -datetime.get_minute (), -datetime.get_second ());
    }

    /**
     * Gets the timezone of the given TimeType as a GLib.TimeZone.
     */
    public TimeZone timezone_from_ical (ICal.Time date) {
        // Special case: dates are floating, so return local time zone
        if (date.is_date ()) {
            return new GLib.TimeZone.local ();
        }

        unowned string? tzid = date.get_tzid ();
        if (tzid == null) {
            // In libical, null tzid means floating time
            assert (date.get_timezone () == null);
            return new GLib.TimeZone.local ();
        }

        /* Standard city names are usable directly by GLib, so we can bypass
         * the ICal scaffolding completely and just return a new
         * GLib.TimeZone here. This method also preserves all the timezone
         * information, like going in/out of daylight savings, which parsing
         * from UTC offset does not.
         * Note, this can't recover from failure, since GLib.TimeZone
         * constructor doesn't communicate failure information. This block
         * will always return a GLib.TimeZone, which will be UTC if parsing
         * fails for some reason.
         */
        const string LIBICAL_TZ_PREFIX = "/freeassociation.sourceforge.net/";
        if (tzid.has_prefix (LIBICAL_TZ_PREFIX)) {
            // TZID has prefix "/freeassociation.sourceforge.net/",
            // indicating a libical TZID.
            return new GLib.TimeZone (tzid.offset (LIBICAL_TZ_PREFIX.length));
        } else {
            // TZID does not have libical prefix, potentially indicating an Olson
            // standard city name.
            return new GLib.TimeZone (tzid);
        }
    }

    /**
     * Converts the given ICal.Time to a DateTime.
     * XXX : Track next versions of evolution in order to convert ICal.Timezone to GLib.TimeZone with a dedicated function…
     */
    public GLib.DateTime ical_to_date_time (ICal.Time date) {
#if E_CAL_2_0
        int year, month, day, hour, minute, second;
        date.get_date (out year, out month, out day);
        date.get_time (out hour, out minute, out second);
        return new GLib.DateTime (timezone_from_ical (date), year, month,
            day, hour, minute, second);
#else
        return new GLib.DateTime (timezone_from_ical (date), date.year, date.month,
            date.day, date.hour, date.minute, date.second);
#endif
    }

    /**
     * Say if an event lasts all day.
     */
    public bool is_the_all_day (GLib.DateTime dtstart, GLib.DateTime dtend) {
        var utc_start = dtstart.to_timezone (new TimeZone.utc ());
        var timespan = dtend.difference (dtstart);

        if (timespan % GLib.TimeSpan.DAY == 0 && utc_start.get_hour () == 0) {
            return true;
        } else {
            return false;
        }
    }

    private Gee.HashMap<string, Gtk.CssProvider>? providers;
    public void set_component_calendar_color (E.SourceSelectable selectable, Gtk.Widget widget) {
        if (providers == null) {
            providers = new Gee.HashMap<string, Gtk.CssProvider> ();
        }

        var color = selectable.dup_color ();
        if (!providers.has_key (color)) {
            string style = """
                @define-color accent_color %s;
            """.printf (color);

            var style_provider = new Gtk.CssProvider ();
            style_provider.load_from_string (style);

            providers[color] = style_provider;
        }

        widget.get_style_context ().add_provider (providers[color], Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
    }

    /*
     * Gee Utility Functions
     */

    /* Computes hash value for E.Source */
    public uint source_hash_func (E.Source key) {
        return key.dup_uid (). hash ();
    }

    /* Returns true if 'a' and 'b' are the same ECal.Component */
    public bool calcomponent_equal_func (ECal.Component a, ECal.Component b) {
        return a.get_id ().equal (b.get_id ());
    }

    public int calcomponent_compare_func (ECal.Component? a, ECal.Component? b) {
        if (a == null && b != null) {
            return 1;
        } else if (b == null && a != null) {
            return -1;
        } else if (b == null && a == null) {
            return 0;
        }

        var a_id = a.get_id ();
        var b_id = b.get_id ();
        int res = GLib.strcmp (a_id.get_uid (), b_id.get_uid ());
        if (res == 0) {
            return GLib.strcmp (a_id.get_rid (), b_id.get_rid ());
        }

        return res;
    }

    // How many times a component's times were converted, for the tests
    public uint spans_computed = 0;

    /* When a component starts and ends. Worked out once, then held against as many days as are asked about */
    public struct Span {
        public time_t start;
        public time_t end;

        /* Whether it reaches into the time from `first` up to `next` */
        public bool covers (int64 first, int64 next) {
            return start < next && first < end;
        }
    }

    /* The zone of floating times. Looking it up reads files: ask once for a whole batch */
    public unowned ICal.Timezone system_zone () {
#if E_CAL_2_0
        return ECal.util_get_system_timezone ();
#else
        return ECal.Util.get_system_timezone ();
#endif
    }

    public Span calcomp_span (ECal.Component comp, ICal.Timezone zone) {
        spans_computed++;

        unowned ICal.Component? icomp = comp.get_icalcomponent ();
        ICal.Time? start_time = icomp.get_dtstart ();
        ICal.Time? due_time = icomp.get_due ();
        ICal.Time? end_time = icomp.get_dtend ();

        if (due_time != null && !due_time.is_null_time ()) {
            // RFC 2445 Section 4.8.2.3: The property DUE
            // can only be specified in a "VTODO" calendar
            // component. Therefore we are dealing with a
            // task here:
            end_time = due_time;

            if (start_time == null || start_time.is_null_time ()) {
                start_time = due_time;
            }
        }

        // A time that names its zone is read in it: only floating times and plain dates belong to the system's
        return Span () {
            start = start_time.as_timet_with_zone (start_time.get_timezone () ?? zone),
            end = end_time.as_timet_with_zone (end_time.get_timezone () ?? zone)
        };
    }

    /* The first second of a day, and of the one after it */
    public void day_bounds (GLib.DateTime day, out int64 first, out int64 next) {
        var midnight = new GLib.DateTime.local (day.get_year (), day.get_month (), day.get_day_of_month (), 0, 0, 0);
        first = midnight.to_unix ();
        next = midnight.add_days (1).to_unix ();
    }

    public bool calcomp_is_on_day (ECal.Component comp, GLib.DateTime day) {
        int64 first, next;
        day_bounds (day, out first, out next);
        return calcomp_span (comp, system_zone ()).covers (first, next);
    }

    /* Returns true if 'a' and 'b' are the same E.Source */
    public bool source_equal_func (E.Source a, E.Source b) {
        return a.dup_uid () == b.dup_uid ();
    }
}
