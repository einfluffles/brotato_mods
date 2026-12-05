# brotato:endless++ changelog

What each update of the Workshop item changed, newest first. Headings are the time of the
release PR in UTC ([Releasing](../../docs/releasing.md)). The mod has no Workshop item yet.

## Unreleased

- Harvesting keeps growing after wave 20 as up to wave 20 (Crown and Farmer included, no decay)
  when the `harvesting` rule is on; Crown stays in the shop from wave 20.
- Piggy Bank keeps paying after wave 20 when the `piggy_bank` rule is on, and stays in the shop
  from wave 20. Entrepreneur's -100% after wave 20 is unchanged.
- Rule `drops`: after wave 20, materials drop with wave 20's chance (70%, x0.65 in horde waves),
  the consumable chance is no longer divided by the endless factor, and the DLC2 mutation fruit
  keeps its base chance.
- Rule `crates_and_percent_damage`: after wave 20, elites, bosses and looters guarantee a crate as
  up to wave 20 (an elite's or a boss's is legendary), and health-% damage (Chainsaw, Giant Belt,
  Greek Fire) and the charm chance are no longer divided by the endless factor.
