/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Looks like a Wingpanel.PopoverMenuItem, but that one always closes the popover
private class Weather.PageButton : Gtk.Button {
    public string text {
        set {
            child = new Gtk.Label (value) {
                xalign = 0
            };
        }
    }

    class construct {
        set_css_name ("modelbutton");
    }

    public PageButton (string text) {
        this.text = text;
    }
}

public class Weather.PopoverWidget : Gtk.Box {
    private const int WIDTH = 340;

    public signal void close_requested ();

    public WeatherService service { get; construct; }
    public Notifier notifier { get; construct; }

    private Gtk.Stack stack;
    private Gtk.Box content;
    private Gtk.ScrolledWindow scrolled;
    private RadarView? radar = null;
    private Gtk.Box radar_page;
    private PageButton radar_item;
    // Alerts left open survive the rebuild that every refresh does
    private Gee.HashSet<string> open_alerts = new Gee.HashSet<string> ();
    private Settings interface_settings = new Settings ("org.gnome.desktop.interface");

    public PopoverWidget (WeatherService service, Notifier notifier) {
        Object (service: service, notifier: notifier, orientation: Gtk.Orientation.VERTICAL);
    }

    construct {
        content = new Gtk.Box (Gtk.Orientation.VERTICAL, 12) {
            margin_start = 12,
            margin_end = 12,
            margin_top = 12,
            margin_bottom = 6
        };

        scrolled = new Gtk.ScrolledWindow () {
            child = content,
            hscrollbar_policy = Gtk.PolicyType.NEVER,
            propagate_natural_height = true,
            max_content_height = 540
        };

        radar_item = new PageButton (_("Radar"));
        radar_item.clicked.connect (on_radar);

        var settings_item = new Wingpanel.PopoverMenuItem.with_text (_("Weather Settings…"));
        settings_item.clicked.connect (() => {
            open_uri ("settings://time");
        });

        var main_page = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
        main_page.append (scrolled);
        main_page.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL) {
            margin_top = 3,
            margin_bottom = 3
        });
        main_page.append (radar_item);
        main_page.append (settings_item);

        radar_page = new Gtk.Box (Gtk.Orientation.VERTICAL, 3);
        var back_item = new PageButton (_("Back to Forecast"));
        back_item.clicked.connect (() => stack.visible_child_name = "main");
        radar_page.append (back_item);

        stack = new Gtk.Stack () {
            vhomogeneous = false,
            interpolate_size = true,
            transition_type = Gtk.StackTransitionType.CROSSFADE
        };
        stack.add_named (main_page, "main");
        stack.add_named (radar_page, "radar");

        width_request = WIDTH;
        append (stack);
    }

    private void on_radar () {
        if (!service.in_nws_area) {
            // The built-in radar is United States data
            open_uri ("https://www.rainviewer.com/map.html?loc=%s,%s,7".printf (
                Http.number (service.latitude, "%.1f"), Http.number (service.longitude, "%.1f")
            ));
            return;
        }

        if (radar == null) {
            radar = new RadarView ();
            radar_page.append (radar);
        }

        radar.set_position (service.latitude, service.longitude);
        stack.visible_child_name = "radar";
    }

    private void open_uri (string uri) {
        try {
            AppInfo.launch_default_for_uri (uri, null);
        } catch (Error e) {
            warning ("Could not open %s: %s", uri.split ("?")[0], e.message);
        }

        close_requested ();
    }

    public void select_alert (string key) {
        open_alerts.add (key);
        stack.visible_child_name = "main";
        update ();
        scrolled.vadjustment.value = 0;
    }

    public void reset () {
        stack.visible_child_name = "main";
        open_alerts.clear ();
        scrolled.vadjustment.value = 0;
    }

    public void update () {
        unowned Gtk.Widget? child;
        while ((child = content.get_first_child ()) != null) {
            content.remove (child);
        }

        radar_item.text = service.in_nws_area ? _("Radar") : _("Open Radar");

        foreach (var alert in service.alerts) {
            content.append (alert_widget (alert));
        }

        if (!service.has_current ()) {
            content.append (dim_label (_("Weather is not available right now")));
            return;
        }

        var report = service.report;
        content.append (current_widget (report));
        content.append (details_widget (report));

        if (report.hours.size > 0) {
            content.append (hours_widget (report));
        }

        if (report.days.size > 0) {
            content.append (days_widget (report));
        }

        var credit = dim_label (report.attribution);
        credit.add_css_class (Granite.CssClass.SMALL);
        content.append (credit);
    }

    private static Gtk.Label dim_label (string text) {
        var label = new Gtk.Label (text) {
            wrap = true,
            max_width_chars = 40,
            xalign = 0
        };
        label.add_css_class (Granite.CssClass.DIM);

        return label;
    }

    private Gtk.Widget alert_widget (Alert alert) {
        var key = notifier.key_for (alert);

        var title = new Gtk.Label (alert.event) {
            wrap = true,
            max_width_chars = 32,
            xalign = 0
        };
        title.add_css_class (Granite.STYLE_CLASS_H4_LABEL);

        var header = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
        header.append (new Gtk.Image.from_icon_name (alert.icon_name ()));
        header.append (title);
        header.add_css_class (alert.severity == "Extreme" || alert.severity == "Severe" ? "error" : "warning");

        string[] parts = {};
        var until = alert.ends ?? alert.expires;
        if (until != null) {
            var local = until.to_local ();
            parts += _("Until %s").printf ("%s %s".printf (local.format ("%a"), time_text (local)));
        }

        if (alert.area != "") {
            parts += alert.area;
        }

        // NWS hard wraps its text; blank lines are the real paragraph breaks
        foreach (unowned var text in new string[] { alert.description, alert.instruction }) {
            if (text != "") {
                parts += text.replace ("\n\n", "\r").replace ("\n", " ").replace ("\r", "\n\n");
            }
        }

        if (alert.sender != "") {
            parts += alert.sender;
        }

        var body = new Gtk.Label (string.joinv ("\n\n", parts)) {
            wrap = true,
            max_width_chars = 40,
            xalign = 0,
            margin_top = 6,
            selectable = true
        };

        var expander = new Gtk.Expander (null) {
            label_widget = header,
            child = body
        };
        expander.expanded = key in open_alerts;
        expander.notify["expanded"].connect (() => {
            if (expander.expanded) {
                open_alerts.add (key);
            } else {
                open_alerts.remove (key);
            }
        });

        return expander;
    }

    private Gtk.Widget current_widget (Report report) {
        var place = new Gtk.Label (report.place) {
            xalign = 0,
            wrap = true,
            max_width_chars = 22,
            hexpand = true
        };
        place.add_css_class (Granite.STYLE_CLASS_H3_LABEL);

        var summary = new Gtk.Label (report.current.summary) {
            xalign = 0,
            wrap = true,
            max_width_chars = 24
        };

        var icon = new Gtk.Image.from_icon_name (report.current.icon) {
            pixel_size = 32
        };

        var temperature = new Gtk.Label (service.units.temperature (report.current.temperature));
        temperature.add_css_class (Granite.STYLE_CLASS_H1_LABEL);

        var grid = new Gtk.Grid () {
            column_spacing = 12
        };
        grid.attach (place, 0, 0);
        grid.attach (summary, 0, 1);
        grid.attach (icon, 1, 0, 1, 2);
        grid.attach (temperature, 2, 0, 1, 2);

        return grid;
    }

    private Gtk.Widget details_widget (Report report) {
        var grid = new Gtk.Grid () {
            column_spacing = 12,
            row_spacing = 3
        };
        var row = 0;

        var wind = service.units.wind (report.current.wind);
        if (report.current.wind_direction != "" && !report.current.wind.is_nan ()) {
            wind = "%s %s".printf (wind, report.current.wind_direction);
        }

        string[,] details = {
            { _("Feels like"), service.units.temperature (report.current.feels_like) },
            { _("Wind"), wind },
            { _("Humidity"), report.current.humidity.is_nan () ? "–" : "%d%%".printf ((int) Math.round (report.current.humidity)) },
            { _("Sunrise"), report.sunrise == null ? "–" : time_text (report.sunrise) },
            { _("Sunset"), report.sunset == null ? "–" : time_text (report.sunset) }
        };

        for (row = 0; row < details.length[0]; row++) {
            grid.attach (dim_label (details[row, 0]), 0, row);
            grid.attach (new Gtk.Label (details[row, 1]) { xalign = 0 }, 1, row);
        }

        return grid;
    }

    private Gtk.Widget hours_widget (Report report) {
        var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6) {
            homogeneous = true
        };

        for (int i = 0; i < report.hours.size && i < 6; i++) {
            var hour = report.hours[i];
            var column = new Gtk.Box (Gtk.Orientation.VERTICAL, 3);
            var time = dim_label (is_12h () ? hour.time.format ("%l %p").strip () : hour.time.format ("%H:00"));
            time.xalign = 0.5f;
            time.add_css_class (Granite.CssClass.SMALL);
            column.append (time);
            column.append (new Gtk.Image.from_icon_name (hour.icon));
            column.append (new Gtk.Label (service.units.temperature (hour.temperature)));
            box.append (column);
        }

        return box;
    }

    private Gtk.Widget days_widget (Report report) {
        var grid = new Gtk.Grid () {
            column_spacing = 12,
            row_spacing = 6
        };

        for (int i = 0; i < report.days.size && i < 5; i++) {
            var day = report.days[i];
            var name = new Gtk.Label (day.date.format ("%a")) {
                xalign = 0
            };
            var icon = new Gtk.Image.from_icon_name (day.icon) {
                tooltip_text = day.summary
            };
            var high = new Gtk.Label (service.units.temperature (day.high)) {
                xalign = 1
            };
            var low = dim_label (service.units.temperature (day.low));
            low.xalign = 1;
            var summary = new Gtk.Label (day.summary) {
                xalign = 0,
                hexpand = true,
                ellipsize = Pango.EllipsizeMode.END,
                max_width_chars = 18
            };

            grid.attach (name, 0, i);
            grid.attach (icon, 1, i);
            grid.attach (summary, 2, i);
            grid.attach (high, 3, i);
            grid.attach (low, 4, i);
        }

        return grid;
    }

    private bool is_12h () {
        return interface_settings.get_string ("clock-format").contains ("12h");
    }

    // In the offset the time came with, which is the place's own
    private string time_text (DateTime time) {
        return time.format (Granite.DateTime.get_default_time_format (is_12h (), false));
    }
}
