/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

public class Weather.Alert : Object {
    public string id = "";
    public string event = "";
    public string severity = "";
    public string urgency = "";
    public string status = "";
    public string message_type = "";
    public string headline = "";
    public string description = "";
    public string instruction = "";
    public string area = "";
    public string sender = "";
    public DateTime? sent = null;
    public DateTime? expires = null;
    public DateTime? ends = null;
    public string[] references = {};

    // Office, phenomenon, significance and number: the same for every update of one warning
    public string vtec_key = "";
    private string vtec_action = "";

    // "/O.NEW.KCHS.FF.W.0025.000000T0000Z-261224T0800Z/"
    public void set_vtec (string vtec) {
        var parts = vtec.split (".");
        if (parts.length < 6) {
            return;
        }

        vtec_action = parts[1];
        vtec_key = "%s.%s.%s.%s".printf (parts[2], parts[3], parts[4], parts[5]);
    }

    public bool is_active (DateTime now) {
        if (status != "Actual" || message_type == "Cancel" || vtec_action == "CAN" || vtec_action == "EXP") {
            return false;
        }

        // "expires" is when the message is replaced; "ends" is when the hazard is over
        var until = ends ?? expires;
        return until == null || until.compare (now) > 0;
    }

    // Tornado, severe thunderstorm and flash flood warnings; not watches
    public bool is_critical () {
        return status == "Actual" && (severity == "Extreme" || (severity == "Severe" && urgency == "Immediate"));
    }

    public int rank () {
        int result;
        switch (severity) {
            case "Extreme": result = 40; break;
            case "Severe": result = 30; break;
            case "Moderate": result = 20; break;
            case "Minor": result = 10; break;
            default: result = 0; break;
        }

        if (urgency == "Immediate") {
            result += 5;
        }

        return result;
    }

    public string icon_name () {
        var name = event.down ();
        if (name.contains ("tornado")) {
            return "weather-storm-tornado-symbolic";
        } else if (name.contains ("thunderstorm") || name.contains ("hurricane") || name.contains ("tropical")) {
            return "weather-storm-symbolic";
        } else if (name.contains ("flood") || name.contains ("surge")) {
            return "weather-showers-symbolic";
        } else if (name.contains ("snow") || name.contains ("blizzard") || name.contains ("winter")
            || name.contains ("ice") || name.contains ("freez")) {
            return "weather-snow-symbolic";
        } else if (name.contains ("wind") || name.contains ("gale")) {
            return "weather-windy-symbolic";
        } else if (name.contains ("fog")) {
            return "weather-fog-symbolic";
        }

        return "weather-severe-alert-symbolic";
    }

    /**
     * The alerts in force, one per warning (the newest message), most severe first.
     */
    public static Gee.ArrayList<Alert> active (Gee.Collection<Alert> alerts, DateTime now) {
        var newest = new Gee.HashMap<string, Alert> ();
        foreach (var alert in alerts) {
            var key = alert.vtec_key != "" ? alert.vtec_key : alert.id;
            var other = newest[key];
            if (other == null || (alert.sent != null && other.sent != null && alert.sent.compare (other.sent) > 0)) {
                newest[key] = alert;
            }
        }

        var result = new Gee.ArrayList<Alert> ();
        foreach (var alert in newest.values) {
            if (alert.is_active (now)) {
                result.add (alert);
            }
        }

        result.sort ((a, b) => {
            var order = b.rank () - a.rank ();
            return order != 0 ? order : strcmp (a.event, b.event);
        });

        return result;
    }
}
