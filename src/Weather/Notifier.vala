/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Notifications for critical warnings. They are sent as "Weather", not as the panel that hosts
 * this module, so that they can be adjusted in Settings under that name.
 */
public class Weather.Notifier : Object {
    public signal void show_requested (string key);

    private Application application;
    private AlertTracker tracker;
    private bool ready = false;
    // What was in force while this was still starting
    private Gee.List<Alert>? waiting = null;
    private bool waiting_allowed;
    private Units waiting_units;

    construct {
        tracker = new AlertTracker (
            Path.build_filename (Environment.get_user_data_dir (), WeatherService.APP_ID, "alerts.ini")
        );

        application = new Application (WeatherService.APP_ID, ApplicationFlags.DEFAULT_FLAGS);

        var show_action = new SimpleAction ("show-alert", VariantType.STRING);
        show_action.activate.connect ((parameter) => show_requested (parameter.get_string ()));
        application.add_action (show_action);

        start.begin ();
    }

    private async void start () {
        yield tracker.load ();
        // There is no asynchronous way to register, and it waits for the bus and for whoever has the name
        yield in_thread (() => {
            try {
                application.register ();
            } catch (Error e) {
                warning ("Weather alerts cannot be shown as notifications: %s", e.message);
            }
        });

        ready = true;
        if (waiting != null) {
            update (waiting, waiting_allowed, waiting_units);
            waiting = null;
        }
    }

    public string key_for (Alert alert) {
        return tracker.key_for (alert);
    }

    public void update (Gee.List<Alert> alerts, bool allowed, Units units) {
        if (!ready) {
            waiting = alerts;
            waiting_allowed = allowed;
            waiting_units = units;
            return;
        }

        if (!application.is_registered) {
            return;
        }

        Gee.ArrayList<AlertTracker.Announcement> announce;
        string[] withdraw;
        // With notifications off everything is forgotten, so turning them on announces what is in force
        tracker.update (allowed ? alerts : new Gee.ArrayList<Alert> (), out announce, out withdraw);

        foreach (unowned var key in withdraw) {
            application.withdraw_notification (key);
        }

        foreach (var item in announce) {
            var notification = new Notification (item.alert.event);
            notification.set_body (item.alert.headline != "" ? item.alert.headline : item.alert.area);
            // Drawn as a small badge over the app icon, where a symbolic glyph is grey on grey
            notification.set_icon (new ThemedIcon (item.alert.severity == "Extreme" ? "dialog-error" : "dialog-warning"));
            notification.set_priority (NotificationPriority.URGENT);
            notification.set_default_action_and_target_value ("app.show-alert", new Variant.string (item.key));
            notification.add_button_with_target_value (
                _("View Details"), "app.show-alert", new Variant.string (item.key)
            );
            application.send_notification (item.key, notification);
        }
    }
}
