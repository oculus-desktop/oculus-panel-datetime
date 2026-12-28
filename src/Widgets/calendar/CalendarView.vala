/*-
 * Copyright (c) 2011–2018 elementary, Inc. (https://elementary.io)
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <http://www.gnu.org/licenses/>.
 *
 * Authored by: Maxwell Barvian
 *              Corentin Noël <corentin@elementaryos.org>
 */

public class DateTime.Widgets.CalendarView : Gtk.Grid {
    public signal void day_double_click ();
    public signal void event_updates ();
    public signal void selection_changed (GLib.DateTime? new_date);

    public GLib.DateTime? selected_date { get; private set; }

    // Months turned past this many are dropped, and made again when turned back to
    private const uint MAX_PAGES = 5;

    private Adw.Carousel carousel;
    private CalendarModel events_model;
    private CalendarModel tasks_model;
    private GLib.DateTime start_month;
    private Gtk.Label label;
    // Set until the carousel arrives at this month, to focus today there
    private bool focus_today = false;

    construct {
        label = new Gtk.Label (null) {
            hexpand = true,
            margin_start = 6,
            xalign = 0,
            width_chars = 13
        };

        var provider = new Gtk.CssProvider ();
        provider.load_from_resource ("/io/elementary/desktop/wingpanel/datetime/ControlHeader.css");

        label.add_css_class (Granite.CssClass.ACCENT);
        label.add_css_class ("header-label");

        label.get_style_context ().add_provider (provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);

        var left_button = new Gtk.Button.from_icon_name ("pan-start-symbolic");
        var center_button = new Gtk.Button.from_icon_name ("office-calendar-symbolic") {
            tooltip_text = _("Go to today's date")
        };
        var right_button = new Gtk.Button.from_icon_name ("pan-end-symbolic");

        var box_buttons = new Granite.Box (HORIZONTAL, LINKED) {
            margin_end = 6,
            valign = CENTER
        };
        box_buttons.append (left_button);
        box_buttons.append (center_button);
        box_buttons.append (right_button);

        events_model = CalendarModel.get_default (ECal.ClientSourceType.EVENTS);
        tasks_model = CalendarModel.get_default (ECal.ClientSourceType.TASKS);

        carousel = new Adw.Carousel () {
            interactive = true,
            hexpand = true,
            vexpand = true,
            spacing = 15
        };

        column_spacing = 6;
        row_spacing = 6;
        margin_start = margin_end = 10;
        attach (label, 0, 0);
        attach (box_buttons, 1, 0);
        attach (carousel, 0, 1, 2);
        build (Util.get_start_of_month ());

        left_button.clicked.connect (turn_back);
        right_button.clicked.connect (turn_forward);
        center_button.clicked.connect (show_today);
        map.connect (focus_chosen_today);
    }

    /* The keyboard starts on today. The popover is told it is opening before it is shown, when nothing takes focus */
    private void focus_chosen_today () {
        var today = Util.strip_time (new GLib.DateTime.now_local ());
        // By the date: stripping the time of day leaves the fraction of the second
        if (selected_date == null || selected_date.format ("%F") != today.format ("%F")) {
            return;
        }

        var grid = grid_of (Util.get_start_of_month (today));
        if (grid != null) {
            grid.set_focus_to_today ();
        }
    }

    private void turn_back () {
        turn (-1);
    }

    private void turn_forward () {
        turn (1);
    }

    private void turn (int by) {
        var page = (int) Math.round (carousel.position) + by;
        if (page >= 0 && page < carousel.n_pages) {
            carousel.scroll_to (carousel.get_nth_page (page), true);
        }
    }

    private void on_page_changed (uint index) {
        var month = ((DateTime.Widgets.Grid) carousel.get_nth_page (index)).month;
        if (!same_month (month, events_model.month_start)) {
            set_month (month);
            // Arriving by the button for today keeps it chosen
            selected_date = focus_today && same_month (month, start_month)
                ? Util.strip_time (new GLib.DateTime.now_local ()) : null;
            selection_changed (selected_date);
            show_title ();
        }

        // A month on either side of the one shown
        if (index + 1 == carousel.n_pages) {
            carousel.append (grid_for (month.add_months (1)));
            if (carousel.n_pages > MAX_PAGES) {
                carousel.remove (carousel.get_nth_page (0));
            }
        } else if (index == 0) {
            carousel.prepend (grid_for (month.add_months (-1)));
            if (carousel.n_pages > MAX_PAGES) {
                carousel.remove (carousel.get_nth_page (carousel.n_pages - 1));
            }
        }

        if (focus_today && same_month (month, start_month)) {
            focus_today = false;
            var grid = grid_of (start_month);
            if (grid != null) {
                grid.set_focus_to_today ();
            }
        }
    }

    private static bool same_month (GLib.DateTime a, GLib.DateTime b) {
        return a.get_year () == b.get_year () && a.get_month () == b.get_month ();
    }

    private DateTime.Widgets.Grid? grid_of (GLib.DateTime month) {
        for (uint i = 0; i < carousel.n_pages; i++) {
            var grid = (DateTime.Widgets.Grid) carousel.get_nth_page (i);
            if (same_month (grid.month, month)) {
                return grid;
            }
        }

        return null;
    }

    /* The grids of a month and of those beside it, showing that month */
    private void build (GLib.DateTime month) {
        start_month = month;
        set_month (month);
        var middle = grid_for (month);
        carousel.append (grid_for (month.add_months (-1)));
        carousel.append (middle);
        carousel.append (grid_for (month.add_months (1)));
        carousel.scroll_to (middle, false);
        carousel.page_changed.connect (on_page_changed);
        show_title ();
    }

    /**
     * Makes the page on screen show another month, and the pages around it that month's neighbours. Nothing is
     * scrolled: a carousel that has not been laid out yet does not go where it is told.
     */
    private void move_to (GLib.DateTime month) {
        start_month = month;
        set_month (month);

        var shown = (int) Math.round (carousel.position);
        for (int i = 0; i < carousel.n_pages; i++) {
            var grid = (DateTime.Widgets.Grid) carousel.get_nth_page (i);
            grid.clear_selection ();
            show_in (grid, month.add_months (i - shown));
        }

        show_title ();
    }

    private void show_title () {
        label.label = events_model.month_start.format (_("%OB, %Y"));
    }

    private void set_month (GLib.DateTime month) {
        if (!same_month (month, events_model.month_start)) {
            events_model.month_start = month;
        }

        if (!same_month (month, tasks_model.month_start)) {
            tasks_model.month_start = month;
        }
    }

    private DateTime.Widgets.Grid grid_for (GLib.DateTime month) {
        var grid = create_grid ();
        show_in (grid, month);
        return grid;
    }

    private void show_in (DateTime.Widgets.Grid grid, GLib.DateTime month) {
        int weeks;
        var range = events_model.range_of (month, out weeks);
        grid.set_range (range, month);
        grid.update_weeks (range.first_dt, weeks);
    }

    private DateTime.Widgets.Grid create_grid () {
        var grid = new DateTime.Widgets.Grid ();
        // Methods: closures would tie the view and its grids together
        grid.on_event_add.connect (on_event_add);
        grid.selection_changed.connect (on_day_chosen);
        return grid;
    }

    private void on_event_add (GLib.DateTime date) {
        show_date_in_maya (date);
        day_double_click ();
    }

    private void on_day_chosen (GLib.DateTime date) {
        selected_date = date;
        selection_changed (date);
    }

    /* The button for today */
    private void show_today () {
        var today = Util.strip_time (new GLib.DateTime.now_local ());
        var month = Util.get_start_of_month (today);
        selected_date = today;
        var grid = grid_of (month);
        if (grid == null || !same_month (month, start_month)) {
            focus_today = false;
            move_to (month);
            // No page is turned, so nothing else would choose today there
            grid_of (month).set_focus_to_today ();
        } else if (carousel.get_nth_page ((uint) Math.round (carousel.position)) == grid) {
            grid.set_focus_to_today ();
        } else {
            focus_today = true;
            carousel.scroll_to (grid, true);
        }
    }

    // TODO: As far as maya supports it use the Dbus Activation feature to run the calendar-app.
    public void show_date_in_maya (GLib.DateTime date) {
        var command = "com.oculusdesktop.calendar --show-day %s".printf (date.format ("%F"));

        try {
            var appinfo = AppInfo.create_from_commandline (command, null, AppInfoCreateFlags.NONE);
            appinfo.launch_uris (null, null);
        } catch (GLib.Error e) {
            var dialog = new Granite.MessageDialog.with_image_from_icon_name (
                _("Unable To Launch Calendar"),
                _("The program \"com.oculusdesktop.calendar\" may not be installed"),
                "dialog-error"
            );
            dialog.show_error_details (e.message);
            dialog.response.connect (dialog.destroy);
            dialog.present ();
        }
    }

    /* What the popover shows when it opens: today's month, with today chosen. Only a new month is laid out again */
    public void refresh (GLib.DateTime? now = null) {
        var today = Util.strip_time (now ?? new GLib.DateTime.now_local ());
        var month = Util.get_start_of_month (today);
        focus_today = false;
        var grid = same_month (month, start_month) ? grid_of (month) : null;
        if (grid == null) {
            move_to (month);
        } else {
            for (uint i = 0; i < carousel.n_pages; i++) {
                var page = (DateTime.Widgets.Grid) carousel.get_nth_page (i);
                page.update_today (today);
                page.clear_selection ();
            }

            // A day that kept the focus would not say when it is chosen again
            var root = get_root ();
            if (root != null && root.get_focus () is DateTime.Widgets.GridDay) {
                root.set_focus (null);
            }

            set_month (month);
            carousel.scroll_to (grid, false);
            show_title ();
        }

        selected_date = today;
        selection_changed (today);

        // Already on screen, so no map is coming
        if (get_mapped ()) {
            focus_chosen_today ();
        }
    }
}
