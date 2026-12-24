/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Remembers which warnings were announced, so each is announced once, across restarts too.
public class Weather.AlertTracker : Object {
    public class Announcement : Object {
        public string key;
        public Alert alert;
    }

    private class Entry : Object {
        public int rank;
        public string[] ids;
    }

    public string? path { get; construct; }

    private Gee.HashMap<string, Entry> entries = new Gee.HashMap<string, Entry> ();

    public AlertTracker (string? path) {
        Object (path: path);
    }

    construct {
        load ();
    }

    /**
     * @param active the result of Alert.active () for a successful request
     * @param announce warnings to notify about
     * @param withdraw keys of notifications to take down
     */
    public void update (Gee.List<Alert> active, out Gee.ArrayList<Announcement> announce, out string[] withdraw) {
        announce = new Gee.ArrayList<Announcement> ();
        string[] gone = {};
        var seen = new Gee.HashSet<string> ();

        foreach (var alert in active) {
            var key = key_for (alert);
            var entry = entries[key];

            if (entry != null) {
                seen.add (key);
                if (!(alert.id in entry.ids)) {
                    var ids = entry.ids;
                    ids += alert.id;
                    entry.ids = ids;
                }
            }

            if (alert.is_critical () && (entry == null || alert.rank () > entry.rank)) {
                if (entry == null) {
                    entry = new Entry () {
                        ids = { alert.id }
                    };
                    entries[key] = entry;
                    seen.add (key);
                }

                entry.rank = alert.rank ();
                announce.add (new Announcement () {
                    key = key,
                    alert = alert
                });
            }
        }

        foreach (var key in entries.keys.to_array ()) {
            if (!seen.contains (key)) {
                entries.unset (key);
                gone += key;
            }
        }

        withdraw = gone;
        save ();
    }

    public string key_for (Alert alert) {
        if (alert.vtec_key != "") {
            return alert.vtec_key;
        }

        // Without VTEC an update is linked to what it replaces through its references
        foreach (var item in entries.entries) {
            foreach (unowned var id in item.value.ids) {
                if (id == alert.id || id in alert.references) {
                    return item.key;
                }
            }
        }

        return alert.id;
    }

    private void load () {
        if (path == null) {
            return;
        }

        var file = new KeyFile ();
        try {
            file.load_from_file (path, KeyFileFlags.NONE);
            foreach (unowned var group in file.get_groups ()) {
                entries[group] = new Entry () {
                    rank = file.get_integer (group, "rank"),
                    ids = file.get_string_list (group, "ids")
                };
            }
        } catch (FileError.NOENT e) {
            // Nothing announced yet
        } catch (Error e) {
            warning ("Could not read %s: %s", path, e.message);
        }
    }

    private void save () {
        if (path == null) {
            return;
        }

        var file = new KeyFile ();
        foreach (var item in entries.entries) {
            file.set_integer (item.key, "rank", item.value.rank);
            file.set_string_list (item.key, "ids", item.value.ids);
        }

        try {
            DirUtils.create_with_parents (Path.get_dirname (path), 0700);
            file.save_to_file (path);
        } catch (Error e) {
            warning ("Could not write %s: %s", path, e.message);
        }
    }
}
