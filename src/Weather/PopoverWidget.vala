/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Looks like a Wingpanel.PopoverMenuItem, but that one always closes the popover
private class Weather.PageButton : Gtk.Button {
    private Gtk.Label label_widget = new Gtk.Label (null) {
        xalign = 0
    };

    public string text {
        set {
            label_widget.label = value;
        }
    }

    class construct {
        set_css_name ("modelbutton");
    }

    public PageButton (string text) {
        child = label_widget;
        this.text = text;
    }
}

/* One warning, which unfolds to what the service wrote about it */
private class Weather.AlertCard : Gtk.Box {
    public string key { get; construct; }
    public signal void toggled (string key, bool expanded);

    private Gtk.Image icon;
    private Gtk.Label title;
    private Gtk.Label subtitle;
    private Gtk.Label body;
    private Gtk.Expander expander;

    public AlertCard (string key) {
        Object (key: key, orientation: Gtk.Orientation.VERTICAL, spacing: 0);
    }

    construct {
        // Neither header label wraps: a collapsed expander would reserve room for lines it never uses
        title = new Gtk.Label (null) {
            ellipsize = Pango.EllipsizeMode.END,
            max_width_chars = 30,
            xalign = 0
        };
        title.add_css_class (Granite.STYLE_CLASS_H4_LABEL);

        icon = new Gtk.Image () {
            pixel_size = 24,
            valign = Gtk.Align.CENTER
        };

        var header = new Gtk.Grid () {
            column_spacing = 9,
            margin_start = 6
        };
        header.attach (icon, 0, 0, 1, 2);
        header.attach (title, 1, 0);

        subtitle = new Gtk.Label (null) {
            xalign = 0
        };
        subtitle.add_css_class (Granite.CssClass.DIM);
        subtitle.add_css_class (Granite.CssClass.SMALL);
        header.attach (subtitle, 1, 1);

        body = new Gtk.Label (null) {
            wrap = true,
            max_width_chars = 36,
            xalign = 0,
            margin_top = 9,
            selectable = true
        };

        expander = new Gtk.Expander (null) {
            label_widget = header,
            child = body,
            margin_start = margin_end = margin_top = margin_bottom = 9
        };
        // A method: a closure holding the expander or the popover would keep them alive for good
        expander.notify["expanded"].connect (on_expanded);

        add_css_class (Granite.CssClass.CARD);
        add_css_class ("rounded");
        append (expander);
    }

    private void on_expanded () {
        toggled (key, expander.expanded);
    }

    public void show_alert (Alert alert, string until, bool expanded) {
        title.label = alert.event;

        icon.icon_name = alert.icon_name ();
        var severe = alert.severity == "Extreme" || alert.severity == "Severe";
        icon.remove_css_class (severe ? Granite.CssClass.WARNING : Granite.CssClass.ERROR);
        icon.add_css_class (severe ? Granite.CssClass.ERROR : Granite.CssClass.WARNING);

        subtitle.visible = until != "";
        subtitle.label = until;

        string[] parts = {};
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

        body.label = string.joinv ("\n\n", parts);
        expander.expanded = expanded;
    }
}

public class Weather.PopoverWidget : Gtk.Box {
    private const int WIDTH = 340;

    public signal void close_requested ();

    public WeatherService service { get; construct; }
    public Notifier notifier { get; construct; }

    private Gtk.Stack stack;
    private Gtk.Box content;
    // The report's widgets are made once and filled again
    private const int HOURS = 6;
    private const int DAYS = 5;
    private Gtk.Box alerts_box;
    private Gee.HashMap<string, AlertCard> cards = new Gee.HashMap<string, AlertCard> ();
    private Gtk.Widget unavailable;
    private Gtk.Widget[] report_parts;
    private Gtk.Image current_icon;
    private Gtk.Label temperature_label;
    private Gtk.Label place_label;
    private Gtk.Label summary_label;
    private Gtk.Label[] detail_values;
    private Gtk.Separator hours_separator;
    private Gtk.Widget hours_section;
    private Gtk.Box[] hour_columns;
    private Gtk.Label[] hour_times;
    private Gtk.Image[] hour_icons;
    private Gtk.Label[] hour_temperatures;
    private Gtk.Separator days_separator;
    private Gtk.Widget days_section;
    private Gtk.Widget[,] day_widgets;
    private Gtk.Label credit_label;
    private Gtk.ScrolledWindow scrolled;
    private RadarView? radar = null;
    private Gtk.Box radar_page;
    private PageButton radar_item;
    // Alerts left open stay open however the list changes
    private Gee.HashSet<string> open_alerts = new Gee.HashSet<string> ();
    private Settings interface_settings = new Settings ("org.gnome.desktop.interface");

    public PopoverWidget (WeatherService service, Notifier notifier) {
        Object (service: service, notifier: notifier, orientation: Gtk.Orientation.VERTICAL);
    }

    construct {
        // Sections pad themselves, so the separators between them reach the edges
        content = new Gtk.Box (Gtk.Orientation.VERTICAL, 0) {
            margin_top = 6
        };
        build_report ();

        scrolled = new Gtk.ScrolledWindow () {
            child = content,
            hscrollbar_policy = Gtk.PolicyType.NEVER,
            propagate_natural_height = true,
            max_content_height = 540
        };

        radar_item = new PageButton (_("Radar"));
        radar_item.clicked.connect (on_radar);

        var settings_item = new Wingpanel.PopoverMenuItem.with_text (_("Weather Settings…"));
        settings_item.clicked.connect (on_settings);

        var main_page = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
        main_page.append (scrolled);
        main_page.append (separator ());
        main_page.append (radar_item);
        main_page.append (settings_item);

        radar_page = new Gtk.Box (Gtk.Orientation.VERTICAL, 3);
        var back_button = new Gtk.Button.with_label (_("Forecast")) {
            halign = Gtk.Align.START,
            margin_start = 6,
            margin_top = 6
        };
        back_button.add_css_class ("back-button");
        back_button.clicked.connect (show_main);
        radar_page.append (back_button);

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

    private void on_settings () {
        open_uri ("settings://time");
    }

    private void show_main () {
        stack.visible_child_name = "main";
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
            radar.expand_requested.connect (open_radar_window);
            radar_page.append (radar);
        }

        radar.set_position (service.latitude, service.longitude);
        stack.visible_child_name = "radar";
    }

    private void open_radar_window () {
        var command = "com.oculusdesktop.weather.radar %s %s %s".printf (
            Http.number (service.latitude, "%.4f"),
            Http.number (service.longitude, "%.4f"),
            Shell.quote (service.report == null ? "" : service.report.place)
        );

        try {
            // Through a launch context, so that the window may take focus
            var app = AppInfo.create_from_commandline (
                command.replace ("%", "%%"), _("Weather Radar"), AppInfoCreateFlags.SUPPORTS_STARTUP_NOTIFICATION
            );
            app.launch (null, get_display ().get_app_launch_context ());
        } catch (Error e) {
            warning ("Could not open the radar window: %s", e.message);
        }

        close_requested ();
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
        radar_item.text = service.in_nws_area ? _("Radar") : _("Open Radar");
        update_alerts ();

        var has_report = service.has_current ();
        unavailable.visible = !has_report;
        foreach (unowned var part in report_parts) {
            part.visible = has_report;
        }

        var report = service.report;
        hours_separator.visible = hours_section.visible = has_report && report.hours.size > 0;
        days_separator.visible = days_section.visible = has_report && report.days.size > 0;
        if (!has_report) {
            return;
        }

        show_current (report);
        show_details (report);
        show_hours (report);
        show_days (report);
        credit_label.label = report.attribution;
    }

    private void update_alerts () {
        var seen = new Gee.HashSet<string> ();
        AlertCard? before = null;
        foreach (var alert in service.alerts) {
            var key = notifier.key_for (alert);
            var id = key in seen ? alert.id : key;
            seen.add (id);

            var card = cards[id];
            if (card == null) {
                card = new AlertCard (key);
                card.toggled.connect (on_card_toggled);
                section (card);
                cards[id] = card;
                alerts_box.append (card);
            }

            alerts_box.reorder_child_after (card, before);
            before = card;

            var until = "";
            var end = alert.ends ?? alert.expires;
            if (end != null) {
                var local = end.to_local ();
                until = _("Until %s").printf ("%s %s".printf (local.format ("%a"), time_text (local)));
            }

            card.show_alert (alert, until, key in open_alerts);
        }

        var gone = new Gee.ArrayList<string> ();
        foreach (var id in cards.keys) {
            if (!(id in seen)) {
                gone.add (id);
            }
        }

        foreach (var id in gone) {
            alerts_box.remove (cards[id]);
            cards.unset (id);
        }
    }

    private void on_card_toggled (string key, bool expanded) {
        if (expanded) {
            open_alerts.add (key);
        } else {
            open_alerts.remove (key);
        }
    }

    private static Gtk.Widget section (Gtk.Widget widget) {
        widget.margin_start = widget.margin_end = 12;
        widget.margin_top = widget.margin_bottom = 6;

        return widget;
    }

    private static Gtk.Separator separator () {
        return new Gtk.Separator (Gtk.Orientation.HORIZONTAL) {
            margin_top = 3,
            margin_bottom = 3
        };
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

    private void build_report () {
        alerts_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
        content.append (alerts_box);

        unavailable = section (dim_label (_("Weather is not available right now")));
        content.append (unavailable);

        var current = section (build_current ());
        var details = section (build_details ());
        hours_separator = separator ();
        hours_section = section (build_hours ());
        days_separator = separator ();
        days_section = section (build_days ());
        credit_label = dim_label ("");
        credit_label.add_css_class (Granite.CssClass.SMALL);
        var credit = section (credit_label);

        foreach (unowned var widget in new Gtk.Widget[] {
            current, details, hours_separator, hours_section, days_separator, days_section, credit
        }) {
            widget.visible = false;
            content.append (widget);
        }

        report_parts = { current, details, credit };
    }

    // The icon and temperature lead, the place names what they belong to
    private Gtk.Widget build_current () {
        current_icon = new Gtk.Image () {
            pixel_size = 48
        };

        temperature_label = new Gtk.Label (null);
        temperature_label.add_css_class (Granite.STYLE_CLASS_H1_LABEL);

        place_label = new Gtk.Label (null) {
            xalign = 0,
            wrap = true,
            max_width_chars = 18,
            valign = Gtk.Align.END,
            hexpand = true
        };
        place_label.add_css_class (Granite.STYLE_CLASS_H3_LABEL);

        summary_label = dim_label ("");
        summary_label.max_width_chars = 22;
        summary_label.valign = Gtk.Align.START;

        var grid = new Gtk.Grid () {
            column_spacing = 12
        };
        grid.attach (current_icon, 0, 0, 1, 2);
        grid.attach (place_label, 1, 0);
        grid.attach (summary_label, 1, 1);
        grid.attach (temperature_label, 2, 0, 1, 2);

        return grid;
    }

    private void show_current (Report report) {
        current_icon.icon_name = report.current.icon;
        temperature_label.label = service.units.temperature (report.current.temperature);
        place_label.label = report.place;
        summary_label.label = report.current.summary;
    }

    private Gtk.Widget build_details () {
        string[] names = { _("Feels like"), _("Sunrise"), _("Wind"), _("Sunset"), _("Humidity") };

        // Two label and value pairs to a row
        var grid = new Gtk.Grid () {
            column_spacing = 6,
            row_spacing = 3
        };

        detail_values = new Gtk.Label[names.length];
        for (int i = 0; i < names.length; i++) {
            var name = dim_label (names[i]);
            name.margin_start = i % 2 == 0 ? 0 : 12;
            detail_values[i] = new Gtk.Label (null) {
                xalign = 1,
                hexpand = true
            };

            grid.attach (name, (i % 2) * 2, i / 2);
            grid.attach (detail_values[i], (i % 2) * 2 + 1, i / 2);
        }

        return grid;
    }

    private void show_details (Report report) {
        var wind = service.units.wind (report.current.wind);
        if (report.current.wind_direction != "" && !report.current.wind.is_nan ()) {
            wind = "%s %s".printf (wind, report.current.wind_direction);
        }

        string[] values = {
            service.units.temperature (report.current.feels_like),
            report.sunrise == null ? "–" : time_text (report.sunrise),
            wind,
            report.sunset == null ? "–" : time_text (report.sunset),
            report.current.humidity.is_nan () ? "–" : "%d%%".printf ((int) Math.round (report.current.humidity))
        };
        for (int i = 0; i < values.length; i++) {
            detail_values[i].label = values[i];
        }
    }

    private Gtk.Widget build_hours () {
        var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6) {
            homogeneous = true
        };

        hour_columns = new Gtk.Box[HOURS];
        hour_times = new Gtk.Label[HOURS];
        hour_icons = new Gtk.Image[HOURS];
        hour_temperatures = new Gtk.Label[HOURS];
        for (int i = 0; i < HOURS; i++) {
            hour_columns[i] = new Gtk.Box (Gtk.Orientation.VERTICAL, 3);
            hour_times[i] = dim_label ("");
            hour_times[i].xalign = 0.5f;
            hour_times[i].add_css_class (Granite.CssClass.SMALL);
            hour_icons[i] = new Gtk.Image ();
            hour_temperatures[i] = new Gtk.Label (null);
            hour_columns[i].append (hour_times[i]);
            hour_columns[i].append (hour_icons[i]);
            hour_columns[i].append (hour_temperatures[i]);
            box.append (hour_columns[i]);
        }

        return box;
    }

    private void show_hours (Report report) {
        for (int i = 0; i < HOURS; i++) {
            hour_columns[i].visible = i < report.hours.size;
            if (i >= report.hours.size) {
                continue;
            }

            var hour = report.hours[i];
            hour_times[i].label = is_12h () ? hour.time.format ("%l %p").strip () : hour.time.format ("%H:00");
            hour_icons[i].icon_name = hour.icon;
            hour_temperatures[i].label = service.units.temperature (hour.temperature);
        }
    }

    private Gtk.Widget build_days () {
        var grid = new Gtk.Grid () {
            column_spacing = 12,
            row_spacing = 6
        };

        day_widgets = new Gtk.Widget[DAYS, 5];
        for (int i = 0; i < DAYS; i++) {
            var name = new Gtk.Label (null) {
                xalign = 0
            };
            var icon = new Gtk.Image ();
            var high = new Gtk.Label (null) {
                xalign = 1
            };
            var low = dim_label ("");
            low.xalign = 1;
            var summary = new Gtk.Label (null) {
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

            day_widgets[i, 0] = name;
            day_widgets[i, 1] = icon;
            day_widgets[i, 2] = summary;
            day_widgets[i, 3] = high;
            day_widgets[i, 4] = low;
        }

        return grid;
    }

    private void show_days (Report report) {
        for (int i = 0; i < DAYS; i++) {
            for (int column = 0; column < 5; column++) {
                day_widgets[i, column].visible = i < report.days.size;
            }

            if (i >= report.days.size) {
                continue;
            }

            var day = report.days[i];
            ((Gtk.Label) day_widgets[i, 0]).label = day.date.format ("%a");
            ((Gtk.Image) day_widgets[i, 1]).icon_name = day.icon;
            day_widgets[i, 1].tooltip_text = day.summary;
            ((Gtk.Label) day_widgets[i, 2]).label = day.summary;
            ((Gtk.Label) day_widgets[i, 3]).label = service.units.temperature (day.high);
            ((Gtk.Label) day_widgets[i, 4]).label = service.units.temperature (day.low);
        }
    }

    private bool is_12h () {
        return interface_settings.get_string ("clock-format").contains ("12h");
    }

    // In the offset the time came with, which is the place's own
    private string time_text (DateTime time) {
        return time.format (Granite.DateTime.get_default_time_format (is_12h (), false));
    }
}
