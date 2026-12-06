#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""Fetch current conditions and today's forecast from Open-Meteo (no API key) and write
weather.json next to the dashboard page.

Location: a US ZIP code in ~/.config/edge-dash/weather-zip, set from the panel's
bottom-left menu (or by hand). The ZIP is resolved to its town with Open-Meteo's
geocoder, so only town-level coordinates are sent for the forecast.
Units: optional [weather] units = "fahrenheit" | "celsius" in calendars.toml.

With no ZIP set this writes a "no location" stub and makes no network request."""
import json, os, sys, tomllib, urllib.parse, urllib.request
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
CFG_DIR = Path(os.environ.get("EDGE_CONFIG_DIR", Path.home() / ".config/edge-dash"))
ZIP_FILE = CFG_DIR / "weather-zip"
CALENDARS = Path(os.environ.get("EDGE_CALENDARS", CFG_DIR / "calendars.toml"))
OUT = HERE / "weather.json"
UA = {"User-Agent": "edge-dash/1.0"}


def get_json(url: str, params: dict) -> dict:
    req = urllib.request.Request(f"{url}?{urllib.parse.urlencode(params)}", headers=UA)
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.load(r)


def write(data: dict) -> None:
    data["generated"] = datetime.now().astimezone().isoformat(timespec="seconds")
    tmp = OUT.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False))
    tmp.chmod(0o600)
    os.replace(tmp, OUT)  # the page never sees a half-written file


def geocode(zip_code: str, previous: dict) -> dict | None:
    if previous.get("zip") == zip_code and "lat" in previous:   # unchanged: reuse, no lookup
        return {k: previous[k] for k in ("place", "lat", "lon")}
    res = get_json("https://geocoding-api.open-meteo.com/v1/search",
                   {"name": zip_code, "count": 10, "country_code": "US"}).get("results") or []
    us = [r for r in res if r.get("country_code") == "US"]       # the filter is not applied to postcode searches
    best = next((r for r in us if zip_code in (r.get("postcodes") or [])), us[0] if us else None)
    if not best:
        return None
    state = best.get("admin1", "")
    return {"place": f"{best['name']}, {state}" if state else best["name"],
            "lat": round(best["latitude"], 2), "lon": round(best["longitude"], 2)}


def main() -> int:
    zip_code = ZIP_FILE.read_text().strip() if ZIP_FILE.exists() else ""
    if not zip_code:
        write({"error": "no-location"})
        print("no ZIP set; weather off", file=sys.stderr)
        return 0
    if not (len(zip_code) == 5 and zip_code.isdigit()):
        write({"zip": zip_code, "error": f"'{zip_code}' is not a 5-digit ZIP"})
        return 1

    units = "fahrenheit"
    if CALENDARS.exists():
        units = tomllib.loads(CALENDARS.read_text()).get("weather", {}).get("units", units)
    try:
        previous = json.loads(OUT.read_text()) if OUT.exists() else {}
    except ValueError:
        previous = {}

    try:
        loc = geocode(zip_code, previous)
        if not loc:
            write({"zip": zip_code, "error": f"ZIP {zip_code} not found"})
            print(f"ZIP {zip_code} not found", file=sys.stderr)
            return 1
        f = get_json("https://api.open-meteo.com/v1/forecast", {
            "latitude": loc["lat"], "longitude": loc["lon"], "timezone": "auto", "forecast_days": 1,
            "current": "temperature_2m,apparent_temperature,weather_code,is_day,wind_speed_10m",
            "daily": "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max",
            "temperature_unit": units, "wind_speed_unit": "mph" if units == "fahrenheit" else "kmh",
        })
    except Exception as e:  # noqa: BLE001 — keep the previous weather.json; the page greys it out when stale
        print(f"weather fetch failed: {e}", file=sys.stderr)
        return 1

    c, d = f["current"], f["daily"]
    write({
        "zip": zip_code, **loc,
        "units": "F" if units == "fahrenheit" else "C",
        "wind_units": "mph" if units == "fahrenheit" else "km/h",
        "observed": c["time"],
        "current": {"temp": c["temperature_2m"], "feels": c["apparent_temperature"],
                    "code": c["weather_code"], "isDay": bool(c["is_day"]), "wind": c["wind_speed_10m"]},
        "today": {"hi": d["temperature_2m_max"][0], "lo": d["temperature_2m_min"][0],
                  "pop": d["precipitation_probability_max"][0], "code": d["weather_code"][0]},
    })
    print(f"wrote {OUT} ({loc['place']} {c['temperature_2m']}°)", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
