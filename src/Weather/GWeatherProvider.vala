/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// libgweather (MET Norway forecasts and airport observations), for everywhere else
public class Weather.GWeatherProvider : Object {
    public async Report fetch (GWeather.Location location, Cancellable cancellable) throws Error {
        var info = new GWeather.Info (null);
        info.application_id = "com.oculusdesktop.weather";
        info.contact_info = Http.contact_info ();
        info.enabled_providers = GWeather.Provider.MET_NO | GWeather.Provider.METAR;

        ulong handler = info.updated.connect (() => fetch.callback ());
        var cancel_handler = cancellable.connect (() => info.abort ());
        info.location = location;
        info.update ();
        yield;
        info.disconnect (handler);
        cancellable.disconnect (cancel_handler);
        cancellable.set_error_if_cancelled ();

        if (info.network_error () || !info.is_valid ()) {
            throw new IOError.FAILED ("No weather data for this place");
        }

        var timezone = location.get_timezone () ?? new TimeZone.local ();
        var report = new Report () {
            place = location.get_city_name () ?? location.get_name (),
            attribution = info.get_attribution () ?? _("MET Norway"),
            current = conditions_from (info)
        };

        ulong sun;
        if (info.get_value_sunrise (out sun)) {
            report.sunrise = new DateTime.from_unix_utc ((int64) sun).to_timezone (timezone);
        }

        if (info.get_value_sunset (out sun)) {
            report.sunset = new DateTime.from_unix_utc ((int64) sun).to_timezone (timezone);
        }

        var now = new DateTime.now_utc ();
        Day? day = null;
        // How near to midday the entry that names the day's icon is
        var best = 24;

        foreach (unowned var entry in info.get_forecast_list ()) {
            time_t stamp;
            if (!entry.get_value_update (out stamp)) {
                continue;
            }

            double temperature = 0;
            if (!entry.get_value_temp (GWeather.TemperatureUnit.CENTIGRADE, out temperature)) {
                continue;
            }

            var time = new DateTime.from_unix_utc ((int64) stamp).to_timezone (timezone);
            var icon = entry.get_symbolic_icon_name ();

            if (time.difference (now) > -TimeSpan.HOUR && report.hours.size < 24) {
                report.hours.add (new Hour () {
                    time = time,
                    temperature = temperature,
                    icon = icon
                });
            }

            if (day == null || day.date.get_day_of_year () != time.get_day_of_year ()) {
                day = new Day () {
                    date = time,
                    high = temperature,
                    low = temperature
                };
                best = 24;
                report.days.add (day);
            }

            day.high = double.max (day.high, temperature);
            day.low = double.min (day.low, temperature);

            var from_midday = (time.get_hour () - 13).abs ();
            if (from_midday < best) {
                best = from_midday;
                day.icon = icon;
                day.summary = summary_of (entry);
            }
        }

        // Airport reports sometimes leave out the sky; the forecast for now stands in
        if (report.current.summary == "") {
            foreach (var coming in report.days) {
                report.current.summary = coming.summary;
                break;
            }
        }

        return report;
    }

    private static string summary_of (GWeather.Info info) {
        var conditions = info.get_conditions ();
        // libgweather answers "-" when nothing is falling
        if (conditions != "-" && conditions != "") {
            return conditions;
        }

        GWeather.Sky sky;
        return info.get_value_sky (out sky) ? info.get_sky () : "";
    }

    private static Conditions conditions_from (GWeather.Info info) {
        var result = new Conditions () {
            summary = summary_of (info),
            icon = info.get_symbolic_icon_name ()
        };

        double value;
        if (info.get_value_temp (GWeather.TemperatureUnit.CENTIGRADE, out value)) {
            result.temperature = value;
            result.feels_like = value;
        }

        if (info.get_value_apparent (GWeather.TemperatureUnit.CENTIGRADE, out value)) {
            result.feels_like = value;
        }

        // "65%"
        var humidity = info.get_humidity ();
        if (humidity.length > 0 && humidity[0].isdigit ()) {
            result.humidity = (double) int.parse (humidity);
        }

        GWeather.WindDirection direction;
        if (info.get_value_wind (GWeather.SpeedUnit.KPH, out value, out direction)) {
            result.wind = value;
            if (direction > GWeather.WindDirection.VARIABLE && direction < GWeather.WindDirection.LAST) {
                // The same short points the NWS side shows
                const string[] POINTS = {
                    "N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE",
                    "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"
                };
                result.wind_direction = POINTS[direction - GWeather.WindDirection.N];
            }
        }

        return result;
    }
}
