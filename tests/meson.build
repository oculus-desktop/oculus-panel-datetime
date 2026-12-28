# Built only for `meson test`; the sources are those of the two modules, listed in the top meson.build

# The panel's own schemas, for the memory settings backend
test_schemas = custom_target('test-schemas',
    input: [
        meson.project_source_root() / 'data' / 'datetime.gschema.xml',
        meson.project_source_root() / 'data' / 'com.oculusdesktop.panel.weather.gschema.xml',
    ],
    output: 'gschemas.compiled',
    command: [find_program('sh'), '-c', 'out="$0"; cp "$@" "$out" && glib-compile-schemas "$out"',
              '@OUTDIR@', '@INPUT@'],
    build_by_default: false,
)

test_env = environment()
test_env.set('GSETTINGS_BACKEND', 'memory')
# Only the X server the run was given: never a Wayland desktop that happens to be around
test_env.set('GDK_BACKEND', 'x11')
test_env.set('GSETTINGS_SCHEMA_DIR', meson.current_build_dir())
# Never the machine's own services
test_env.set('DBUS_SYSTEM_BUS_ADDRESS', 'unix:path=/nonexistent')

weather_ui_test = executable(
    'test-weather-ui',
    'weather-ui-test.vala',
    'Stall.vala',
    config_file,
    weather_model_sources,
    weather_ui_sources,
    dependencies: weather_deps + [meson.get_compiler('vala').find_library('posix')],
    build_by_default: false,
)
weather_ui_env = test_env
weather_ui_env.set('RADAR_APP', radar_app.full_path())
test('weather-ui', weather_ui_test, env: weather_ui_env, depends: [test_schemas, radar_app], timeout: 120)

clock_test = executable(
    'test-clock',
    'clock-test.vala',
    'Stall.vala',
    gresource,
    config_file,
    datetime_sources,
    dependencies: datetime_deps + [math_dep],
    build_by_default: false,
)
test('clock', clock_test, env: test_env, depends: test_schemas, timeout: 120)

calendar_model_test = executable(
    'test-calendar-model',
    'calendar-model-test.vala',
    'Stall.vala',
    gresource,
    config_file,
    datetime_sources,
    dependencies: datetime_deps + [math_dep],
    build_by_default: false,
)
test('calendar-model', calendar_model_test, env: test_env, depends: test_schemas)

weather_async_test = executable(
    'test-weather-async',
    'weather-async-test.vala',
    'Stall.vala',
    config_file,
    weather_model_sources,
    weather_ui_sources,
    dependencies: weather_deps + [meson.get_compiler('vala').find_library('posix')],
    build_by_default: false,
)
test('weather-async', weather_async_test, env: test_env, depends: test_schemas, timeout: 120)
