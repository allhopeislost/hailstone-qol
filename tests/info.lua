local info = require('core.info')
assert(info.spell(nil) == nil and info.item(nil) == nil)
assert(info.spell_details(nil) == nil)

-- Item proc rate: a modifier on the normal chance; no field (older client) or an unusable value: no line.
assert(info.item_proc_rate({procRate = 0}) == 'Proc rate: normal')
assert(info.item_proc_rate({procRate = 50}) == 'Proc rate: +50%')
assert(info.item_proc_rate({procRate = -25}) == 'Proc rate: -25%')
assert(info.item_proc_rate({}) == nil and info.item_proc_rate(nil) == nil)
for _, bad in ipairs({'50', 1.5, -100, 4294967295, 0 / 0, math.huge, true}) do
  assert(info.item_proc_rate({procRate = bad}) == nil, tostring(bad))
end
assert(info.item_proc_rate_modifier({procRate = 20}) == 20)
assert(info.item_proc_rate_modifier({procRate = 0}) == nil and info.item_proc_rate_modifier({}) == nil)
assert(info.item_proc_rate_modifier({procRate = 4294967295}) == nil)

-- Item proc level: 0 reads as 1 (as MacroQuest shows it); no field or an unusable value: nil.
assert(info.item_proc_level({procLevel = 46}) == 46 and info.item_proc_level({procLevel = 0}) == 1)
assert(info.item_proc_level({}) == nil and info.item_proc_level(nil) == nil)
for _, bad in ipairs({'46', 4.5, -1, 256, 0 / 0, math.huge}) do
  assert(info.item_proc_level({procLevel = bad}) == nil, tostring(bad))
end

-- Partial records remain useful when optional custom-client data is absent.
local spell = {id = 7, name = 'Example', class_level = {255, 3}, timer_id = 4, cast_time = 1000,
  recovery_time = 1000, recast_time = 5000, mana = 80, target_type = 0, skill = 1, is_skill = false,
  gem_icon = 12}
local text = info.spell(spell)
assert(text:find('Spell ID: 7', 1, true))
assert(not text:find('Gem icon', 1, true))
assert(text:find('Recovery: 1.00s', 1, true))
assert(text:find('Recast: 5.00s', 1, true))
assert(text:find('CLR 3', 1, true))
assert(not text:find('SPA', 1, true))

-- Full record with range, skill and recast fields.
local bookSpell = {id = 9, name = 'Book spell', icon = 42, level = 12, mana = 150, endurance = 0,
  cast_time = 2000, recovery_time = 500, recast_time = 4000, range = 100, ae_range = 25,
  duration = 3, beneficial = true, target_type = 1, skill = 2, skillName = 'Evocation'}
text = info.spell(bookSpell)
assert(text:find('Spell ID: 9', 1, true))
assert(not text:find('Icon: 42', 1, true))
assert(text:find('Level: 12', 1, true))
assert(text:find('Cast: 2.00s', 1, true))
assert(text:find('AE range: 25', 1, true))
assert(text:find('Skill: Evocation', 1, true))

-- eq.Item / hailstone.item fields actually available to Lua; optional fields can be absent.
local item = {id = 5, icon = 6, stack = 2, charges = 4, bag_slots = 0,
  weight = 1.5, magic = true, lore = false, type = 10, size = 1, ac = 3, hp = 12, mana = 0}
text = info.item(item)
assert(text:find('Item ID: 5', 1, true))
assert(not text:find('Icon:', 1, true), 'the item window header already shows the icon')
assert(not text:find('Type:', 1, true), 'item type is not repeated in additional information')
assert(text:find('Stack: 2', 1, true))
assert(text:find('AC: 3', 1, true))
assert(text:find('Magic', 1, true))

local hailstoneItem = {id = 11, icon = 4, item_class = 3, req_level = 20, stack = 1, clickSpell = 99}
text = info.item(hailstoneItem)
assert(text:find('Required level: 20', 1, true))
assert(text:find('Click spell ID: 99', 1, true))
assert(not text:find('Icon:', 1, true) and not text:find('Type:', 1, true))
assert(info.item({}) == nil)
assert(info.item({icon = 4, item_class = 3}) == nil, 'icon and type alone are not additional information')

-- Full supported custom-client spell record. Unsupported effects keep raw
-- SPA text; supported ones render readably. Cast messages are not shown.
text = info.spell({id = 321, spell_icon = 88, recovery_time = 250, recast_time = 6000,
  range = 200, ae_range = 35, push_back = -1.5, spell_type = 0, resist = 2, resist_adj = -25,
  class_level = {255, 12}, effects = {
    {effect = 0, base = -50, base2 = 0, max = 100, formula = 102}, {effect = 254},
  }, cast_on_you = 'You glow.', cast_on_other = 'glows.', wear_off = 'Your glow fades.'})
for _, fragment in ipairs({'Recovery: 0.25s', 'Recast: 6.00s', 'Range: 200',
    'AE range: 35', 'Pushback: -1.5', 'Resist type: fire', 'Modifier: -25', 'CLR 12',
    'HP -62 (level 12) to HP -100 (level 50)'}) do
  assert(text:find(fragment, 1, true), fragment)
end
assert(not text:find('Slot 2', 1, true))
assert(text:find('You glow', 1, true))
assert(text:find('Wears off', 1, true))
assert(not info.spell({spell_type = 1, resist = 2, resist_adj = 25}))

-- The resist type is the client's own name (spell_resist_type_desc); 0 is unresistable, and an id it does not
-- name keeps the number.
text = info.spell({id = 5, spell_type = 0, resist = 0, effects = {
  {effect = 4, base = 5, base2 = 0, max = 0, formula = 100}}})
assert(text:find('Resist type: unresistable', 1, true))
text = info.spell({id = 6, spell_type = 0, resist = 10, effects = {
  {effect = 4, base = 5, base2 = 0, max = 0, formula = 100}}})
assert(text:find('Resist type: 10', 1, true))

-- Supported buff stats render as readable scaling lines.
text = info.spell({id = 100, class_level = {255, 11}, effects = {
  {effect = 4, base = 15, base2 = 0, max = 45, formula = 101},
  {effect = 2, base = 5, base2 = 0, max = 0, formula = 100},
}})
assert(text:find('Strength +20 (level 11) to Strength +45 (level 60)', 1, true))
assert(text:find('Attack +5', 1, true))
assert(not text:find('SPA 4', 1, true))

-- Malformed effect slots fall back to raw rows instead of being dropped.
text = info.spell({id = 1, effects = {false, {effect = 1}}})
assert(text:find('Slot 1: SPA ?, base ?, base2 ?, max ?, formula ?', 1, true))
assert(text:find('Slot 2: Armor Class (SPA 1, base ?, base2 ?, max ?, formula ?)', 1, true))

-- Structured rows share the same data; details split rows from header.
local rows = info.spell_effects({class_level = {11}, effects = {
  {effect = 4, base = 15, base2 = 0, max = 45, formula = 101},
}})
assert(#rows == 1 and rows[1].name == 'Strength' and rows[1].max_level == 60)
local details = info.spell_details({id = 7, class_level = {3},
  effects = {{effect = 2, base = 5, base2 = 0, max = 0, formula = 100}}})
assert(details.metadata[1] == 'Spell ID: 7')
assert(#details.effects == 1 and details.effects[1].name == 'Attack')
assert(info.spell_effects(nil) ~= nil and #info.spell_effects(nil) == 0)

-- A lookup may return a table with a name and a summary; the row shows both.
details = info.spell_details({id = 1, class_level = {1}, effects = {
  {effect = 339, base = 100, base2 = 42, max = 0, formula = 100},
}}, function(id) return {name = 'Prismatic Strike II', summary = '45 fire damage'} end)
assert(details.effects[1].note == 'Prismatic Strike II: 45 fire damage')
assert(info.spell_summary({class_level = {20}, resist = 2, effects = {
  {effect = 0, base = -45, base2 = 0, max = 0, formula = 100},
}}) == '45 fire damage')
assert(info.spell_summary(nil) == nil)

text = info.item({id = 123, icon = 44, value = 250, favor = 10, damage = 8, delay = 24,
  name = 'Sword', lore = 'An ancient blade'})
for _, fragment in ipairs({'Item ID: 123', 'Base value: 250 copper',
    'Tribute value: 10', 'Delay / damage: 3.000', 'Lore: An ancient blade'}) do
  assert(text:find(fragment, 1, true), fragment)
end
assert(not text:find('Icon:', 1, true) and not text:find('Type:', 1, true))
assert(info.item({name = 'Sword', lore = 'Sword', damage = 0, delay = 24}) == nil)
assert(info.item({lore = '', damage = 8, delay = 0}) == nil)
for _, bad in ipairs({false, 'bad', 42}) do
  assert(info.spell(bad) == nil and info.item(bad) == nil)
end
assert(info.spell({}) == nil)
assert(info.spell({id = math.huge, mana = 0/0, range = 'bad', resist_adj = math.huge}) == nil)
assert(info.item({value = math.huge, favor = 'bad', damage = false, lore = {}}) == nil)

-- The spell an item carries: focus, proc, worn, click, scroll; the first positive integer id wins.
local id, kind = info.item_spell({focusSpell = 1, procSpell = 2, wornSpell = 3, clickSpell = 4,
  scrollSpell = 5})
assert(id == 1 and kind == 'Focus')
id, kind = info.item_spell({procSpell = 2, wornSpell = 3, clickSpell = 4})
assert(id == 2 and kind == 'Proc')
id, kind = info.item_spell({focusSpell = 0, procSpell = -1, wornSpell = 3, clickSpell = 4})
assert(id == 3 and kind == 'Worn')
id, kind = info.item_spell({focusSpell = math.huge, procSpell = 0/0, wornSpell = '3',
  clickSpell = 4, scrollSpell = 5})
assert(id == 4 and kind == 'Click')
id, kind = info.item_spell({clickSpell = 1.5, scrollSpell = 5})
assert(id == 5 and kind == 'Scroll')
for _, bad in ipairs({nil, false, 'x', 42, {}, {id = 9, focusSpell = 0, clickSpell = -4}}) do
  assert(info.item_spell(bad) == nil)
end

-- Damage per mana: raw direct damage over mana, its own header line.
text = info.spell({id = 1, mana = 60, class_level = {20}, effects = {
  {effect = 0, base = -50, base2 = 0, max = 100, formula = 102},
}})
assert(text:find('Damage per mana: 1.17', 1, true))
assert(not info.spell({id = 1, mana = 60, class_level = {20}, effects = {
  {effect = 100, base = 10, base2 = 0, max = 0, formula = 100},
}}):find('Damage per mana', 1, true))
assert(not info.spell({id = 1, mana = 0, class_level = {20}, effects = {
  {effect = 0, base = -50, base2 = 0, max = 100, formula = 102},
}}):find('Damage per mana', 1, true))

-- An area spell's damage slot is per target, so the line says so; a single-target spell keeps the plain value.
local areaSpell = {id = 1, mana = 60, class_level = {20}, target_type = 8, ae_range = 25, effects = {
  {effect = 0, base = -50, base2 = 0, max = 100, formula = 102},
}}
text = info.spell(areaSpell)
assert(text:find('Damage per mana: 1.17 (per target)', 1, true), text)
areaSpell.target_type, areaSpell.ae_range = 5, 0
text = info.spell(areaSpell)
assert(text:find('Damage per mana: 1.17', 1, true), text)
assert(not text:find('(per target)', 1, true), text)
areaSpell.target_type = 4
text = info.spell(areaSpell)
assert(text:find('Damage per mana: 1.17 (per target)', 1, true), text)

print('info: ok')
