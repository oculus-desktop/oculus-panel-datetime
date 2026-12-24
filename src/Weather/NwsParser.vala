/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Parsing of api.weather.gov responses. No network here, so it can be tested.
namespace Weather.NwsParser {
    public class Point : Object {
        public string forecast = "";
        public string hourly = "";
        public string stations = "";
        public string city = "";
        public DateTime? sunrise = null;
        public DateTime? sunset = null;
    }

    private Json.Object root_object (string data) throws Error {
        var parser = new Json.Parser ();
        parser.load_from_data (data);
        var root = parser.get_root ();
        if (root == null || root.get_node_type () != Json.NodeType.OBJECT) {
            throw new IOError.INVALID_DATA ("Unexpected response");
        }

        return root.get_object ();
    }

    private Json.Object? object_member (Json.Object? object, string name) {
        if (object == null || !object.has_member (name)) {
            return null;
        }

        var node = object.get_member (name);
        return node.get_node_type () == Json.NodeType.OBJECT ? node.get_object () : null;
    }

    private Json.Array? array_member (Json.Object? object, string name) {
        if (object == null || !object.has_member (name)) {
            return null;
        }

        var node = object.get_member (name);
        return node.get_node_type () == Json.NodeType.ARRAY ? node.get_array () : null;
    }

    private string string_member (Json.Object? object, string name) {
        if (object == null || !object.has_member (name)) {
            return "";
        }

        var node = object.get_member (name);
        if (node.get_node_type () != Json.NodeType.VALUE || node.get_value_type () != typeof (string)) {
            return "";
        }

        return node.get_string ();
    }

    private double number_member (Json.Object? object, string name) {
        if (object == null || !object.has_member (name)) {
            return double.NAN;
        }

        var node = object.get_member (name);
        if (node.get_node_type () != Json.NodeType.VALUE) {
            return double.NAN;
        }

        var type = node.get_value_type ();
        if (type == typeof (int64)) {
            return (double) node.get_int ();
        }

        return type == typeof (double) ? node.get_double () : double.NAN;
    }

    // {"unitCode": "wmoUnit:degC", "value": -4}
    private double measurement (Json.Object? object, string name) {
        return number_member (object_member (object, name), "value");
    }

    private DateTime? time_member (Json.Object? object, string name) {
        var text = string_member (object, name);
        return text == "" ? null : new DateTime.from_iso8601 (text, null);
    }

    public Point parse_point (string data) throws Error {
        var properties = object_member (root_object (data), "properties");
        var point = new Point () {
            forecast = string_member (properties, "forecast"),
            hourly = string_member (properties, "forecastHourly"),
            stations = string_member (properties, "observationStations")
        };

        if (point.forecast == "" || point.hourly == "") {
            throw new IOError.INVALID_DATA ("No forecast for this point");
        }

        var relative = object_member (object_member (properties, "relativeLocation"), "properties");
        var city = string_member (relative, "city");
        if (city != "") {
            point.city = "%s, %s".printf (city, string_member (relative, "state"));
        }

        var astronomy = object_member (properties, "astronomicalData");
        point.sunrise = time_member (astronomy, "sunrise");
        point.sunset = time_member (astronomy, "sunset");

        return point;
    }

    public string[] parse_stations (string data) throws Error {
        string[] stations = {};
        var features = array_member (root_object (data), "features");
        if (features == null) {
            return stations;
        }

        for (uint i = 0; i < features.get_length () && stations.length < 3; i++) {
            var properties = object_member (features.get_object_element (i), "properties");
            var id = string_member (properties, "stationIdentifier");
            if (id != "") {
                stations += id;
            }
        }

        return stations;
    }

    // Wind arrives as "13 km/h" or "8 to 13 km/h" with units=si
    private double parse_wind (string text) {
        var result = double.NAN;
        foreach (unowned var word in text.split (" ")) {
            double value;
            if (double.try_parse (word, out value)) {
                result = value;
            }
        }

        return result;
    }

    // ".../icons/land/night/tsra_sct,40/rain?size=medium": the first code names the sky
    public string icon_name (string url, string summary, bool night) {
        var code = "";
        var path = url.split ("?")[0];
        var parts = path.split ("/");
        for (int i = 0; i + 1 < parts.length; i++) {
            if (parts[i] == "day" || parts[i] == "night") {
                code = parts[i + 1].split (",")[0];
                night = parts[i] == "night";
                break;
            }
        }

        var suffix = night ? "-night-symbolic" : "-symbolic";

        if (code.has_prefix ("wind_")) {
            code = code.substring (5);
            if (code == "skc") {
                return "weather-windy-symbolic";
            }
        }

        switch (code) {
            case "skc":
            case "hot":
            case "cold":
                return "weather-clear" + suffix;
            case "few":
            case "sct":
                return "weather-few-clouds" + suffix;
            case "bkn":
            case "ovc":
                return "weather-overcast-symbolic";
            case "rain":
            case "fzra":
            case "rain_fzra":
                return "weather-showers-symbolic";
            case "rain_showers":
            case "rain_showers_hi":
                return "weather-showers-scattered-symbolic";
            case "snow":
            case "blizzard":
            case "rain_snow":
            case "rain_sleet":
            case "snow_sleet":
            case "snow_fzra":
            case "sleet":
                return "weather-snow-symbolic";
            case "tsra":
            case "tsra_sct":
            case "tsra_hi":
            case "hurricane":
            case "tropical_storm":
                return "weather-storm-symbolic";
            case "tornado":
                return "weather-severe-alert-symbolic";
            case "fog":
            case "haze":
            case "smoke":
            case "dust":
                return "weather-fog-symbolic";
            default:
                return summary.contains ("Clear") || summary.contains ("Sunny")
                    ? "weather-clear" + suffix : "weather-overcast-symbolic";
        }
    }

    private Json.Array periods (string data) throws Error {
        var result = array_member (object_member (root_object (data), "properties"), "periods");
        if (result == null) {
            throw new IOError.INVALID_DATA ("Forecast has no periods");
        }

        return result;
    }

    public Gee.ArrayList<Hour> parse_hourly (string data, DateTime now) throws Error {
        var hours = new Gee.ArrayList<Hour> ();
        var list = periods (data);

        for (uint i = 0; i < list.get_length () && hours.size < 24; i++) {
            var period = list.get_object_element (i);
            var end = time_member (period, "endTime");
            var start = time_member (period, "startTime");
            if (start == null || end == null || end.compare (now) <= 0) {
                continue;
            }

            var summary = string_member (period, "shortForecast");
            var night = period.has_member ("isDaytime") && !period.get_boolean_member ("isDaytime");

            hours.add (new Hour () {
                time = start,
                temperature = number_member (period, "temperature"),
                humidity = measurement (period, "relativeHumidity"),
                wind = parse_wind (string_member (period, "windSpeed")),
                wind_direction = string_member (period, "windDirection"),
                summary = summary,
                icon = icon_name (string_member (period, "icon"), summary, night)
            });
        }

        return hours;
    }

    // Day and night periods are folded into one row per date
    public Gee.ArrayList<Day> parse_daily (string data) throws Error {
        var days = new Gee.ArrayList<Day> ();
        var list = periods (data);

        for (uint i = 0; i < list.get_length (); i++) {
            var period = list.get_object_element (i);
            var start = time_member (period, "startTime");
            if (start == null) {
                continue;
            }

            Day? day = null;
            if (days.size > 0) {
                var last = days[days.size - 1];
                if (last.date.get_day_of_year () == start.get_day_of_year ()) {
                    day = last;
                }
            }

            if (day == null) {
                day = new Day () {
                    date = start
                };
                days.add (day);
            }

            var daytime = period.has_member ("isDaytime") && period.get_boolean_member ("isDaytime");
            var summary = string_member (period, "shortForecast");
            var temperature = number_member (period, "temperature");

            if (daytime) {
                day.high = temperature;
            } else {
                day.low = temperature;
            }

            if (daytime || day.icon == "") {
                day.summary = summary;
                day.icon = icon_name (string_member (period, "icon"), summary, false);
            }
        }

        return days;
    }

    // Returns null when the station has no temperature to report or the reading is old
    public Conditions? parse_observation (string data, DateTime now) throws Error {
        var properties = object_member (root_object (data), "properties");
        var temperature = measurement (properties, "temperature");
        var time = time_member (properties, "timestamp");

        if (temperature.is_nan () || time == null || now.difference (time) > 3 * TimeSpan.HOUR) {
            return null;
        }

        var summary = string_member (properties, "textDescription");
        var conditions = new Conditions () {
            temperature = temperature,
            humidity = measurement (properties, "relativeHumidity"),
            wind = measurement (properties, "windSpeed"),
            summary = summary,
            icon = icon_name (string_member (properties, "icon"), summary, false)
        };

        var chill = measurement (properties, "windChill");
        var heat = measurement (properties, "heatIndex");
        conditions.feels_like = !chill.is_nan () ? chill : (!heat.is_nan () ? heat : temperature);

        var degrees = measurement (properties, "windDirection");
        if (!degrees.is_nan ()) {
            const string[] POINTS = { "N", "NE", "E", "SE", "S", "SW", "W", "NW" };
            conditions.wind_direction = POINTS[((int) Math.round (degrees / 45.0)) % 8];
        }

        return conditions;
    }

    public Gee.ArrayList<Alert> parse_alerts (string data) throws Error {
        var alerts = new Gee.ArrayList<Alert> ();
        var features = array_member (root_object (data), "features");
        if (features == null) {
            throw new IOError.INVALID_DATA ("Alerts response has no features");
        }

        for (uint i = 0; i < features.get_length (); i++) {
            var properties = object_member (features.get_object_element (i), "properties");
            var alert = new Alert () {
                id = string_member (properties, "id"),
                event = string_member (properties, "event"),
                severity = string_member (properties, "severity"),
                urgency = string_member (properties, "urgency"),
                status = string_member (properties, "status"),
                message_type = string_member (properties, "messageType"),
                headline = string_member (properties, "headline"),
                description = string_member (properties, "description"),
                instruction = string_member (properties, "instruction"),
                area = string_member (properties, "areaDesc"),
                sender = string_member (properties, "senderName"),
                sent = time_member (properties, "sent"),
                expires = time_member (properties, "expires"),
                ends = time_member (properties, "ends")
            };

            var vtec = array_member (object_member (properties, "parameters"), "VTEC");
            if (vtec != null && vtec.get_length () > 0) {
                alert.set_vtec (vtec.get_string_element (0));
            }

            var references = array_member (properties, "references");
            if (references != null) {
                string[] ids = {};
                for (uint r = 0; r < references.get_length (); r++) {
                    ids += string_member (references.get_object_element (r), "identifier");
                }
                alert.references = ids;
            }

            alerts.add (alert);
        }

        return alerts;
    }
}
