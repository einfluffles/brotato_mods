extends Reference
# brotato:together is optional. With it the host owns the run: a client takes the rules from the
# host's run state and never writes its own.

const NODE_PATH := "/root/ModLoader/einfluffles-BrotatoTogether"
const LOG_NAME := "einfluffles-BrotatoEndless:Together"


static func is_loaded() -> bool:
	return _node() != null


static func is_client() -> bool:
	var session = _session()
	return session != null and session.is_client()


static func is_host() -> bool:
	var session = _session()
	return session != null and session.is_host()


# Host: the shop's run state goes out at brotato:together's next check, although its fingerprint
# does not see the rules. force_change (newer brotato:together) does not log that as a miss.
# Returns whether that was asked for.
static func refresh_run_state() -> bool:
	if not is_host():
		return false
	var shop_sync = _node().get("shop_sync")
	var cache = shop_sync.get("run_cache") if shop_sync is Object else null
	if not cache is Object or not cache.has_method("force"):
		ModLoaderLog.warning("brotato:together has no run cache to refresh", LOG_NAME)
		return false
	if cache.has_method("force_change"):
		cache.force_change()
	else:
		cache.force()
	return true


static func _node() -> Node:
	var tree = Engine.get_main_loop()
	return tree.root.get_node_or_null(NODE_PATH) if tree is SceneTree else null


static func _session():
	var together := _node()
	var session = together.get("session") if together != null else null
	if not session is Object or not session.has_method("is_client"):
		return null
	return session
