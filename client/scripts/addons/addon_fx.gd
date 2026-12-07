extends RefCounted
## api.fx (1.97): client-only machine smoke/steam plumes and drill ground-dust overrides on top
## of Zenith's base GPU plume system (scripts/fx/plume_style.gd, scripts/fx/machine_plumes.gd).
## Single-owner (the last add-on to call set_plumes wins) and cleared automatically on
## addon_stop(), game_ended(), and space platforms.

const PlumeStyle := preload("res://scripts/fx/plume_style.gd")

var _host
var _api


func _init(host, api) -> void:
	_host = host
	_api = api


## Applies smoke/steam/dust overrides. Every key in `spec` is optional; omitted keys stay at
## Zenith's base defaults. Returns false when disabled via `--addon-fx=off` or outside a game.
func set_plumes(spec: Dictionary) -> bool:
	if _host == null or not _host.in_game() or PlumeStyle.disabled:
		return false
	if PlumeStyle.set_plumes(str(_api.id), spec):
		_host.set("_fx_owner", str(_api.id))
		return true
	return false


## Clears this add-on's plume overrides back to Zenith's defaults.
func clear() -> void:
	if _host != null and str(_host.get("_fx_owner")) == str(_api.id):
		PlumeStyle.clear(str(_api.id))
		_host.set("_fx_owner", "")


## Whether any plume override is currently active.
func is_on() -> bool:
	return PlumeStyle.active


## A copy of the active plume spec (`{}` when off).
func plumes() -> Dictionary:
	return PlumeStyle.current()


## Whether plume overrides were disabled via `--addon-fx=off`.
func disabled() -> bool:
	return PlumeStyle.disabled
