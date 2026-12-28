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

/* A tracker that has seen nothing, keeping nothing on disk */
private Weather.AlertTracker? tracker = null;

private void tracker_up (void* fixture) {
    tracker = new Weather.AlertTracker (null);
}

private void tracker_down (void* fixture) {
    tracker = null;
}

/* Where a tracker keeps what it announced, removed afterwards */
private string? state_path = null;

private void state_up (void* fixture) {
    state_path = Path.build_filename (Environment.get_tmp_dir (), "weather-test-%u.ini".printf (Random.next_int ()));
}

private void state_down (void* fixture) {
    // GLib also calls this for a case that a filtered run leaves out, which was never set up
    if (state_path == null) {
        return;
    }

    FileUtils.remove (state_path);
    state_path = null;
}

private void test_tornado_once () {
    var warning = alert ("a", "Tornado Warning", "Extreme", "Immediate", "/O.NEW.KOUN.TO.W.0001.x-y/");
    int announced, withdrawn;

    run (tracker, { warning }, out announced, out withdrawn);
    assert_cmpint (announced, CompareOperator.EQ, 1);
    run (tracker, { warning }, out announced, out withdrawn);
    assert_cmpint (announced, CompareOperator.EQ, 0);
    assert_cmpint (withdrawn, CompareOperator.EQ, 0);

    // An update of the same warning does not repeat it
    var update = alert ("b", "Tornado Warning", "Extreme", "Immediate", "/O.CON.KOUN.TO.W.0001.x-y/");
    run (tracker, { update }, out announced, out withdrawn);
    assert_cmpint (announced, CompareOperator.EQ, 0);
    assert_cmpint (withdrawn, CompareOperator.EQ, 0);

    // Cancelled: taken down
    var cancel = alert ("c", "Tornado Warning", "Extreme", "Immediate", "/O.CAN.KOUN.TO.W.0001.x-y/");
    cancel.sent = new DateTime.utc (2026, 1, 1, 12, 30, 0);
    run (tracker, { cancel }, out announced, out withdrawn);
    assert_cmpint (announced, CompareOperator.EQ, 0);
    assert_cmpint (withdrawn, CompareOperator.EQ, 1);
}

private void test_quiet () {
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
    assert_cmpint (announced, CompareOperator.EQ, 0);
}

private void test_escalation_and_references () {
    int announced, withdrawn;

    run (tracker, { alert ("1", "Flood", "Severe", "Immediate") }, out announced, out withdrawn);
    assert_cmpint (announced, CompareOperator.EQ, 1);

    var update = alert ("2", "Flood", "Severe", "Immediate");
    update.references = { "1" };
    run (tracker, { update }, out announced, out withdrawn);
    assert_cmpint (announced, CompareOperator.EQ, 0);
    assert_cmpint (withdrawn, CompareOperator.EQ, 0);

    var worse = alert ("3", "Flood", "Extreme", "Immediate");
    worse.references = { "2" };
    run (tracker, { worse }, out announced, out withdrawn);
    assert_cmpint (announced, CompareOperator.EQ, 1);
}

/* A tracker that has read what an earlier one left */
private Weather.AlertTracker reading (string path) {
    var tracker = new Weather.AlertTracker (path);
    var done = false;
    tracker.load.begin ((obj, result) => done = true);
    while (!done) {
        MainContext.default ().iteration (true);
    }

    return tracker;
}

private void written (Weather.AlertTracker tracker) {
    while (tracker.saving) {
        MainContext.default ().iteration (true);
    }
}

private void test_persisted () {
    unowned var path = state_path;
    int announced, withdrawn;
    var warning = alert ("a", "Tornado Warning", "Extreme", "Immediate", "/O.NEW.KOUN.TO.W.0002.x-y/");

    var first = reading (path);
    run (first, { warning }, out announced, out withdrawn);
    assert_cmpint (announced, CompareOperator.EQ, 1);
    written (first);
    var second = reading (path);
    run (second, { warning }, out announced, out withdrawn);
    assert_cmpint (announced, CompareOperator.EQ, 0);
    written (second);
}

private void test_units () {
    var us = Weather.Units.resolve ("en_US.UTF-8", "default", "default");
    assert_cmpstr (us.temperature (0), CompareOperator.EQ, "32°");
    assert_cmpstr (us.speed, CompareOperator.EQ, "mph");
    var de = Weather.Units.resolve ("de_DE.UTF-8", "default", "default");
    assert_cmpstr (de.temperature (0), CompareOperator.EQ, "0°");
    assert_cmpstr (de.speed, CompareOperator.EQ, "kph");
    var gb = Weather.Units.resolve ("en_GB.UTF-8", "default", "default");
    assert_false (gb.fahrenheit);
    assert_cmpstr (gb.speed, CompareOperator.EQ, "mph");
    var chosen = Weather.Units.resolve ("en_US.UTF-8", "centigrade", "ms");
    assert_false (chosen.fahrenheit);
    assert_cmpstr (chosen.speed, CompareOperator.EQ, "ms");
    assert_cmpstr (de.temperature (-0.2), CompareOperator.EQ, "0°");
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
        assert_cmpstr (point.city, CompareOperator.EQ, "Oklahoma City, OK");
        assert_nonnull (point.sunrise);
        assert_cmpint (Weather.NwsParser.parse_stations (sample ("stations.json")).length, CompareOperator.EQ, 3);

        var then = new DateTime.from_iso8601 ("2026-12-23T22:30:00-06:00", null);
        var hours = Weather.NwsParser.parse_hourly (sample ("hourly.json"), then);
        assert_cmpint (hours.size, CompareOperator.EQ, 24);
        assert_cmpfloat (hours[0].temperature, CompareOperator.EQ, -3);
        assert_cmpfloat (hours[0].wind, CompareOperator.EQ, 13);
        assert_cmpstr (hours[0].icon, CompareOperator.EQ, "weather-clear-night-symbolic");

        var days = Weather.NwsParser.parse_daily (sample ("forecast.json"));
        assert_cmpint (days.size, CompareOperator.GE, 7);
        assert_true (days[0].high.is_nan ());
        assert_cmpfloat (days[0].low, CompareOperator.EQ, -6);
        assert_false (days[1].high.is_nan ());
        assert_false (days[1].low.is_nan ());

        var current = Weather.NwsParser.parse_observation (sample ("obs.json"), then);
        assert_nonnull (current);
        assert_cmpfloat (current.temperature, CompareOperator.EQ, -4);
        assert_true (current.humidity.is_nan ());

        var alerts = Weather.NwsParser.parse_alerts (sample ("alerts.json"));
        assert_cmpint (alerts.size, CompareOperator.EQ, 1);
        assert_cmpstr (alerts[0].vtec_key, CompareOperator.EQ, "KCHS.FF.W.0025");
        assert_true (alerts[0].is_critical ());
        assert_cmpint (alerts[0].references.length, CompareOperator.EQ, 1);
    } catch (Error e) {
        error (e.message);
    }
}

public int main (string[] args) {
    Test.init (ref args);
    var alerts = new TestSuite ("alerts");
    alerts.add (new TestCase ("tornado-once", tracker_up, (fixture) => test_tornado_once (), tracker_down));
    alerts.add (new TestCase ("quiet", tracker_up, (fixture) => test_quiet (), tracker_down));
    alerts.add (new TestCase ("escalation", tracker_up, (fixture) => test_escalation_and_references (), tracker_down));
    alerts.add (new TestCase ("persisted", state_up, (fixture) => test_persisted (), state_down));
    TestSuite.get_root ().add_suite ((owned) alerts);
    Test.add_func ("/weather/units", test_units);
    Test.add_func ("/weather/nws-samples", test_samples);
    return Test.run ();
}
