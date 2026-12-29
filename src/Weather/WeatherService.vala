/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

[DBus (name = "org.gnome.SessionManager.Presence")]
private interface Weather.Presence : Object {
    public abstract uint status { get; }
    public signal void status_changed (uint status);
}

/**
 * Decides where "here" is, when to ask, and whom.
 */
public class Weather.WeatherService : Object {
    public const string APP_ID = "com.oculusdesktop.weather";

    private const uint PRESENCE_IDLE = 3;
    private const int64 ALERT_INTERVAL = 5 * TimeSpan.MINUTE;
    private const int64 FORECAST_INTERVAL = 30 * TimeSpan.MINUTE;
    private const int64 STALE_AFTER = 3 * TimeSpan.HOUR;
    private const string[] NWS_COUNTRIES = { "US", "PR", "VI", "GU", "AS", "MP" };

    public Report? report { get; private set; default = null; }
    public Gee.ArrayList<Alert> alerts { get; private set; default = new Gee.ArrayList<Alert> (); }
    public bool enabled { get; private set; default = false; }
    public Units units { get; private set; default = new Units (); }

    // Where the radar looks and whether NWS covers it
    public double latitude { get; private set; default = 0; }
    public double longitude { get; private set; default = 0; }
    public bool in_nws_area { get; private set; default = false; }

    public signal void changed ();

    private Settings settings;
    private Settings weather_settings;
    private Settings? location_services = null;
    private NwsProvider nws = new NwsProvider ();
    private GWeatherProvider gweather = new GWeatherProvider ();
    private Notifier notifier;

    private GWeather.Location? city = null;
    // The chosen town, and the one last found nearest, so that neither is looked up twice
    private GWeather.Location? chosen_place = null;
    private string? chosen_key = null;
    private GWeather.Location? nearest_place = null;
    private string? nearest_key = null;
    // libgweather's places are not safe to search from two threads at once
    private Mutex places_mutex = Mutex ();
    private uint moves = 0;
    private string? announced = null;
    private GClue.Simple? geoclue = null;
    private bool geoclue_starting = false;

    private Presence? presence = null;
    private bool idle = false;
    private bool online = true;
    private Cancellable cancellable = new Cancellable ();
    private bool fetching_forecast = false;
    private bool fetching_alerts = false;
    // Attempts, not successes, so a failing service is not asked again at once
    private int64 forecast_attempt = 0;
    private int64 alerts_attempt = 0;

    private Places places;

    public WeatherService (Notifier notifier, Places? places = null) {
        this.notifier = notifier;
        this.places = places ?? new GWeatherPlaces ();
        start.begin ();
    }

    construct {
        settings = new Settings ("com.oculusdesktop.panel.weather");
        weather_settings = new Settings ("org.gnome.GWeather4");
    }

    private async void start () {
        update_units ();
        weather_settings.changed.connect (() => {
            update_units ();
            notify_changed ();
        });

        var source = SettingsSchemaSource.get_default ();
        if (source.lookup ("org.gnome.system.location", true) != null) {
            location_services = new Settings ("org.gnome.system.location");
            location_services.changed["enabled"].connect (() => {
                geoclue = null;
                relocate.begin ();
            });
        }

        settings.changed["location"].connect (() => relocate.begin ());
        settings.changed["enabled"].connect (() => relocate.begin ());

        yield watch_session ();
        watch_resume.begin ();

        var monitor = NetworkMonitor.get_default ();
        online = monitor.network_available;
        // This also fires for route changes, so only going from offline to online counts
        monitor.network_changed.connect ((available) => {
            if (available && !online) {
                welcome_back ();
            }
            online = available;
        });

        Timeout.add_seconds (30, () => {
            refresh ();
            return Source.CONTINUE;
        });

        yield relocate ();
    }

    private void update_units () {
        units = Units.resolve (
            measurement_locale (),
            weather_settings.get_string ("temperature-unit"),
            weather_settings.get_string ("speed-unit")
        );
    }

    // The Formats choice in Language & Region sets LC_MEASUREMENT
    private static string? measurement_locale () {
        return Environment.get_variable ("LC_ALL")
            ?? Environment.get_variable ("LC_MEASUREMENT")
            ?? Environment.get_variable ("LANG");
    }

    // The session's own idle state: it follows the screen blank delay and video players hold it off
    private async void watch_session () {
        try {
            presence = yield Bus.get_proxy<Presence> (
                BusType.SESSION, "org.gnome.SessionManager", "/org/gnome/SessionManager/Presence"
            );
            idle = presence.status == PRESENCE_IDLE;
            presence.status_changed.connect ((status) => {
                var was_idle = idle;
                idle = status == PRESENCE_IDLE;
                if (was_idle && !idle) {
                    welcome_back ();
                }
            });
        } catch (Error e) {
            warning ("Could not watch for an idle session: %s", e.message);
        }
    }

    // A subscription doesn't keep its connection open, so hold it
    private DBusConnection? system_bus;

    private async void watch_resume () {
        try {
            system_bus = yield Bus.get (BusType.SYSTEM);
            system_bus.signal_subscribe (
                "org.freedesktop.login1", "org.freedesktop.login1.Manager", "PrepareForSleep",
                "/org/freedesktop/login1", null, DBusSignalFlags.NONE,
                (c, sender, path, iface, name, parameters) => {
                    bool sleeping;
                    parameters.get ("(b)", out sleeping);
                    if (!sleeping) {
                        welcome_back ();
                    }
                }
            );
        } catch (Error e) {
            warning ("Could not watch for resume: %s", e.message);
        }
    }

    private void welcome_back () {
        alerts_attempt = 0;
        refresh ();
    }

    private async void relocate () {
        cancellable.cancel ();
        cancellable = new Cancellable ();
        fetching_forecast = false;
        fetching_alerts = false;
        forecast_attempt = 0;
        alerts_attempt = 0;
        report = null;
        city = null;
        in_nws_area = false;
        alerts = new Gee.ArrayList<Alert> ();
        enabled = settings.get_boolean ("enabled");

        var current = cancellable;
        var chosen = yield chosen_city ();
        if (current != cancellable) {
            return;
        }

        var services_off = location_services != null && !location_services.get_boolean ("enabled");
        if (!enabled || (chosen == null && services_off)) {
            // Nowhere to ask about, so no warning can be in force for "here"
            apply_alerts (new Gee.ArrayList<Alert> ());
            notify_changed ();
            return;
        }

        if (chosen != null) {
            double lat, lon;
            chosen.get_coords (out lat, out lon);
            yield use_position (lat, lon, chosen, current);
        } else if (geoclue != null) {
            yield use_position (geoclue.location.latitude, geoclue.location.longitude, null, current);
        } else {
            // What was announced stays up until we know where this is
            notify_changed ();
            locate.begin ();
        }
    }

    private void position_changed () {
        // Warnings only exist for the NWS area: take down any from a place left behind
        if (!in_nws_area) {
            apply_alerts (new Gee.ArrayList<Alert> ());
        }

        forecast_attempt = 0;
        alerts_attempt = 0;
        notify_changed ();
        refresh ();
    }

    private Variant? stored_city () {
        Variant? stored;
        settings.get ("location", "mv", out stored);
        return stored;
    }

    private async GWeather.Location? chosen_city () {
        var stored = stored_city ();
        if (stored == null) {
            return null;
        }

        var key = stored.print (true);
        if (key != chosen_key) {
            GWeather.Location? found = null;
            yield in_thread (() => {
                places_mutex.lock ();
                found = places.restore (stored);
                places_mutex.unlock ();
            });
            chosen_place = found;
            chosen_key = key;
        }

        return chosen_place;
    }

    private async GWeather.Location? nearest_city (double lat, double lon) {
        var key = "%.3f,%.3f".printf (lat, lon);
        if (key != nearest_key) {
            GWeather.Location? found = null;
            yield in_thread (() => {
                places_mutex.lock ();
                found = places.nearest (lat, lon);
                places_mutex.unlock ();
            });
            nearest_place = found;
            nearest_key = key;
        }

        return nearest_place;
    }

    /**
     * Asks for a city-level position first, which every source can answer, and then for a finer one.
     * The finer request may never be answered, so nothing waits for it.
     */
    private async void locate () {
        if (geoclue_starting) {
            return;
        }

        geoclue_starting = true;
        GClue.Simple coarse;
        try {
            coarse = yield new GClue.Simple (APP_ID, GClue.AccuracyLevel.CITY, null);
        } catch (Error e) {
            warning ("Could not get the location: %s", e.message);
            geoclue_starting = false;
            return;
        }

        geoclue_starting = false;
        follow (coarse);
        refine.begin (coarse);
    }

    // Warnings cover areas small enough that a city centre can miss one
    private async void refine (GClue.Simple coarse) {
        try {
            var fine = yield new GClue.Simple (APP_ID, GClue.AccuracyLevel.NEIGHBORHOOD, null);
            if (geoclue == coarse) {
                follow (fine);
            }
        } catch (Error e) {
            debug ("No finer location: %s", e.message);
        }
    }

    private void follow (GClue.Simple source) {
        geoclue = source;
        source.notify["location"].connect (on_moved);
        on_moved ();
    }

    private void on_moved () {
        if (!enabled || stored_city () != null || geoclue == null
            || (location_services != null && !location_services.get_boolean ("enabled"))) {
            return;
        }

        var lat = geoclue.location.latitude;
        var lon = geoclue.location.longitude;
        // About a kilometre; less than that changes no forecast
        if (city != null && Math.fabs (lat - latitude) < 0.01 && Math.fabs (lon - longitude) < 0.01) {
            return;
        }

        use_position.begin (lat, lon, null, cancellable);
    }

    /* Unless a later move, or a change of settings, overtakes the search for the town */
    private async void use_position (double lat, double lon, GWeather.Location? fixed, Cancellable current) {
        var move = ++moves;
        var found = fixed ?? yield nearest_city (lat, lon);
        if (move != moves || current != cancellable) {
            return;
        }

        city = found;
        latitude = lat;
        longitude = lon;
        // A town picked from Settings' US Census list has coordinates but belongs to no country here
        var country = city == null ? null : city.get_country ();
        in_nws_area = country == null ? fixed != null : country in NWS_COUNTRIES;
        position_changed ();
    }

    /**
     * Fetches whatever is due. Nothing is fetched while the session is idle.
     *
     * @param forecast_age how old the last forecast attempt may be
     */
    public void refresh (int64 forecast_age = 30 * TimeSpan.MINUTE) {
        if (!enabled || idle || city == null || !NetworkMonitor.get_default ().network_available) {
            notify_changed ();
            return;
        }

        // Moved out of the area the warnings were for
        if (!in_nws_area && alerts.size > 0) {
            apply_alerts (new Gee.ArrayList<Alert> ());
        }

        var now = get_real_time ();

        // A failed forecast is retried sooner than a good one is replaced
        var wait = report == null ? int64.min (forecast_age, ALERT_INTERVAL) : forecast_age;
        if (!fetching_forecast && now - forecast_attempt >= wait) {
            forecast_attempt = now;
            fetch_forecast.begin ();
        }

        // Half a tick of slack keeps the five minutes from drifting to five and a half
        if (in_nws_area && !fetching_alerts && now - alerts_attempt >= ALERT_INTERVAL - 15 * TimeSpan.SECOND) {
            alerts_attempt = now;
            fetch_alerts.begin ();
        }

        notify_changed ();
    }

    /* Says that something changed only if what is shown did */
    private void notify_changed () {
        var state = describe ();
        if (state != announced) {
            announced = state;
            changed ();
        }
    }

    private string describe () {
        var text = new StringBuilder ();
        text.append_printf (
            "%d %d %d %d %s", (int) enabled, (int) in_nws_area, (int) has_current (), (int) units.fahrenheit, units.speed
        );

        if (report != null) {
            var now = report.current;
            text.append_printf (
                "|%s|%s|%s|%s|%g %g %g %g %s|%s|%s", report.place, report.attribution, time_of (report.sunrise),
                time_of (report.sunset), now.temperature, now.feels_like, now.humidity, now.wind, now.wind_direction,
                now.summary, now.icon
            );
            foreach (var hour in report.hours) {
                text.append_printf ("|%s %g %s", time_of (hour.time), hour.temperature, hour.icon);
            }

            foreach (var day in report.days) {
                text.append_printf ("|%s %g %g %s %s", time_of (day.date), day.high, day.low, day.icon, day.summary);
            }
        }

        foreach (var alert in alerts) {
            text.append_printf (
                "|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s", alert.id, alert.event, alert.severity, alert.headline,
                alert.description, alert.instruction, alert.area, alert.sender, time_of (alert.ends),
                time_of (alert.expires)
            );
        }

        return text.str;
    }

    private static string time_of (DateTime? time) {
        return time == null ? "" : time.format ("%FT%T%z");
    }

    private async void fetch_forecast () {
        var current = cancellable;
        fetching_forecast = true;
        try {
            Report result;
            if (in_nws_area) {
                result = yield nws.fetch (latitude, longitude, current);
                if (result.place == "") {
                    result.place = city.get_city_name () ?? city.get_name ();
                }
            } else {
                result = yield gweather.fetch (city, current);
            }

            if (current != cancellable) {
                return;
            }

            if (chosen_place != null && stored_city () != null) {
                result.place = city.get_city_name () ?? city.get_name ();
            }

            report = result;
        } catch (IOError.CANCELLED e) {
            return;
        } catch (Error e) {
            warning ("Could not update the weather: %s", e.message);
        }

        fetching_forecast = false;
        notify_changed ();
    }

    private async void fetch_alerts () {
        var current = cancellable;
        fetching_alerts = true;
        try {
            var result = yield nws.fetch_alerts (latitude, longitude, current);
            if (current != cancellable) {
                return;
            }

            apply_alerts (result);
        } catch (IOError.CANCELLED e) {
            return;
        } catch (Error e) {
            // What was announced stays up: a failed request says nothing about the warning
            warning ("Could not check for weather alerts: %s", e.message);
        }

        fetching_alerts = false;
        notify_changed ();
    }

    private void apply_alerts (Gee.ArrayList<Alert> received) {
        alerts = Alert.active (received, new DateTime.now_utc ());
        notifier.update (alerts, enabled && settings.get_boolean ("alert-notifications"), units);
    }

    public bool has_current () {
        return report != null && new DateTime.now_utc ().difference (report.fetched) < STALE_AFTER;
    }
}
