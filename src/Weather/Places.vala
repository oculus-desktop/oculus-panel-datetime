/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * libgweather's list of places. Loading it and searching it take long enough to be seen, so both calls block and
 * belong on a thread.
 */
public interface Weather.Places : Object {
    public abstract GWeather.Location? nearest (double latitude, double longitude);
    public abstract GWeather.Location? restore (Variant stored);
}

public class Weather.GWeatherPlaces : Object, Places {
    public GWeather.Location? nearest (double latitude, double longitude) {
        var world = GWeather.Location.get_world ();
        return world == null ? null : world.find_nearest_city (latitude, longitude);
    }

    public GWeather.Location? restore (Variant stored) {
        var world = GWeather.Location.get_world ();
        return world == null ? null : world.deserialize (stored);
    }
}
