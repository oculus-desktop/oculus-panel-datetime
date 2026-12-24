/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * The last hour of NWS radar over a USGS map. Both are Web Mercator, so they line up
 * pixel for pixel. Nothing is requested unless this widget is on screen.
 */
public class Weather.RadarView : Gtk.Box {
    private const int WIDTH = 340;
    private const int HEIGHT = 300;
    private const int TILE_SIZE = 256;
    private const double ORIGIN = 20037508.342789244;
    private const int MIN_ZOOM = 5;
    private const int MAX_ZOOM = 9;
    private const int FRAMES = 7;
    private const int64 MAX_AGE = 5 * TimeSpan.MINUTE;
    // The service's guidance: do not retry a failure for a minute
    private const int64 RETRY_AFTER = TimeSpan.MINUTE;

    private class Tile {
        public Gdk.Pixbuf pixbuf;
        public double x;
        public double y;
    }

    private class Frame {
        public Gdk.Pixbuf pixbuf;
        public DateTime time;
    }

    private Gtk.DrawingArea area;
    private Gtk.Label time_label;
    private Gtk.Button play_button;
    private Gee.ArrayList<Tile> tiles = new Gee.ArrayList<Tile> ();
    private Gee.ArrayList<Frame> frames = new Gee.ArrayList<Frame> ();
    private Cancellable cancellable = new Cancellable ();
    private double latitude = 0;
    private double longitude = 0;
    private int zoom = 7;
    private int current = 0;
    private int hold = 0;
    private bool playing = true;
    private uint timer = 0;
    private int64 loaded_at = 0;
    private int64 failed_at = 0;

    construct {
        orientation = Gtk.Orientation.VERTICAL;
        spacing = 6;
        margin_start = margin_end = 6;
        margin_bottom = 6;

        area = new Gtk.DrawingArea () {
            content_width = WIDTH,
            content_height = HEIGHT,
            halign = Gtk.Align.CENTER,
            overflow = Gtk.Overflow.HIDDEN
        };
        area.add_css_class (Granite.CssClass.CARD);
        area.set_draw_func (draw);

        play_button = new Gtk.Button.from_icon_name ("media-playback-pause-symbolic") {
            tooltip_text = _("Pause")
        };
        play_button.clicked.connect (() => {
            playing = !playing;
            play_button.icon_name = playing ? "media-playback-pause-symbolic" : "media-playback-start-symbolic";
            play_button.tooltip_text = playing ? _("Pause") : _("Play");
        });

        var out_button = new Gtk.Button.from_icon_name ("zoom-out-symbolic") {
            tooltip_text = _("Zoom out")
        };
        out_button.clicked.connect (() => set_zoom (zoom - 1));

        var in_button = new Gtk.Button.from_icon_name ("zoom-in-symbolic") {
            tooltip_text = _("Zoom in")
        };
        in_button.clicked.connect (() => set_zoom (zoom + 1));

        time_label = new Gtk.Label ("") {
            hexpand = true,
            xalign = 0
        };

        var controls = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
        controls.append (play_button);
        controls.append (time_label);
        controls.append (out_button);
        controls.append (in_button);

        var credit = new Gtk.Label ("NOAA/NWS · USGS") {
            xalign = 0
        };
        credit.add_css_class (Granite.CssClass.DIM);
        credit.add_css_class (Granite.CssClass.SMALL);

        append (area);
        append (controls);
        append (credit);

        map.connect (start);
        unmap.connect (stop);
    }

    public void set_position (double latitude, double longitude) {
        if (this.latitude != latitude || this.longitude != longitude) {
            this.latitude = latitude;
            this.longitude = longitude;
            discard ();
        }
    }

    private void set_zoom (int value) {
        var clamped = value.clamp (MIN_ZOOM, MAX_ZOOM);
        if (clamped != zoom) {
            zoom = clamped;
            failed_at = 0;
            discard ();
            start ();
        }
    }

    private void discard () {
        cancellable.cancel ();
        tiles.clear ();
        frames.clear ();
        current = 0;
        loaded_at = 0;
        area.queue_draw ();
    }

    private void start () {
        if (timer == 0) {
            timer = Timeout.add (500, tick);
        }

        var now = get_monotonic_time ();
        if (now - loaded_at > MAX_AGE && now - failed_at > RETRY_AFTER) {
            cancellable.cancel ();
            cancellable = new Cancellable ();
            load.begin (cancellable);
        }
    }

    private void stop () {
        cancellable.cancel ();
        if (timer != 0) {
            Source.remove (timer);
            timer = 0;
        }
    }

    private bool tick () {
        if (!playing || frames.size == 0) {
            return Source.CONTINUE;
        }

        // Rest on the newest picture before starting over
        if (current >= frames.size - 1 && hold < 3) {
            hold++;
            return Source.CONTINUE;
        }

        hold = 0;
        show_frame ((current + 1) % frames.size);
        return Source.CONTINUE;
    }

    private void show_frame (int index) {
        current = index;
        var settings = new Settings ("org.gnome.desktop.interface");
        var is_12h = settings.get_string ("clock-format").contains ("12h");
        time_label.label = frames[index].time.to_local ().format (
            Granite.DateTime.get_default_time_format (is_12h, false)
        );
        area.queue_draw ();
    }

    private static string region (double lat, double lon) {
        if (lat > 50 && (lon < -129 || lon > 170)) {
            return "alaska";
        } else if (lat < 25 && lon < -150 && lon > -165) {
            return "hawaii";
        } else if (lat < 22 && lon > -72 && lon < -60) {
            return "carib";
        } else if (lon > 140 && lon < 150) {
            return "guam";
        }

        return "conus";
    }

    private async void load (Cancellable current_load) {
        var size = (double) TILE_SIZE * (1 << zoom);
        var radians = latitude * Math.PI / 180.0;
        var left = Math.floor ((longitude + 180.0) / 360.0 * size - WIDTH / 2.0);
        var top = Math.floor (
            (1.0 - Math.log (Math.tan (radians) + 1.0 / Math.cos (radians)) / Math.PI) / 2.0 * size - HEIGHT / 2.0
        );

        time_label.label = _("Loading…");

        try {
            var new_tiles = new Gee.ArrayList<Tile> ();
            for (int y = (int) Math.floor (top / TILE_SIZE); y * TILE_SIZE < top + HEIGHT; y++) {
                for (int x = (int) Math.floor (left / TILE_SIZE); x * TILE_SIZE < left + WIDTH; x++) {
                    var wrapped = (x + (1 << zoom)) % (1 << zoom);
                    new_tiles.add (new Tile () {
                        pixbuf = yield load_tile (wrapped, y, current_load),
                        x = x * TILE_SIZE - left,
                        y = y * TILE_SIZE - top
                    });
                }
            }

            if (current_load.is_cancelled ()) {
                return;
            }

            tiles = new_tiles;
            area.queue_draw ();

            var resolution = 2 * ORIGIN / size;
            var bbox = "%s,%s,%s,%s".printf (
                Http.number (left * resolution - ORIGIN),
                Http.number (ORIGIN - (top + HEIGHT) * resolution),
                Http.number ((left + WIDTH) * resolution - ORIGIN),
                Http.number (ORIGIN - top * resolution)
            );
            var area_name = region (latitude, longitude);
            var service = "https://opengeo.ncep.noaa.gov/geoserver/%s/%s_bref_qcd/ows?service=WMS&version=1.3.0".printf (
                area_name, area_name
            );

            var capabilities = yield Http.get_text (service + "&request=GetCapabilities", current_load);
            var new_frames = new Gee.ArrayList<Frame> ();
            foreach (unowned var stamp in frame_times (capabilities)) {
                var url = "%s&request=GetMap&layers=%s_bref_qcd&styles=&crs=EPSG:3857&bbox=%s&width=%d&height=%d".printf (
                    service, area_name, bbox, WIDTH, HEIGHT
                );
                var bytes = yield Http.get_bytes (
                    url + "&format=image/png&transparent=true&time=" + stamp, current_load
                );
                new_frames.add (new Frame () {
                    pixbuf = new Gdk.Pixbuf.from_stream (new MemoryInputStream.from_bytes (bytes)),
                    time = new DateTime.from_iso8601 (stamp, null)
                });
            }

            if (current_load.is_cancelled ()) {
                return;
            }

            if (new_frames.size == 0) {
                throw new IOError.FAILED ("No radar pictures listed");
            }

            frames = new_frames;
            loaded_at = get_monotonic_time ();
            hold = 0;
            show_frame (frames.size - 1);
        } catch (IOError.CANCELLED e) {
            return;
        } catch (Error e) {
            warning ("Could not load the radar: %s", e.message);
            failed_at = get_monotonic_time ();
            time_label.label = _("Radar is not available");
        }
    }

    // Frames about ten minutes apart over the last hour, oldest first
    private static string[] frame_times (string capabilities) {
        string[] result = {};
        var start = capabilities.index_of ("<Dimension name=\"time\"");
        if (start < 0) {
            return result;
        }

        start = capabilities.index_of_char ('>', start) + 1;
        var end = capabilities.index_of_char ('<', start);
        var stamps = capabilities.substring (start, end - start).strip ().split (",");
        if (stamps.length == 0) {
            return result;
        }

        var latest = new DateTime.from_iso8601 (stamps[stamps.length - 1], null);
        if (latest == null) {
            return result;
        }

        var index = stamps.length - 1;
        for (int step = 0; step < FRAMES && index >= 0; step++) {
            var wanted = latest.add_minutes (-10 * step);
            while (index > 0) {
                var time = new DateTime.from_iso8601 (stamps[index], null);
                if (time == null || time.compare (wanted) <= 0) {
                    break;
                }
                index--;
            }

            string[] earlier = { stamps[index] };
            foreach (unowned var stamp in result) {
                earlier += stamp;
            }
            result = earlier;
            index--;
        }

        return result;
    }

    private async Gdk.Pixbuf load_tile (int x, int y, Cancellable current_load) throws Error {
        var file = File.new_build_filename (
            Environment.get_user_cache_dir (), WeatherService.APP_ID, "tiles", "%d-%d-%d.jpg".printf (zoom, x, y)
        );

        if (file.query_exists ()) {
            try {
                return new Gdk.Pixbuf.from_file (file.get_path ());
            } catch (Error e) {
                debug ("Discarding a damaged map tile: %s", e.message);
            }
        }

        var bytes = yield Http.get_bytes (
            "https://basemap.nationalmap.gov/arcgis/rest/services/USGSTopo/MapServer/tile/%d/%d/%d".printf (zoom, y, x),
            current_load
        );
        var pixbuf = new Gdk.Pixbuf.from_stream (new MemoryInputStream.from_bytes (bytes));

        try {
            DirUtils.create_with_parents (file.get_parent ().get_path (), 0700);
            yield file.replace_contents_bytes_async (bytes, null, false, FileCreateFlags.PRIVATE, null, null);
        } catch (Error e) {
            debug ("Could not keep a map tile: %s", e.message);
        }

        return pixbuf;
    }

    private void draw (Gtk.DrawingArea widget, Cairo.Context context, int width, int height) {
        foreach (var tile in tiles) {
            Gdk.cairo_set_source_pixbuf (context, tile.pixbuf, tile.x, tile.y);
            context.paint ();
        }

        if (frames.size > 0) {
            Gdk.cairo_set_source_pixbuf (context, frames[current].pixbuf, 0, 0);
            context.paint_with_alpha (0.75);
        }

        if (tiles.size > 0) {
            // The place the map is centred on
            context.arc (WIDTH / 2.0, HEIGHT / 2.0, 5, 0, 2 * Math.PI);
            context.set_source_rgb (1, 1, 1);
            context.fill_preserve ();
            context.set_source_rgb (0.05, 0.2, 0.55);
            context.set_line_width (2);
            context.stroke ();
        }
    }
}
