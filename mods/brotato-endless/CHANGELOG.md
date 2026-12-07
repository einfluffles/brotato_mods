# brotato:endless++ changelog

What each update of the Workshop item changed, newest first. Headings are the time of the
release PR in UTC ([Releasing](../../docs/releasing.md)). The mod has no Workshop item yet.

## Unreleased

- Endless++ in the run options of character selection and in the wave-20 shop: a list of the four
  rules as switches. Only player 1 (the host's player 1 online) changes them; keyboard, mouse and
  gamepad work. From the wave-20 shop on, the shop shows the run's rules ("Endless++: ..."), and
  so does the pause menu of an endless run.
- The Harvesting tooltip and Piggy Bank's text drop the wave-20 limit while the rule acts.
- Texts in all 13 languages of the game.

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
