/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Everything is kept in °C and km/h internally and converted only for display.
public class Weather.Units : Object {
    public bool fahrenheit { get; set; default = false; }
    public string speed { get; set; default = "kph"; }

    private const string[] FAHRENHEIT_TERRITORIES = {
        "US", "BS", "BZ", "KY", "PW", "FM", "MH", "LR", "PR", "GU", "VI", "AS", "MP"
    };
    private const string[] MPH_TERRITORIES = {
        "US", "GB", "LR", "MM", "BS", "BZ", "KY", "PR", "GU", "VI", "AS", "MP"
    };

    /**
     * @param measurement_locale the LC_MEASUREMENT locale, which the Formats setting controls
     * @param temperature_setting org.gnome.GWeather4 temperature-unit
     * @param speed_setting org.gnome.GWeather4 speed-unit
     */
    public static Units resolve (string? measurement_locale, string temperature_setting, string speed_setting) {
        var territory = territory_of (measurement_locale);
        var units = new Units ();

        switch (temperature_setting) {
            case "fahrenheit":
                units.fahrenheit = true;
                break;
            case "centigrade":
            case "kelvin":
                units.fahrenheit = false;
                break;
            default:
                units.fahrenheit = territory in FAHRENHEIT_TERRITORIES;
                break;
        }

        if (speed_setting == "default" || speed_setting == "invalid") {
            units.speed = territory in MPH_TERRITORIES ? "mph" : "kph";
        } else {
            units.speed = speed_setting;
        }

        return units;
    }

    private static string territory_of (string? locale) {
        if (locale == null) {
            return "";
        }

        var start = locale.index_of_char ('_');
        if (start < 0 || locale.length < start + 3) {
            return "";
        }

        return locale.substring (start + 1, 2);
    }

    public string temperature (double celsius) {
        if (celsius.is_nan ()) {
            return "–";
        }

        var value = fahrenheit ? celsius * 9.0 / 5.0 + 32.0 : celsius;
        var rounded = (int) Math.round (value);
        return "%d°".printf (rounded);
    }

    public string wind (double kmh) {
        if (kmh.is_nan ()) {
            return "–";
        }

        switch (speed) {
            case "mph":
                return _("%d mph").printf ((int) Math.round (kmh / 1.609344));
            case "ms":
                return _("%d m/s").printf ((int) Math.round (kmh / 3.6));
            case "knots":
                return _("%d kn").printf ((int) Math.round (kmh / 1.852));
            case "bft":
                return _("Beaufort %d").printf ((int) Math.round (Math.pow (kmh / 3.01, 2.0 / 3.0)));
            default:
                return _("%d km/h").printf ((int) Math.round (kmh));
        }
    }
}
