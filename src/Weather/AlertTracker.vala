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
    // Whether what was last announced is still on its way to the disk
    public bool saving { get; private set; default = false; }
    private bool changed_since = false;

    private Gee.HashMap<string, Entry> entries = new Gee.HashMap<string, Entry> ();

    public AlertTracker (string? path) {
        Object (path: path);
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
        save.begin ();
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

    /* Reads what was announced before. To be done before the first update. */
    public async void load () {
        if (path == null) {
            return;
        }

        var file = new KeyFile ();
        try {
            uint8[] contents;
            yield File.new_for_path (path).load_contents_async (null, out contents, null);
            file.load_from_data ((string) contents, contents.length, KeyFileFlags.NONE);
            foreach (unowned var group in file.get_groups ()) {
                entries[group] = new Entry () {
                    rank = file.get_integer (group, "rank"),
                    ids = file.get_string_list (group, "ids")
                };
            }
        } catch (IOError.NOT_FOUND e) {
            // Nothing announced yet
        } catch (Error e) {
            warning ("Could not read %s: %s", path, e.message);
        }
    }

    // One write at a time: what changes during one is written by the next
    private async void save () {
        if (path == null) {
            return;
        }

        if (saving) {
            changed_since = true;
            return;
        }

        saving = true;
        do {
            changed_since = false;
            var file = new KeyFile ();
            foreach (var item in entries.entries) {
                file.set_integer (item.key, "rank", item.value.rank);
                file.set_string_list (item.key, "ids", item.value.ids);
            }

            try {
                var target = File.new_for_path (path);
                var folder = target.get_parent ().get_path ();
                SourceFunc resume = save.callback;
                new Thread<bool> ("alerts", () => {
                    DirUtils.create_with_parents (folder, 0700);
                    Idle.add ((owned) resume, Priority.DEFAULT);
                    return true;
                });
                yield;
                // Nothing to remember is still written, as a blank line: GIO takes no empty buffer
                var data = file.to_data ();
                yield target.replace_contents_bytes_async (
                    new Bytes ((data == "" ? "\n" : data).data), null, false, FileCreateFlags.NONE, null, null
                );
            } catch (Error e) {
                warning ("Could not write %s: %s", path, e.message);
            }
        } while (changed_since);

        saving = false;
    }
}
