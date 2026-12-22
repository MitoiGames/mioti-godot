extends RefCounted

## Stats for the `Mioti` autoload: the shape checks every mode runs before a report leaves the game,
## and, for mock mode, the rules of a `mioti.json` declaration and of each aggregate. Same rules as
## the platform's, so a game that works in the editor works on MIOTI.

## The largest value a stat can hold or one report can carry: 2^53 - 1.
const MAX_VALUE := 9007199254740991
const MAX_STATS := 16
const MAX_BOARDS := 8
const MAX_RESULTS := 16
const MAX_FILE_BYTES := 16384
const MAX_TITLE := 40
const MAX_SEAT := 12
const AGGREGATES: Array[String] = ["sum", "max", "min", "last", "streak"]
const FORMATS: Array[String] = ["number", "duration"]
const STAT_FIELDS: Array[String] = ["aggregate", "maximum"]
const BOARD_FIELDS: Array[String] = ["id", "stat", "title", "format"]
const TOP_FIELDS: Array[String] = ["mioti", "stats", "boards"]

static var _id_pattern := RegEx.create_from_string("^[a-z0-9-]{1,32}\\z")


static func is_id(value: Variant) -> bool:
	return (value is String or value is StringName) and _id_pattern.search(str(value)) != null


## Why `stats` can't be reported, or "" when its shape is right: 1 to 16 entries, each a stat ID
## and an int from 0 to 2^53 - 1 or a bool.
static func shape_problem(stats: Variant, what: String = "stats") -> String:
	if not stats is Dictionary:
		return "%s must be a Dictionary" % what
	if stats.is_empty() or stats.size() > MAX_STATS:
		return "%s must have 1 to %d entries" % [what, MAX_STATS]
	for key: Variant in stats:
		if not is_id(key):
			return "stat IDs must match ^[a-z0-9-]{1,32}$"
		var value: Variant = stats[key]
		if value is bool:
			continue
		if not value is int or value < 0 or value > MAX_VALUE:
			return "%s must be an int from 0 to 2^53 - 1, or a bool" % str(key)
	return ""


## `stats` with String keys, ready for JSON. Call after `shape_problem` returns "".
static func normalized(stats: Dictionary) -> Dictionary:
	var out := {}
	for key: Variant in stats:
		out[str(key)] = stats[key]
	return out


## Why `results` can't be reported, or "": 1 to 16 `{"seat": String, "stats": Dictionary}`.
static func results_problem(results: Array) -> String:
	if results.is_empty() or results.size() > MAX_RESULTS:
		return "results must have 1 to %d entries" % MAX_RESULTS
	for result: Variant in results:
		if not result is Dictionary:
			return "each result must be a Dictionary with seat and stats"
		var seat: Variant = result.get("seat")
		if not (seat is String or seat is StringName) or str(seat).is_empty() or str(seat).length() > MAX_SEAT:
			return "seat must be a room seat ID (1 to %d characters)" % MAX_SEAT
		var problem := shape_problem(result.get("stats"), "a result's stats")
		if problem:
			return problem
	return ""


## Each result as `{"seat": String, "stats": Dictionary}`, ready for JSON.
static func normalized_results(results: Array) -> Array:
	var out := []
	for result: Dictionary in results:
		out.append({"seat": str(result.seat), "stats": normalized(result.stats)})
	return out


## Whether boards fed by a stat with this aggregate rank the lowest value first.
static func lower_first(aggregate: String) -> bool:
	return aggregate == "min"


# ---- Declarations (mock mode) ----

## Reads a `mioti.json` file. `{"ok": true, "stats": {id: {"aggregate", "maximum"}}, "boards":
## [{"id", "stat", "title", "format"}], "unknown": [top-level keys]}`, or `{"ok": false, "reason"}`.
static func parse(text: String) -> Dictionary:
	if text.to_utf8_buffer().size() > MAX_FILE_BYTES:
		return _refused("mioti.json is over 16 KiB")
	var json := JSON.new()
	if json.parse(text) != OK:
		return _refused("mioti.json isn't valid JSON (line %d: %s)" % [json.get_error_line(), json.get_error_message()])
	var root: Variant = json.data
	if not root is Dictionary:
		return _refused("mioti.json must be a JSON object")
	if not _is_whole(root.get("mioti")) or root.mioti != 1:
		return _refused("\"mioti\" must be 1")
	var unknown := []
	for key: String in root:
		if not key in TOP_FIELDS:
			unknown.append(key)

	var raw_stats: Variant = root.get("stats")
	if not raw_stats is Dictionary or raw_stats.is_empty() or raw_stats.size() > MAX_STATS:
		return _refused("\"stats\" must be an object with 1 to %d entries" % MAX_STATS)
	var stats := {}
	for id: String in raw_stats:
		if not is_id(id):
			return _refused("stat ID \"%s\" must match ^[a-z0-9-]{1,32}$" % id.c_escape())
		var stat: Variant = raw_stats[id]
		if not stat is Dictionary:
			return _refused("stat \"%s\" must be an object" % id)
		for field: String in stat:
			if not field in STAT_FIELDS:
				return _refused("stat \"%s\" has an unknown field \"%s\"" % [id, field.c_escape()])
		var aggregate: Variant = stat.get("aggregate")
		if not aggregate is String or not aggregate in AGGREGATES:
			return _refused("stat \"%s\": aggregate must be sum, max, min, last or streak" % id)
		var maximum := MAX_VALUE
		if stat.has("maximum"):
			if aggregate == "streak":
				return _refused("stat \"%s\": a streak can't have a maximum" % id)
			var value: Variant = stat.maximum
			if not _is_whole(value) or value < 1 or value > MAX_VALUE:
				return _refused("stat \"%s\": maximum must be a whole number from 1 to 9007199254740991" % id)
			maximum = _to_int(value)
		stats[id] = {"aggregate": aggregate, "maximum": maximum}

	var boards := []
	var raw_boards: Variant = root.get("boards", [])
	if not raw_boards is Array or raw_boards.size() > MAX_BOARDS:
		return _refused("\"boards\" must be an array of at most %d boards" % MAX_BOARDS)
	var board_ids := {}
	var fed := {}
	for board: Variant in raw_boards:
		if not board is Dictionary:
			return _refused("each board must be an object")
		for field: String in board:
			if not field in BOARD_FIELDS:
				return _refused("a board has an unknown field \"%s\"" % field.c_escape())
		var id: Variant = board.get("id")
		if not id is String or not is_id(id):
			return _refused("board IDs must match ^[a-z0-9-]{1,32}$")
		if board_ids.has(id):
			return _refused("board \"%s\" is declared twice" % id)
		board_ids[id] = true
		var stat_id: Variant = board.get("stat")
		if not stat_id is String or not stats.has(stat_id):
			return _refused("board \"%s\": stat must be one of the declared stats" % id)
		if fed.has(stat_id):
			return _refused("board \"%s\": the stat \"%s\" already feeds the board \"%s\"" % [id, stat_id, fed[stat_id]])
		fed[stat_id] = id
		var title: Variant = board.get("title")
		if not title is String or not _is_title(title):
			return _refused("board \"%s\": title must be 1 to %d characters, with no control characters" % [id, MAX_TITLE])
		var format: Variant = board.get("format", "number")
		if not format is String or not format in FORMATS:
			return _refused("board \"%s\": format must be number or duration" % id)
		boards.append({"id": id, "stat": stat_id, "title": title, "format": format})
	return {"ok": true, "stats": stats, "boards": boards, "unknown": unknown}


## Why `declared` (an accepted declaration's stats) can't follow the aggregates earlier builds
## declared, or "".
static func registry_problem(declared: Dictionary, registry: Dictionary) -> String:
	for id: String in declared:
		var before: Variant = registry.get(id)
		if before != null and str(before) != declared[id].aggregate:
			return "`%s` was declared as `%s` by an earlier build; an aggregate can't change, use a new stat ID" % [id, before]
	return ""


## Why `value` can't be reported for a stat with this declaration, or "".
static func value_problem(id: String, value: Variant, stat: Dictionary) -> String:
	if stat.aggregate == "streak":
		return "" if value is bool else "`%s` is a streak: report true or false" % id
	if value is bool:
		return "`%s` is a %s stat: report a whole number" % [id, stat.aggregate]
	if value > stat.maximum:
		return "`%s` can be at most %d in one report" % [id, stat.maximum]
	return ""


## Applies one reported value to `store` (`{"values": {}, "current": {}}`). Returns whether the
## stored value changed.
static func apply(store: Dictionary, id: String, aggregate: String, value: Variant) -> bool:
	var had: bool = store.values.has(id)
	var old: int = _to_int(store.values.get(id, 0))
	var next := old
	match aggregate:
		"sum":
			next = mini(old + value, MAX_VALUE)
		"max":
			next = maxi(old, value)
		"min":
			next = value if not had else mini(old, value)
		"last":
			next = value
		"streak":
			var current: int = _to_int(store.current.get(id, 0))
			current = current + 1 if value else 0
			store.current[id] = current
			next = maxi(old, current)
	store.values[id] = next
	return not had or next != old


## `{"stats": {id: {"value": int, "current"?: int}}}` for every stat in `store`.
static func result(store: Dictionary) -> Dictionary:
	var stats := {}
	for id: String in store.values:
		var entry := {"value": _to_int(store.values[id])}
		if store.current.has(id):
			entry.current = _to_int(store.current[id])
		stats[id] = entry
	return {"stats": stats}


## The same result with every number as an int: the JSON from the browser holds floats.
static func as_ints(value: Variant) -> Variant:
	if not value is Dictionary or not value.get("stats") is Dictionary:
		return value
	var stats := {}
	for id: String in value.stats:
		var entry: Variant = value.stats[id]
		if not entry is Dictionary:
			continue
		var clean := {}
		for key: String in entry:
			clean[key] = _to_int(entry[key])
		stats[id] = clean
	return {"stats": stats}


## A declaration to paste into `mioti.json` for a stat the game reported without declaring.
static func suggestion(id: String, value: Variant) -> String:
	var aggregate := "streak" if value is bool else "sum"
	return "\"%s\": { \"aggregate\": \"%s\" }" % [id, aggregate]


static func _refused(reason: String) -> Dictionary:
	return {"ok": false, "reason": reason}


static func _is_whole(value: Variant) -> bool:
	if value is int:
		return true
	return value is float and is_finite(value) and value == floorf(value)


static func _to_int(value: Variant) -> int:
	if value is int:
		return value
	if value is float:
		var number: float = value
		return int(number)
	return 0


static func _is_title(title: String) -> bool:
	var units := title.to_utf16_buffer().size() / 2
	if units < 1 or units > MAX_TITLE:
		return false
	for i in title.length():
		var c := title.unicode_at(i)
		if c < 0x20 or (c >= 0x7f and c <= 0x9f):
			return false
	return true
