/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * The panel's radar in a resizable window. Started by the popover with a latitude,
 * a longitude and the name of the place; a second start moves the open window there.
 */
public class Weather.RadarApplication : Gtk.Application {
    private Gtk.Window? window = null;
    private RadarView radar;

    public RadarApplication () {
        Object (
            application_id: "com.oculusdesktop.weather.radar",
            flags: ApplicationFlags.HANDLES_COMMAND_LINE
        );
    }

    protected override void startup () {
        base.startup ();
        Granite.init ();

        var granite_settings = Granite.Settings.get_default ();
        var gtk_settings = Gtk.Settings.get_default ();
        gtk_settings.gtk_application_prefer_dark_theme = granite_settings.prefers_color_scheme == DARK;
        granite_settings.notify["prefers-color-scheme"].connect (() => {
            gtk_settings.gtk_application_prefer_dark_theme = granite_settings.prefers_color_scheme == DARK;
        });

        var quit_action = new SimpleAction ("quit", null);
        quit_action.activate.connect (() => quit ());
        add_action (quit_action);
        set_accels_for_action ("app.quit", { "<Control>q", "<Control>w" });
    }

    protected override int command_line (ApplicationCommandLine command_line) {
        var args = command_line.get_arguments ();
        double latitude = 0;
        double longitude = 0;
        if (args.length < 3 || !double.try_parse (args[1], out latitude) || !double.try_parse (args[2], out longitude)
            || latitude.abs () > 85 || longitude.abs () > 180) {
            command_line.printerr ("Usage: %s LATITUDE LONGITUDE [PLACE]\n", args[0]);
            return 1;
        }

        if (window == null) {
            radar = new RadarView (true);
            window = new Gtk.ApplicationWindow (this) {
                child = radar,
                default_width = 900,
                default_height = 680,
                titlebar = new Gtk.HeaderBar ()
            };
            window.titlebar.add_css_class (Granite.STYLE_CLASS_FLAT);
        }

        var place = args.length > 3 ? args[3] : "";
        window.title = place == "" ? _("Weather Radar") : _("Radar · %s").printf (place);
        radar.set_position (latitude, longitude);
        window.present ();

        return 0;
    }

    public static int main (string[] args) {
        Intl.setlocale (LocaleCategory.ALL, "");
        Intl.bindtextdomain (GETTEXT_PACKAGE, LOCALEDIR);
        Intl.bind_textdomain_codeset (GETTEXT_PACKAGE, "UTF-8");
        Intl.textdomain (GETTEXT_PACKAGE);

        return new RadarApplication ().run (args);
    }
}
