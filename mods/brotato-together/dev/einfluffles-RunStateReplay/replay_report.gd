extends Reference
# The replay's results as Markdown (report-<label>.md) and the one-line summaries the runner
# scripts print. results: [{name, rows (Replay.measure)}].

const Replay := preload("res://mods-unpacked/einfluffles-RunStateReplay/replay.gd")


static func markdown(results: Array, notes: Array, label: String, repeat: int) -> String:
	var lines := [
		"# Run state replay: %s" % label,
		"",
		(
			"brotato:together's production run state code (RunCache, RunSender, RunStore) on "
			+ "captured run states, one host and one client. Times: median of %d replays. " % repeat
			+ "Bytes: var2bytes of the run as sent to one client. Later: every state after the "
			+ "first (the first is a full send). Parts sent: a patch's key with a *. Exact: the "
			+ "client's run state is the host's under RunOracle; parts: the parts the client "
			+ "holds, joined, are the host's state."
		),
		"",
	]
	for note in notes:
		lines.append("- " + note)
	lines.append("")
	lines.append(
		"| sequence | states | first state | later states | largest later | host ms later "
		+ "| client ms later | decode | parse | deserialize | exact | parts |"
	)
	lines.append("|---|---|---|---|---|---|---|---|---|---|---|---|")
	for result in results:
		var s := Replay.summary(result.rows)
		lines.append(
			"| %s | %d | %s | %s | %s | %s | %s | %s | %s | %s | %d / %d | %d / %d |"
			% [
				result.name,
				s.states,
				kb(s.first_bytes),
				kb(s.later_bytes),
				kb(s.largest_later),
				ms(s.host_usec),
				ms(s.client_usec),
				ms(s.decode_usec),
				ms(s.parse_usec),
				ms(s.deserialize_usec),
				s.exact,
				s.states,
				s.parts,
				s.states,
			]
		)
	for result in results:
		lines.append("")
		_per_state(lines, result)
	return "\n".join(PoolStringArray(lines)) + "\n"


static func _per_state(lines: Array, result: Dictionary) -> void:
	lines.append("## %s" % result.name)
	lines.append("")
	lines.append(
		"| # | state | parts sent | bytes | serialize ms | host ms | client ms | decode | parse "
		+ "| deserialize | exact |"
	)
	lines.append("|---|---|---|---|---|---|---|---|---|---|---|")
	var mismatches := []
	for i in result.rows.size():
		var row: Dictionary = result.rows[i]
		var keys: Array = row["keys"]
		lines.append(
			"| %d | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |"
			% [
				i,
				row.label,
				", ".join(PoolStringArray(keys)) if not keys.empty() else "-",
				kb(row.bytes),
				ms(row.serialize_usec),
				ms(row.host_usec),
				ms(row.client_usec),
				ms(row.decode_usec),
				ms(row.parse_usec),
				ms(row.deserialize_usec),
				_verdict(row),
			]
		)
		if not row.get("exact", true):
			mismatches.append("- %d %s: %s" % [i, row.label, ", ".join(PoolStringArray(row.mismatch))])
	if not mismatches.empty():
		lines.append("")
		lines.append("Mismatches (paths under which the client's run state differs):")
		lines.append("")
		lines.append_array(mismatches)


static func _verdict(row: Dictionary) -> String:
	if not row.has("exact"):
		return ""
	if row.exact and row.parts:
		return "yes"
	return "NO%s%s" % [" (state)" if not row.exact else "", " (parts)" if not row.parts else ""]


# One line per sequence for the runner's output.
static func line(result: Dictionary) -> String:
	var s := Replay.summary(result.rows)
	return (
		"%s: first %s, later %s (largest %s), host %s ms, client %s ms (parse %s, deserialize %s), "
		% [
			result.name,
			kb(s.first_bytes),
			kb(s.later_bytes),
			kb(s.largest_later),
			ms(s.host_usec),
			ms(s.client_usec),
			ms(s.parse_usec),
			ms(s.deserialize_usec),
		]
		+ "exact %d / %d, asked again %d, partial %d" % [s.exact, s.states, s.asked, s.partial]
	)


static func kb(bytes: int) -> String:
	return "%d B" % bytes if bytes < 1024 else "%.1f KB" % (bytes / 1024.0)


static func ms(usec: int) -> String:
	return "%.1f" % (usec / 1000.0)
