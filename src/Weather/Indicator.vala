/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

public class Weather.Indicator : Wingpanel.Indicator {
    private WeatherService service;
    private Notifier notifier;
    private PanelWidget? panel_widget = null;
    private PopoverWidget? popover_widget = null;
    private bool is_open = false;

    public Indicator () {
        Object (code_name: "weather");
    }

    static construct {
        GLib.Intl.bindtextdomain (GETTEXT_PACKAGE, LOCALEDIR);
        GLib.Intl.bind_textdomain_codeset (GETTEXT_PACKAGE, "UTF-8");
    }

    construct {
        notifier = new Notifier ();
        service = new WeatherService (notifier);
        service.changed.connect (update);
        notifier.show_requested.connect (show_alert);
    }

    public override Gtk.Widget get_display_widget () {
        if (panel_widget == null) {
            panel_widget = new PanelWidget ();
            update ();
        }

        return panel_widget;
    }

    public override Gtk.Widget? get_widget () {
        if (popover_widget == null) {
            popover_widget = new PopoverWidget (service, notifier);
            popover_widget.close_requested.connect (() => close ());
        }

        return popover_widget;
    }

    public override void opened () {
        is_open = true;
        service.refresh (15 * TimeSpan.MINUTE);
        popover_widget.update ();
    }

    public override void closed () {
        is_open = false;
        popover_widget.reset ();
    }

    private void update () {
        visible = service.enabled && (service.has_current () || service.alerts.size > 0);

        if (panel_widget != null) {
            panel_widget.update (service);
        }

        if (is_open) {
            popover_widget.update ();
        }
    }

    private void show_alert (string key) {
        if (!visible) {
            return;
        }

        get_widget ();
        popover_widget.select_alert (key);

        // Toggling an open popover would close it
        if (!is_open) {
            GLib.Application.get_default ().activate_action ("toggle-indicator", new Variant.string (code_name));
        }
    }
}

public Wingpanel.Indicator? get_indicator (Module module, Wingpanel.ServerType server_type) {
    debug ("Activating Weather Indicator");

    if (server_type != Wingpanel.ServerType.SESSION) {
        return null;
    }

    var source = SettingsSchemaSource.get_default ();
    if (source.lookup ("com.oculusdesktop.panel.weather", true) == null
        || source.lookup ("org.gnome.GWeather4", true) == null) {
        warning ("Weather settings schemas are missing, not loading Weather");
        return null;
    }

    return new Weather.Indicator ();
}
