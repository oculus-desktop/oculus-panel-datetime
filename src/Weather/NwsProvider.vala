/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// api.weather.gov, for the United States and its territories
public class Weather.NwsProvider : Object {
    private const int64 POINT_LIFETIME = TimeSpan.DAY;

    private NwsParser.Point? point = null;
    private string[] stations = {};
    private string point_key = "";
    private DateTime point_time;

    private static string base_url () {
        // The override is for testing against a stand-in server
        return Environment.get_variable ("OCULUS_WEATHER_NWS_URL") ?? "https://api.weather.gov";
    }

    private static string coordinates (double latitude, double longitude) {
        return "%s,%s".printf (Http.number (latitude), Http.number (longitude));
    }

    public async Report fetch (double latitude, double longitude, Cancellable cancellable) throws Error {
        var key = coordinates (latitude, longitude);
        var now = new DateTime.now_utc ();

        // Grid assignments change now and then, and the sun times are for one day
        if (point == null || key != point_key || now.difference (point_time) > POINT_LIFETIME
            || (point.sunset != null && now.to_local ().get_day_of_year () != point.sunset.to_local ().get_day_of_year ())) {
            var data = yield Http.get_text ("%s/points/%s".printf (base_url (), key), cancellable);
            var fresh = NwsParser.parse_point (data);
            string[] found = {};
            if (fresh.stations != "") {
                var list = yield Http.get_text (fresh.stations, cancellable);
                Error? failure = null;
                yield in_thread (() => {
                    try {
                        found = NwsParser.parse_stations (list);
                    } catch (Error e) {
                        failure = e;
                    }
                });
                if (failure != null) {
                    throw failure;
                }
            }

            stations = found;
            point = fresh;
            point_key = key;
            point_time = now;
        }

        var report = new Report () {
            place = point.city,
            sunrise = point.sunrise,
            sunset = point.sunset,
            attribution = _("National Weather Service")
        };

        var hourly = yield Http.get_text (point.hourly + "?units=si", cancellable);
        var daily = yield Http.get_text (point.forecast + "?units=si", cancellable);
        Error? failure = null;
        yield in_thread (() => {
            try {
                report.hours = NwsParser.parse_hourly (hourly, now);
                report.days = NwsParser.parse_daily (daily);
            } catch (Error e) {
                failure = e;
            }
        });
        if (failure != null) {
            throw failure;
        }

        cancellable.set_error_if_cancelled ();

        Conditions? observed = null;
        foreach (unowned var station in stations) {
            try {
                var data = yield Http.get_text (
                    "%s/stations/%s/observations/latest".printf (base_url (), station), cancellable
                );
                observed = NwsParser.parse_observation (data, now);
            } catch (IOError.CANCELLED e) {
                throw e;
            } catch (Error e) {
                debug ("No observation from %s: %s", station, e.message);
            }

            if (observed != null) {
                break;
            }
        }

        if (report.hours.size > 0) {
            var hour = report.hours[0];
            if (observed == null) {
                observed = new Conditions () {
                    temperature = hour.temperature,
                    feels_like = hour.temperature,
                    humidity = hour.humidity,
                    wind = hour.wind,
                    wind_direction = hour.wind_direction,
                    summary = hour.summary,
                    icon = hour.icon
                };
            }

            // Stations often leave these out
            if (observed.humidity.is_nan ()) {
                observed.humidity = hour.humidity;
            }

            if (observed.wind.is_nan ()) {
                observed.wind = hour.wind;
                observed.wind_direction = hour.wind_direction;
            }

            if (observed.summary == "") {
                observed.summary = hour.summary;
                observed.icon = hour.icon;
            }
        }

        if (observed == null) {
            throw new IOError.INVALID_DATA ("No current conditions");
        }

        report.current = observed;
        return report;
    }

    public async Gee.ArrayList<Alert> fetch_alerts (double latitude, double longitude, Cancellable cancellable)
    throws Error {
        var data = yield Http.get_text (
            "%s/alerts/active?point=%s".printf (base_url (), coordinates (latitude, longitude)), cancellable
        );

        var alerts = new Gee.ArrayList<Alert> ();
        Error? failure = null;
        yield in_thread (() => {
            try {
                alerts = NwsParser.parse_alerts (data);
            } catch (Error e) {
                failure = e;
            }
        });
        if (failure != null) {
            throw failure;
        }

        cancellable.set_error_if_cancelled ();
        return alerts;
    }
}
