/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

private Weather.Alert alert (string id, string event, string severity, string urgency, string vtec = "") {
    var result = new Weather.Alert () {
        id = id,
        event = event,
        severity = severity,
        urgency = urgency,
        status = "Actual",
        message_type = "Alert",
        sent = new DateTime.utc (2026, 1, 1, 12, 0, 0),
        expires = new DateTime.utc (2026, 1, 1, 14, 0, 0)
    };
    if (vtec != "") {
        result.set_vtec (vtec);
    }

    return result;
}

private DateTime now () {
    return new DateTime.utc (2026, 1, 1, 13, 0, 0);
}

private void run (Weather.AlertTracker tracker, Weather.Alert[] alerts, out int announced, out int withdrawn) {
    var list = new Gee.ArrayList<Weather.Alert> ();
    foreach (var item in alerts) {
        list.add (item);
    }

    Gee.ArrayList<Weather.AlertTracker.Announcement> announce;
    string[] withdraw;
    tracker.update (Weather.Alert.active (list, now ()), out announce, out withdraw);
    announced = announce.size;
    withdrawn = withdraw.length;
}

private void test_tornado_once () {
    var tracker = new Weather.AlertTracker (null);
    var warning = alert ("a", "Tornado Warning", "Extreme", "Immediate", "/O.NEW.KOUN.TO.W.0001.x-y/");
    int announced, withdrawn;

    run (tracker, { warning }, out announced, out withdrawn);
    assert (announced == 1);
    run (tracker, { warning }, out announced, out withdrawn);
    assert (announced == 0 && withdrawn == 0);

    // An update of the same warning does not repeat it
    var update = alert ("b", "Tornado Warning", "Extreme", "Immediate", "/O.CON.KOUN.TO.W.0001.x-y/");
    run (tracker, { update }, out announced, out withdrawn);
    assert (announced == 0 && withdrawn == 0);

    // Cancelled: taken down
    var cancel = alert ("c", "Tornado Warning", "Extreme", "Immediate", "/O.CAN.KOUN.TO.W.0001.x-y/");
    cancel.sent = new DateTime.utc (2026, 1, 1, 12, 30, 0);
    run (tracker, { cancel }, out announced, out withdrawn);
    assert (announced == 0 && withdrawn == 1);
}

private void test_quiet () {
    var tracker = new Weather.AlertTracker (null);
    int announced, withdrawn;

    var watch = alert ("w", "Tornado Watch", "Extreme", "Future");
    watch.severity = "Severe";
    var test = alert ("t", "Tornado Warning", "Extreme", "Immediate");
    test.status = "Test";
    var exercise = alert ("e", "Tornado Warning", "Extreme", "Immediate");
    exercise.status = "Exercise";
    var over = alert ("o", "Tornado Warning", "Extreme", "Immediate");
    over.expires = new DateTime.utc (2026, 1, 1, 12, 30, 0);

    run (tracker, { watch, test, exercise, over }, out announced, out withdrawn);
    assert (announced == 0);
}

private void test_escalation_and_references () {
    var tracker = new Weather.AlertTracker (null);
    int announced, withdrawn;

    run (tracker, { alert ("1", "Flood", "Severe", "Immediate") }, out announced, out withdrawn);
    assert (announced == 1);

    var update = alert ("2", "Flood", "Severe", "Immediate");
    update.references = { "1" };
    run (tracker, { update }, out announced, out withdrawn);
    assert (announced == 0 && withdrawn == 0);

    var worse = alert ("3", "Flood", "Extreme", "Immediate");
    worse.references = { "2" };
    run (tracker, { worse }, out announced, out withdrawn);
    assert (announced == 1);
}

private void test_persisted () {
    var path = Path.build_filename (Environment.get_tmp_dir (), "weather-test-%u.ini".printf (Random.next_int ()));
    int announced, withdrawn;
    var warning = alert ("a", "Tornado Warning", "Extreme", "Immediate", "/O.NEW.KOUN.TO.W.0002.x-y/");

    run (new Weather.AlertTracker (path), { warning }, out announced, out withdrawn);
    assert (announced == 1);
    run (new Weather.AlertTracker (path), { warning }, out announced, out withdrawn);
    assert (announced == 0);
    FileUtils.remove (path);
}

private void test_units () {
    var us = Weather.Units.resolve ("en_US.UTF-8", "default", "default");
    assert (us.temperature (0) == "32°" && us.speed == "mph");
    var de = Weather.Units.resolve ("de_DE.UTF-8", "default", "default");
    assert (de.temperature (0) == "0°" && de.speed == "kph");
    var gb = Weather.Units.resolve ("en_GB.UTF-8", "default", "default");
    assert (!gb.fahrenheit && gb.speed == "mph");
    var chosen = Weather.Units.resolve ("en_US.UTF-8", "centigrade", "ms");
    assert (!chosen.fahrenheit && chosen.speed == "ms");
    assert (de.temperature (-0.2) == "0°");
}

private string sample (string name) {
    string data;
    try {
        FileUtils.get_contents (Path.build_filename (Environment.get_variable ("SAMPLES"), name), out data);
    } catch (Error e) {
        error (e.message);
    }

    return data;
}

private void test_samples () {
    try {
        var point = Weather.NwsParser.parse_point (sample ("points.json"));
        assert (point.city == "Oklahoma City, OK" && point.sunrise != null);
        assert (Weather.NwsParser.parse_stations (sample ("stations.json")).length == 3);

        var then = new DateTime.from_iso8601 ("2026-12-23T22:30:00-06:00", null);
        var hours = Weather.NwsParser.parse_hourly (sample ("hourly.json"), then);
        assert (hours.size == 24 && hours[0].temperature == -3 && hours[0].wind == 13);
        assert (hours[0].icon == "weather-clear-night-symbolic");

        var days = Weather.NwsParser.parse_daily (sample ("forecast.json"));
        assert (days.size >= 7 && days[0].high.is_nan () && days[0].low == -6);
        assert (!days[1].high.is_nan () && !days[1].low.is_nan ());

        var current = Weather.NwsParser.parse_observation (sample ("obs.json"), then);
        assert (current != null && current.temperature == -4 && current.humidity.is_nan ());

        var alerts = Weather.NwsParser.parse_alerts (sample ("alerts.json"));
        assert (alerts.size == 1 && alerts[0].vtec_key == "KCHS.FF.W.0025" && alerts[0].is_critical ());
        assert (alerts[0].references.length == 1);
    } catch (Error e) {
        error (e.message);
    }
}

public int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/weather/alerts/tornado-once", test_tornado_once);
    Test.add_func ("/weather/alerts/quiet", test_quiet);
    Test.add_func ("/weather/alerts/escalation", test_escalation_and_references);
    Test.add_func ("/weather/alerts/persisted", test_persisted);
    Test.add_func ("/weather/units", test_units);
    Test.add_func ("/weather/nws-samples", test_samples);
    return Test.run ();
}
