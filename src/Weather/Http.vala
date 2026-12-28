/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

namespace Weather {
    public delegate void Work ();

    /* Runs on a thread of its own, and returns to the main loop when done */
    public async void in_thread (owned Work work) {
        SourceFunc resume = in_thread.callback;
        new Thread<bool> ("weather", () => {
            work ();
            Idle.add ((owned) resume, Priority.DEFAULT);
            return true;
        });
        yield;
    }
}

namespace Weather.Http {
    private Soup.Session? session = null;

    // NWS and MET Norway require clients to identify themselves. Nothing about the user or machine goes in.
    public string contact_info () {
        var name = (Environment.get_os_info (OsInfoKey.NAME) ?? "Linux").replace (" ", "");
        var version = Environment.get_os_info (OsInfoKey.VERSION_ID) ?? "";
        var home = Environment.get_os_info (OsInfoKey.HOME_URL) ?? "https://oculusdesktop.com";

        return "%s%s; %s".printf (name, version == "" ? "" : "/" + version, home);
    }

    public string user_agent () {
        var name = (Environment.get_os_info (OsInfoKey.NAME) ?? "Linux").replace (" ", "");
        var version = Environment.get_os_info (OsInfoKey.VERSION_ID) ?? "";
        var home = Environment.get_os_info (OsInfoKey.HOME_URL) ?? "https://oculusdesktop.com";

        return "%s%s (com.oculusdesktop.panel.weather; %s)".printf (name, version == "" ? "" : "/" + version, home);
    }

    public async Bytes get_bytes (string url, Cancellable? cancellable) throws Error {
        if (session == null) {
            session = new Soup.Session () {
                user_agent = user_agent (),
                timeout = 30
            };
        }

        var message = new Soup.Message ("GET", url);
        if (message == null) {
            throw new IOError.INVALID_ARGUMENT ("Bad address");
        }

        var bytes = yield session.send_and_read_async (message, Priority.DEFAULT, cancellable);
        if (message.status_code != Soup.Status.OK) {
            // The address carries the user's position, so only the host is logged
            throw new IOError.FAILED ("%s answered %u".printf (message.uri.get_host (), message.status_code));
        }

        return bytes;
    }

    public async string get_text (string url, Cancellable? cancellable) throws Error {
        var bytes = yield get_bytes (url, cancellable);
        var builder = new StringBuilder ();
        builder.append_len ((string) bytes.get_data (), (ssize_t) bytes.get_size ());

        return builder.str;
    }

    // Addresses need a decimal point whatever the locale says
    public string number (double value, string format = "%.2f") {
        var buffer = new char[double.DTOSTR_BUF_SIZE];
        return value.format (buffer, format);
    }
}
