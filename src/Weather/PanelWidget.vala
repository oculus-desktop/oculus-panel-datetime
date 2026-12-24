/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

public class Weather.PanelWidget : Gtk.Box {
    private Gtk.Image condition_image;
    private Gtk.Label temperature_label;
    private Gtk.Image alert_image;

    construct {
        spacing = 4;
        valign = Gtk.Align.CENTER;

        condition_image = new Gtk.Image ();
        temperature_label = new Gtk.Label (null);
        alert_image = new Gtk.Image.from_icon_name ("dialog-warning-symbolic") {
            visible = false
        };

        append (condition_image);
        append (temperature_label);
        append (alert_image);
    }

    public void update (WeatherService service) {
        var alert = service.alerts.size > 0 ? service.alerts[0] : null;
        var current = service.has_current () ? service.report.current : null;

        condition_image.visible = current != null;
        temperature_label.visible = current != null;
        alert_image.visible = alert != null;

        if (current != null) {
            condition_image.icon_name = current.icon;
            temperature_label.label = service.units.temperature (current.temperature);
        }

        if (alert != null) {
            tooltip_text = alert.event;
        } else if (current != null) {
            tooltip_text = "%s · %s".printf (service.report.place, current.summary);
        } else {
            tooltip_text = null;
        }
    }
}
