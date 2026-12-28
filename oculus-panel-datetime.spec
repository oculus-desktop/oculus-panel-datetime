
Name:           oculus-panel-datetime
Version:        27.0
Release:        %autorelease -b 13
Summary:        Date and time indicator for the panel
License:        GPL-3.0-or-later
URL:            https://github.com/oculus-desktop/oculus-panel-datetime
# This spec lives in the source repository; the archive is "git archive" of the released commit
Source0:        %{name}-%{version}.tar.gz

BuildRequires:  dbus-daemon
BuildRequires:  meson
BuildRequires:  gcc
BuildRequires:  vala
BuildRequires:  gettext
BuildRequires:  desktop-file-utils
BuildRequires:  libappstream-glib
BuildRequires:  sassc
BuildRequires:  git
BuildRequires:  pkgconfig(glib-2.0)
BuildRequires:  pkgconfig(gobject-2.0)
BuildRequires:  pkgconfig(granite-7)
BuildRequires:  pkgconfig(gtk4)
BuildRequires:  pkgconfig(libadwaita-1)
BuildRequires:  pkgconfig(libecal-2.0)
BuildRequires:  pkgconfig(libedataserver-1.2)
BuildRequires:  pkgconfig(libical-glib)
BuildRequires:  pkgconfig(wingpanel-9)
BuildRequires:  pkgconfig(gee-0.8)
BuildRequires:  pkgconfig(gweather4)
BuildRequires:  pkgconfig(json-glib-1.0)
BuildRequires:  pkgconfig(libgeoclue-2.0)
BuildRequires:  pkgconfig(libsoup-3.0)

# The weather indicator: the location service, and the panel that puts it beside the clock
Requires:       geoclue2
Requires:       oculus-wingpanel >= 27.0-14

%description
The panel indicator that shows the clock, with a calendar and today's events.

It originated at elementary OS (https://github.com/elementary/panel-datetime)
and is now maintained by Oculus Desktop.

%prep
%autosetup

%build
%meson 
%meson_build

%check
%meson_test

%install
%meson_install
%find_lang com.oculusdesktop.panel.datetime

%files -f com.oculusdesktop.panel.datetime.lang
%license COPYING
%{_bindir}/com.oculusdesktop.weather.radar
%{_libdir}/wingpanel-9/
%{_datadir}/applications/com.oculusdesktop.weather.desktop
%{_datadir}/applications/com.oculusdesktop.weather.radar.desktop
%{_datadir}/glib-2.0/schemas/com.oculusdesktop.panel.datetime.gschema.xml
%{_datadir}/glib-2.0/schemas/com.oculusdesktop.panel.weather.gschema.xml
%{_metainfodir}/com.oculusdesktop.panel.datetime.metainfo.xml

%changelog
%autochangelog
