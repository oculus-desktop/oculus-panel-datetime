/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// What both providers produce. Missing numbers are NaN.
public class Weather.Conditions : Object {
    public double temperature = double.NAN;
    public double feels_like = double.NAN;
    public double humidity = double.NAN;
    public double wind = double.NAN;
    public string wind_direction = "";
    public string summary = "";
    public string icon = "weather-severe-alert-symbolic";
}

public class Weather.Hour : Object {
    public DateTime time;
    public double temperature = double.NAN;
    public double humidity = double.NAN;
    public double wind = double.NAN;
    public string wind_direction = "";
    public string summary = "";
    public string icon = "";
}

public class Weather.Day : Object {
    public DateTime date;
    public double high = double.NAN;
    public double low = double.NAN;
    public string summary = "";
    public string icon = "";
}

public class Weather.Report : Object {
    public string place = "";
    public Conditions current = new Conditions ();
    public Gee.ArrayList<Hour> hours = new Gee.ArrayList<Hour> ();
    public Gee.ArrayList<Day> days = new Gee.ArrayList<Day> ();
    public DateTime? sunrise = null;
    public DateTime? sunset = null;
    public string attribution = "";
    public DateTime fetched = new DateTime.now_utc ();
}
