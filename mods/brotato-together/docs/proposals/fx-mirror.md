# Proposal: mirror code-made visual nodes ("FX mirror")

Status: implemented 2026-11-30 (protocol 36), proposed 2026-11-29. How it works now:
[implementation notes, Code-made visual nodes](../implementation.md#code-made-visual-nodes-fx-mirror).

Deviations from the proposal:

- No `FX_SPAWN` and `FX_GONE` events. Every snapshot lists every mirrored node, like entities; the
  spawn data and the values are sparse (3 snapshots after a change, and every 15th). A lost
  snapshot can neither lose a node nor leave one behind.
- Templates are per battle, not per session: `FX_TEMPLATE` when one is made, and every template of
  the battle to a peer right after its `BATTLE_START` (late join, resync).
- A template holds only the values that differ from a new node of its class, without a
  `Control`'s `margin_*`. A client rejects one over 4 KB or with a value snapshots carry, takes a
  `Control`'s theme overrides (Kozmik's countdown label) and clamps particle amounts, their
  `fixed_fps` and a line's `round_precision`.
- Also parents: the players (Kozmik hangs auras, the egg spark and the ring on them). Also values:
  `Line2D` `points` and `width`, `flip_h`, `flip_v`, `amount`, `animation`, `rect_rotation`,
  `rect_scale`, `default_color`, a particle node's `direction`.
- A node under an entity whose own `_ready` made it on both machines (Kozmik's neutral glow) uses
  the puppet's own node as a twin instead of a second one.
- Textures go through the type table, which now also loads `tres` and `res` files: Kozmik's
  sounds play on clients as a side effect.
- The FX section goes at 30 Hz with the snapshot: 85 tweened sprites cost 30.8 KB/s per client,
  measured headless with a Kozmik-like load (above the estimate of 25 KB/s). With the real
  Kozmik bundle (step 3, a session on 2026-12-05) a whole snapshot averaged at most 1354 B, about
  40 KB/s per client: see implementation.md, Code-made visual nodes.

## Problem

With the Kozmik bundle (CosmicPotato, CosmicEnemies, CosmicZones, all 1.5.0) a session runs
well, but clients see almost none of the mods' effects: no ground blobs, no item effects, no zone
events. The host sees all of them.

Clients run no game logic. They draw only what the host lists in snapshots: the spawner's lists,
projectiles, gold, consumables, spawn markers, puddles, holes and dig sites
([implementation notes, Entities and net ids](../implementation.md#entities-and-net-ids)). Kozmik
makes its visuals in code, from logic that runs only on the host:

| Source | Where it runs | Why not on a client |
|---|---|---|
| `KozmikItemsController`, `KozmikResonanceController` (one per player, added in Kozmik's `player.gd` extension) | `_physics_process` of a child of the `Player` | players are puppets, `propagate_call("set_physics_process", [false])` |
| zone events (`*_mechanics.gd`) | `SceneEffectBehavior._physics_process` | `BattleClient._freeze` turns effect behaviours off (they also deal damage) |
| enemy hazards (`cosmic_hazard.gd`: blast, web, mine) and the enemy kit FX | added to `main` by enemy logic | enemies are puppets |
| Phoenix Core revive burst (`Player.die` extension) | host's `die()` | the client's death is `PuppetEntity.player_died` |

The hazards also hurt players (`hurt_players_circle` on the host), so clients get hit by
telegraphs they never see. That is a gameplay problem, not only a visual one.

## What makes a generic fix possible

Every Kozmik visual is a built-in node made with `.new()`: `Sprite` (69 sites), `Node2D` (29),
`ColorRect` (18), `CPUParticles2D` (13), `Label`, `Polygon2D`, `Line2D`, animated by `Tween`s
(38). No Kozmik script has `_draw`. Textures are loaded by `res://mods-unpacked/...` path, and
clients have the same mods in the same versions (the join check enforces it). Animated sprites are
`Tween.interpolate_callback(s, t, "set_texture", tex)`, so a texture change per frame.

The base game makes only a few visual nodes in code during a wave (`Line2D` of
`ChargingAttackWithWarningLine`, mirrored as a pose group already; the stampede's border arrow and
line in `GoTowardsBorderOppositeMovementBehavior`). Map decoration and player looks are made in
`_ready`, which the client runs itself.

## Design

### Host (`sync/fx_host.gd`, one instance per battle)

- **Which nodes.** From the client's freeze point on, `SceneTree.node_added` while a peer is ready.
  A candidate is a node with `filename == ""` and `owner == null` (made in code, not part of an
  instanced scene), of a visual class on a whitelist (`Node2D`, `Sprite`, `AnimatedSprite`,
  `CPUParticles2D`, `Line2D`, `Polygon2D`, `ColorRect`, `Label`), whose parent is `main`, one of
  its containers, a mirrored entity, or another mirrored FX node. Nodes inside a tracked entity's
  own scene, `CanvasLayer` subtrees and non-visual nodes (`Area2D`, `CollisionShape2D`, `Timer`,
  `Tween`) are skipped.
- **Scripted nodes** (the hazard) are sent as a plain `Node2D`: transform only, no script. Their
  visual children are candidates like any other.
- **Description, deferred.** Kozmik sets `global_position` after `add_child`, so a node is
  described at the end of the frame (`call_deferred`). The description is the node's stored
  properties with `SceneDescription`'s value rules: plain values, resources by `res://` path, and
  the inline resources the rules already allow, plus `CanvasItemMaterial`, `Gradient` and
  `Curve` (particles). Transform, modulate and the animated properties below are left out of the
  description, so 200 `pop_sprite` calls with the same texture share one template: `FX_TEMPLATE`
  once per session and peer, reliable, then an `FX_SPAWN [fx id, template, parent ref, initial
  state]` event.
- **Parent ref.** `main`, a container by name (`_gpe_container`, `_fire_puddles_container`,
  ...), an entity's net id, or another FX id.
- **State.** Per snapshot, a diff against the last sent values of the properties that tweens and
  code animate: `position`, `rotation`, `scale`, `modulate`, `self_modulate`, `visible`,
  `z_index`, `texture` (a template-local path index), `frame`, `rect_position`, `rect_size`,
  `color`, `text`, `emitting`. Tweens cannot be read in Godot 3, so the results are synced, not
  the tweens. A node that leaves the tree sends `FX_GONE`.
- **Limits.** A cap of FX nodes per battle (Kozmik caps its own at 85 per helper), nodes over the
  cap are not mirrored. A template that breaks the rules gets one warning and is not sent, like a
  runtime scene.

### Client

- Rebuilds a template once with the `SceneDescription.rebuild` rules, never with a script.
- `FX_SPAWN` instances it under the parent ref (a puppet for an entity's FX, so effects that
  follow a player follow the puppet), sets the initial state.
- State is applied at render time, interpolated between the two rendered snapshots (position,
  rotation, scale, colours), set for the rest. Particles emit locally with their own randomness.
- `FX_GONE`, the battle's end and a resync free the nodes.

### Wire

Protocol 36. FX state is its own section in the snapshot, after the entities. Estimate: a
tweened sprite changes scale and alpha each frame, about 10 B per node per snapshot, so 85 nodes
are about 25 KB/s per client at 30 Hz. If that is too much, the FX section goes at 15 Hz and is
interpolated across two steps. To be measured with the Kozmik bundle (with the game's own
`Brotato.x86_64` under Xvfb: the stock Godot 3.6.2 misreads other Workshop mods) before the rate
is fixed.

## Not covered

- Changes to nodes that exist already: the Phoenix Core tweens the player's `modulate`, enemy
  tints. That needs an entity colour in snapshots; `Looks`' byte is full.
- HUD overlays on a `CanvasLayer` (zone banners, off-screen pointers). Could follow; the text
  would be in the host's language.
- Shader parameters animated in code, custom `_draw`. Kozmik has neither, other mods may.

## Steps

1. FX nodes under `main` and its containers (hazards, item bursts, zone events), suite with a
   Kozmik-like test mod.
2. FX under entities and FX under FX (orbs, rings and bars that follow a player).
3. Bandwidth measurement with the Kozmik bundle, rate decision.
4. Optional: the stampede's border arrow, entity colours, HUD overlays.
