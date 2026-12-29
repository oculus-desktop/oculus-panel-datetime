project(
    'datetime',
    'vala', 'c',
    version: '27.0',
    meson_version: '>= 0.58.0'
)

i18n = import('i18n')
gnome = import('gnome')

gettext_name = 'com.oculusdesktop.panel.' + meson.project_name()

prefix = get_option('prefix')
libdir = prefix / get_option('libdir')

add_global_arguments('-DGETTEXT_PACKAGE="@0@"'.format(gettext_name), language:'c')
add_project_arguments(['--vapidir', meson.current_source_dir() / 'vapi'], language: 'vala')
add_project_arguments('-DG_LOG_DOMAIN="com.oculusdesktop.panel.datetime"', language:'c')

gresource = gnome.compile_resources(
    'gresource',
    'data' / 'datetime.gresource.xml',
    source_dir: 'data'
)

wingpanel_dep = dependency('orbylispanel')
wingpanel_indicatorsdir = wingpanel_dep.get_variable('indicatorsdir', pkgconfig_define: ['libdir', libdir])

libecal_dep = dependency('libecal-2.0', required: false)
if libecal_dep.found()
    libical_dep = dependency('libical-glib')
    add_project_arguments('--define=E_CAL_2_0', language: 'vala')
    add_project_arguments('-DLIBICAL_GLIB_UNSTABLE_API=1', language: 'c')
else
    libecal_dep = dependency('libecal-1.2', version: '>=3.8.0')
    libical_dep = dependency('libical')
    add_project_arguments('--vapidir', meson.current_source_dir() / 'vapi', language: 'vala')
endif

config_data = configuration_data()
config_data.set_quoted('LOCALEDIR', prefix / get_option('localedir'))
config_data.set_quoted('GETTEXT_PACKAGE', gettext_name)
config_file = configure_file(
    input: 'src/Config.vala.in',
    output: '@BASENAME@',
    configuration: config_data
)

datetime_sources = files(
    'src/DateIterator.vala',
    'src/DateRange.vala',
    'src/Indicator.vala',
    'src/Widgets/ComponentRow.vala',
    'src/Widgets/PanelLabel.vala',
    'src/Widgets/calendar/CalendarModel.vala',
    'src/Widgets/calendar/CalendarStore.vala',
    'src/Widgets/calendar/CalendarView.vala',
    'src/Widgets/calendar/Grid.vala',
    'src/Widgets/calendar/GridDay.vala',
    'src/Widgets/calendar/Util.vala',
    'src/Services/TimeManager.vala',
)
datetime_deps = [
    dependency('glib-2.0'),
    dependency('gobject-2.0'),
    dependency('granite-9', version: '>=9.0.0'),
    dependency('gtk4'),
    libecal_dep,
    dependency('libedataserver-1.2'),
    dependency('libadwaita-1'),
    libical_dep,
    wingpanel_dep,
]

shared_module(
    meson.project_name(),
    gresource,
    config_file,
    datetime_sources,
    dependencies: datetime_deps,
    install: true,
    install_dir : wingpanel_indicatorsdir,
)

gee_dep = dependency('gee-0.8')
json_dep = dependency('json-glib-1.0')
math_dep = meson.get_compiler('c').find_library('m', required: false)

# Weather is a second indicator with its own popover, loaded from the same directory
weather_model_sources = files(
    'src/Weather/Alerts.vala',
    'src/Weather/AlertTracker.vala',
    'src/Weather/Model.vala',
    'src/Weather/NwsParser.vala',
    'src/Weather/Units.vala',
)

weather_ui_sources = files(
    'src/Weather/GWeatherProvider.vala',
    'src/Weather/Http.vala',
    'src/Weather/Indicator.vala',
    'src/Weather/Notifier.vala',
    'src/Weather/Places.vala',
    'src/Weather/NwsProvider.vala',
    'src/Weather/PanelWidget.vala',
    'src/Weather/PopoverWidget.vala',
    'src/Weather/RadarView.vala',
    'src/Weather/WeatherService.vala',
)
weather_deps = [
    dependency('glib-2.0'),
    dependency('gobject-2.0'),
    dependency('gio-2.0'),
    dependency('granite-9', version: '>=9.0.0'),
    dependency('gtk4'),
    dependency('gweather4'),
    dependency('libgeoclue-2.0'),
    dependency('libsoup-3.0'),
    gee_dep,
    json_dep,
    math_dep,
    wingpanel_dep,
]

shared_module(
    'weather',
    config_file,
    weather_model_sources,
    weather_ui_sources,
    dependencies: weather_deps,
    install: true,
    install_dir : wingpanel_indicatorsdir,
)

# The radar in a window of its own, so that it is an app in the Dock and not part of the panel
radar_app = executable(
    'com.oculusdesktop.weather.radar',
    config_file,
    'src/Radar/Application.vala',
    'src/Weather/Http.vala',
    'src/Weather/RadarView.vala',
    dependencies: [
        dependency('glib-2.0'),
        dependency('gobject-2.0'),
        dependency('gio-2.0'),
        dependency('granite-9', version: '>=9.0.0'),
        dependency('gtk4'),
        dependency('libsoup-3.0'),
        gee_dep,
        math_dep,
    ],
    install: true,
)

weather_test = executable(
    'weather-test',
    weather_model_sources,
    'tests/WeatherTest.vala',
    dependencies: [dependency('glib-2.0'), dependency('gio-2.0'), gee_dep, json_dep, math_dep],
    build_by_default: false,
)
test('weather', weather_test, env: ['SAMPLES=' + meson.current_source_dir() / 'tests' / 'samples'])

subdir('tests')
subdir('data')
subdir('po')

gnome.post_install(
    glib_compile_schemas: true
)
