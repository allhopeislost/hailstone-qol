-- Pet buffs: cast the lasting beneficial spells on your spell bar on every pet you own.
--
-- Ported from the standalone petbuffs script into the QoL add-on. Differences: no main loop and no
-- coroutine, because a plugin call cannot yield. The pass is a state machine advanced from the UI
-- frame loop (tick, throttled to TICK_MS); every wait is a deadline on mq.gettime(). The option lives
-- in Options -> Plugins (pet_buffs). Event-based fizzle detection is gone: the add-on has no events
-- capability. With target buffs the pet's own buff list decides whether a cast landed; in blind mode
-- a cast that was seen is trusted, and a fizzle cannot be told from a landed cast there.
--
-- /petbuffs [start | stop | status | list | check]
--
-- Needs the target, actions, read, commands and chat capabilities (/target id, /cast n, target buffs).
local M = {}

local CAP_MS = 240000            -- hard limit for one pass
local TICK_MS = 250              -- how often the state machine takes a step
local TARGET_WAIT_MS = 2000      -- for /target to land and the server's buffs to arrive
local BUFF_WAIT_MS = 2000        -- for a cast spell to show up on the pet
local RANGE_MARGIN = 15          -- cast a little inside the spell's own limit
local BUSY_WAIT_MS = 2000        -- for an earlier or manual cast to finish before ours
local SPELL_READY_WAIT_MS = 3000 -- for a gem that is still recovering
local CAST_OBSERVE_MS = 1000     -- how long a cast may take to show up on the casting bar
local CAST_GRACE_MS = 2500       -- after the spell's own cast time, for the cast to end
local RETRY_GAP_MS = 400         -- between two tries of the same buff
local MAX_TRIES = 3              -- a normal buff is tried three times
local MAYBE_SELF_TRIES = 1       -- a Self-labelled pet buff is tried once

-- Target types this script never casts on a pet, with the label /petbuffs list shows.
local SKIP_LABELS = {
  ['Self'] = 'self only',
  ['Group v1'] = 'group v1',
  ['Group v2'] = 'group v2',
  ['PB AE'] = 'PB AE',
  ['Targeted AE'] = 'targeted AE',
}

local function duration_seconds(spell)
  local ok, duration = pcall(function() return spell.Duration end)
  if not ok or not duration then return 0 end
  if type(duration) == 'number' then return duration / 1000 end
  local read, seconds = pcall(function() return duration.TotalSeconds() end)
  if not read then return 0 end
  return tonumber(seconds) or 0
end

-- Why a gem's spell is not one of the buffs, or nil when it is. The second value marks a pet buff the
-- spell file calls "Self" but gives a range: the game may accept it on a pet, so it is tried once
-- rather than skipped. buff_gems and /petbuffs list share this rule.
local function gem_verdict(spell)
  if spell.Beneficial() ~= true then return 'not beneficial', false end
  if duration_seconds(spell) <= 0 then return 'no duration', false end
  local label = SKIP_LABELS[spell.TargetType() or '']
  if label then
    if label == 'self only' and (tonumber(spell.Range()) or 0) > 0 then
      return nil, true
    end
    return label, false
  end
  return nil, false
end

function M.attach(mq, hs, opts)
  local enabled = opts.enabled -- function() -> boolean (the Options -> Plugins switch)
  local say = opts.say         -- function(text)

  -- What this session cast on a pet, for a server that does not send target buffs:
  -- memory[pet_id][spell_id] = expiry in mq.gettime() milliseconds.
  local memory = {}
  -- Spell ids tried once that went on the player instead of the pet.
  local self_skips = {}

  local job = nil        -- the running pass or check, or nil when idle
  local lastTick = 0

  local function now() return mq.gettime() end
  local function me_id() return tonumber(mq.TLO.Me.ID()) or 0 end
  local function target_id() return tonumber(mq.TLO.Target.ID()) or 0 end
  local function casting_id() return tonumber(mq.TLO.Me.Casting.ID()) or 0 end

  local function in_game()
    return mq.TLO.EverQuest.GameState() == 'INGAME' and mq.TLO.Me() ~= nil
  end

  -- Why the pass cannot go on, or nil when it can.
  local function blocked()
    if job.stop then return 'stopped' end
    if now() >= job.deadline then return 'time limit' end
    if not in_game() then return 'left the game' end
    if mq.TLO.Me.Dead() == true then return 'player died' end
    return nil
  end

  -- A spawn by id, or nil when it is no longer in the zone.
  local function spawn_exists(id)
    local ok, found = pcall(function() return mq.TLO.Spawn('id ' .. id)() end)
    return ok and found ~= nil
  end

  -- True while the pet is there and not a corpse.
  local function pet_alive(id)
    local ok, alive = pcall(function()
      local spawn = mq.TLO.Spawn('id ' .. id)
      return spawn() ~= nil and spawn.Dead() ~= true and spawn.Type() ~= 'Corpse'
    end)
    return ok and alive
  end

  -- The buff gems in bar order: a known beneficial spell that lasts, aimed at one target or a pet.
  local function buff_gems()
    local list, seen = {}, {}
    local count = tonumber(mq.TLO.Me.NumGems()) or 0
    for gem = 1, count do
      local spell = mq.TLO.Me.Gem(gem)
      if spell() ~= nil then
        local id = tonumber(spell.ID())
        local name = spell.Name()
        local verdict, maybe_self = gem_verdict(spell)
        if id and name and name ~= '' and verdict == nil and not seen[id] then
          seen[id] = true
          list[#list + 1] = {
            gem = gem,
            id = id,
            name = name,
            mana = tonumber(spell.Mana()) or 0,
            cast_ms = math.max(0, (tonumber(spell.CastTime()) or 0) * 1000),
            range = tonumber(spell.Range()) or 0,
            duration = duration_seconds(spell),
            maybe_self = maybe_self,
          }
        end
      end
    end
    return list
  end

  -- Every pet this player owns, in id order; nil when the client cannot list spawns.
  local function player_pets()
    if type(hs.spawns) ~= 'function' then return nil end
    local me = me_id()
    local pets = {}
    for _, spawn in ipairs(hs.spawns() or {}) do
      -- Mercenaries have the player as their owner too, but they are not pets.
      if spawn.id and spawn.id ~= me and spawn.owner == me and not spawn.corpse
          and not spawn.mercenary then
        pets[#pets + 1] = spawn
      end
    end
    table.sort(pets, function(a, b) return a.id < b.id end)
    return pets
  end

  -- The spell id in buff slot index of the current target, or nil for an empty slot.
  local function buff_spell_id(index)
    local buff = mq.TLO.Target.Buff(index)
    if buff() == nil then return nil end
    return tonumber(buff.Spell.ID())
  end

  -- Every spell id on the current target, from the buffs the server sent.
  local function target_buffs()
    local known = {}
    local count = tonumber(mq.TLO.Target.BuffCount()) or 0
    for i = 1, count do
      local id = buff_spell_id(i)
      if id then known[id] = true end
    end
    return known
  end

  -- A spell id is on the current target right now.
  local function has_buff(spell_id)
    local count = tonumber(mq.TLO.Target.BuffCount()) or 0
    for i = 1, count do
      if buff_spell_id(i) == spell_id then return true end
    end
    return false
  end

  -- True when the player's own buff bar holds a buff by this name. This tells a Self-labelled pet
  -- buff that landed on the player from one that simply did not land.
  local function own_buff(name)
    local ok, buff = pcall(function() return mq.TLO.Me.Buff(name)() end)
    return ok and buff ~= nil
  end

  -- A pet out of the spell's reach is skipped, with a little slack for movement.
  local function too_far(buff)
    if buff.range <= 0 then return false end
    local distance = tonumber(mq.TLO.Target.Distance())
    if not distance then return false end
    return distance > buff.range + RANGE_MARGIN
  end

  -- Mana and range: the reasons a gem cannot be cast right now whatever we wait for.
  local function cost_reason(buff)
    if buff.mana > (tonumber(mq.TLO.Me.CurrentMana()) or 0) then return 'no mana' end
    if too_far(buff) then return 'out of range' end
    return nil
  end

  -- For servers without target buffs: drop casts that have worn off.
  local function prune_memory()
    local t = now()
    for pet_id, casts in pairs(memory) do
      local any_left = false
      for spell_id, expiry in pairs(casts) do
        if expiry <= t then
          casts[spell_id] = nil
        else
          any_left = true
        end
      end
      if not any_left then memory[pet_id] = nil end
    end
  end

  -- Put the player's target back. A target from before the pass is restored when it still exists;
  -- when there was none, only the pet the pass itself targeted is cleared.
  local function restore_target(original, script_target)
    if not in_game() then return end
    if original and original ~= 0 then
      if target_id() == original then return end
      if not spawn_exists(original) then return end
      pcall(mq.cmd, '/target id ' .. original)
      return
    end
    if script_target and target_id() == script_target then
      pcall(mq.cmd, '/target clear')
    end
  end

  -- "Spirit Strength: cast failed, Endure Fire: did not land" for the report's parentheticals.
  local function describe(items)
    local parts = {}
    for _, item in ipairs(items) do
      parts[#parts + 1] = item.name .. ': ' .. tostring(item.reason)
    end
    return table.concat(parts, ', ')
  end

  local function report(results, reason)
    local unverified = false
    for _, result in ipairs(results) do
      if result.gone then
        say(result.name .. ': gone (pet not found)')
      elseif result.unprocessed then
        say(result.name .. ': not processed')
      else
        local line = result.name .. ': ' .. result.buffed .. ' buffed, ' .. result.already
          .. ' already'
        if result.skipped > 0 then
          line = line .. ', ' .. result.skipped .. ' skipped'
          if #result.skips > 0 then
            line = line .. ' (' .. describe(result.skips) .. ')'
          end
        end
        line = line .. ', ' .. #result.failed .. ' failed'
        if #result.failed > 0 then
          line = line .. ' (' .. describe(result.failed) .. ')'
        end
        if result.unverified > 0 then
          line = line .. ', ' .. result.unverified .. ' unverified'
          unverified = true
        end
        if result.partial then
          local counted = result.buffed + result.already + result.skipped
            + #result.failed + result.unverified
          local left = math.max(0, result.considered - counted)
          line = line .. ' (partial), ' .. left .. ' not processed'
        end
        say(line)
      end
    end
    if unverified then
      say('unverified: the server sends no pet buffs; recheck them in the pet window.')
    end
    if reason then say('pass stopped early: ' .. reason .. '.') end
  end

  local function pet_name(pet)
    return pet.name or ('#' .. tostring(pet.id))
  end

  -- A pet the pass never reached still gets a line, so every listed pet is accounted for.
  local function unreached(first)
    for i = first, #job.pets do
      job.results[#job.results + 1] = {
        name = pet_name(job.pets[i]), unprocessed = true, not_processed = #job.buffs}
    end
  end

  -- End the running pass: restore the target, then report. A stop marks the current pet partial and
  -- accounts for the pets that were not reached.
  local function finish_pass(reason)
    local results, original = job.results, job.original
    local script_target = job.script_target
    if reason then
      if job.result and not job.pet_done then job.result.partial = true end
      if not job.unreached_done then
        -- The current pet has a result already unless it was never targeted; index is not advanced
        -- until the next pet starts. Index 0 means the pass stopped before its first pet.
        unreached(job.result and job.index + 1 or math.max(1, job.index))
      end
    end
    job = nil
    pcall(restore_target, original, script_target)
    local ok, err = pcall(report, results, reason)
    if not ok then say('pass failed: ' .. tostring(err)) end
  end

  local function finish_check()
    local original, script_target = job.original, job.script_target
    job = nil
    pcall(restore_target, original, script_target)
    say('check done.')
  end

  -- The current pet is finished: move on to the next one.
  local function next_pet()
    job.pet_done = true
    job.state = 'next_pet'
  end

  local function fail_gem(reason, retryable)
    if retryable and job.attempts < (job.buff.maybe_self and MAYBE_SELF_TRIES or MAX_TRIES) then
      job.state = 'retry'
      job.wait_until = now() + RETRY_GAP_MS
      return
    end
    job.result.failed[#job.result.failed + 1] = {name = job.buff.name, reason = reason}
    job.state = 'gems'
  end

  -- Why a Self-labelled buff did not land, and the session note when it went on the player.
  local function land_failure()
    local buff = job.buff
    if buff.maybe_self and own_buff(buff.name) and not job.own_before then
      self_skips[buff.id] = true
      return 'goes on you'
    end
    return 'did not land'
  end

  local function gem_landed(remember)
    local buff = job.buff
    if job.populated then
      job.result.buffed = job.result.buffed + 1
    else
      job.result.unverified = job.result.unverified + 1
    end
    if remember ~= false then
      memory[job.pet_id] = memory[job.pet_id] or {}
      memory[job.pet_id][buff.id] = now() + buff.duration * 1000
    end
    job.state = 'gems'
  end

  -- Send /cast for the current gem, after readiness, mana and range were checked.
  local function send_cast()
    local buff = job.buff
    if target_id() ~= job.pet_id then return fail_gem('pet gone', false) end
    job.attempts = job.attempts + 1
    if buff.maybe_self then job.own_before = own_buff(buff.name) end
    if not pcall(mq.cmd, '/cast ' .. buff.gem) then return fail_gem('busy casting', false) end
    job.cast_at = now()
    job.observed = false
    job.cast_done_at = nil
    job.land_until = nil
    job.observe_until = job.cast_at + CAST_OBSERVE_MS
    job.cast_deadline = job.cast_at + buff.cast_ms + CAST_GRACE_MS
    job.state = 'land'
  end

  local step

  -- Wait for the character to be free, then send the cast.
  local function step_busy()
    if target_id() ~= job.pet_id then return fail_gem('pet gone', false) end
    if casting_id() ~= 0 then
      if now() >= job.wait_until then return fail_gem('busy casting', false) end
      return
    end
    return send_cast()
  end

  -- Readiness, mana and range: checked before every try.
  local function step_preparing()
    local buff = job.buff
    if target_id() ~= job.pet_id then return fail_gem('pet gone', false) end
    -- The buff may have landed during the retry gap: do not cast it again.
    if job.populated and has_buff(buff.id) then return gem_landed(true) end
    if mq.TLO.Me.SpellReady(buff.gem)() ~= true then
      if job.wait_until == 0 then job.wait_until = now() + SPELL_READY_WAIT_MS end
      if now() < job.wait_until then return end
      return fail_gem('spell not ready', false)
    end
    local cost = cost_reason(buff)
    if cost then return fail_gem(cost, false) end
    job.state = 'busy'
    job.wait_until = now() + BUSY_WAIT_MS
    return step_busy()
  end

  -- A cast is out: with buff data the pet's list decides; blind trusts a cast that was seen. In blind
  -- mode a fizzle looks exactly like a landed cast, so it cannot be reported.
  local function step_land()
    local buff = job.buff
    local casting = casting_id() ~= 0
    if casting then job.observed = true end
    if job.populated then
      if target_id() == job.pet_id and has_buff(buff.id) then return gem_landed(true) end
      if not job.cast_done_at then
        if not casting then
          job.cast_done_at = now()
          job.land_until = now() + BUFF_WAIT_MS
        elseif now() >= job.cast_deadline then
          -- The cast overran its own time; still give the pet's buff list its wait.
          job.cast_done_at = now()
          job.land_until = now() + BUFF_WAIT_MS
        end
      end
      if job.cast_done_at and now() >= job.land_until then
        return fail_gem(land_failure(), true)
      end
      return
    end
    if job.observed then
      if not casting or now() >= job.cast_deadline then return gem_landed(true) end
      return
    end
    if now() < job.observe_until then return end
    if buff.cast_ms == 0 then return gem_landed(false) end
    if now() >= job.cast_deadline then
      return fail_gem('did not land', true)
    end
  end

  local function step_retry()
    if now() >= job.wait_until then
      job.wait_until = 0
      job.state = 'preparing'
    end
  end

  -- One gem: skip it when it is already there or cannot be cast, otherwise start a try.
  local function step_gems()
    while true do
      job.gem_i = job.gem_i + 1
      if job.gem_i > #job.buffs then return next_pet() end
      local buff = job.buffs[job.gem_i]
      if target_id() ~= job.pet_id then
        job.result.partial = true
        return finish_pass('pet ' .. job.result.name .. ' is gone')
      end
      if job.known[buff.id] then
        job.result.already = job.result.already + 1
      else
        local skip = cost_reason(buff)
        if skip == nil and buff.maybe_self then
          if not job.populated then
            skip = 'self or pet (no buff data)'
          elseif self_skips[buff.id] then
            skip = 'goes on you'
          end
        end
        if skip then
          job.result.skipped = job.result.skipped + 1
          job.result.skips[#job.result.skips + 1] = {name = buff.name, reason = skip}
        else
          say(job.result.name .. ': ' .. buff.name .. ' (missing).')
          job.buff = buff
          job.attempts = 0
          job.wait_until = 0
          job.state = 'preparing'
          return
        end
      end
    end
  end

  -- Target this pet and wait for its buffs; the tick returns until the target took.
  local function target_pet(pet)
    if not pcall(mq.cmd, '/target id ' .. pet.id) then return false end
    job.script_target = pet.id
    job.wait_until = now() + TARGET_WAIT_MS
    job.state = 'targeting'
    return true
  end

  local function begin_pet()
    local pet = job.pets[job.index]
    job.pet_id = pet.id
    job.pet_i, job.pet_n = job.index, #job.pets
    job.gem_i, job.gem_n = 0, #job.buffs
    job.pet_done = false
    job.result = nil
    if job.mode == 'check' then
      if not pet_alive(pet.id) then
        say(pet_name(pet) .. ': gone.')
        return
      end
    elseif not pet_alive(pet.id) then
      unreached(job.index + 1)
      job.unreached_done = true
      job.results[#job.results + 1] = {name = pet_name(pet), gone = true}
      return finish_pass('pet ' .. tostring(pet.name) .. ' is gone')
    end
    return target_pet(pet)
  end

  -- The target took (or the wait ran out): read the pet's buffs and decide.
  local function on_targeted()
    local pet = job.pets[job.index]
    if job.mode == 'check' then
      if not job.populated then
        say(pet_name(pet) .. ': the server sent no buff data.')
      else
        local present, missing = 0, {}
        for _, buff in ipairs(job.buffs) do
          if has_buff(buff.id) then
            present = present + 1
          else
            missing[#missing + 1] = buff.name
          end
        end
        if #missing == 0 then
          say(pet_name(pet) .. ': all present.')
        else
          say(pet_name(pet) .. ': ' .. #missing .. ' missing (' .. table.concat(missing, ', ')
            .. '), ' .. present .. ' present.')
        end
      end
      job.state = 'next_pet'
      return
    end
    local result = {name = pet_name(pet), considered = #job.buffs,
      buffed = 0, already = 0, skipped = 0, unverified = 0, failed = {}, skips = {}}
    job.results[#job.results + 1] = result
    job.result = result
    say(result.name .. ': checking ' .. #job.buffs .. ' buffs.')
    local known = job.populated and target_buffs() or {}
    local t = now()
    local remembered = memory[pet.id] or {}
    if not job.populated then
      if not job.warned[pet.id] then
        job.warned[pet.id] = true
        say('the server sends no buffs for ' .. result.name
          .. '; casting blind and remembering only what it casts.')
      end
      -- A cast this session made, still inside the spell's own duration, counts as known.
      for id, expiry in pairs(remembered) do
        if expiry > t then known[id] = true end
      end
    end
    job.known = known
    job.state = 'gems'
  end

  local function step_targeting()
    local pet = job.pets[job.index]
    if target_id() == pet.id and mq.TLO.Target.BuffsPopulated() == true then
      job.populated = true
      return on_targeted()
    end
    if now() < job.wait_until then return end
    if target_id() ~= pet.id then
      if job.mode == 'check' then
        say(pet_name(pet) .. ': gone.')
        job.state = 'next_pet'
        return
      end
      unreached(job.index + 1)
      job.unreached_done = true
      job.results[#job.results + 1] = {name = pet_name(pet), gone = true}
      return finish_pass('pet ' .. tostring(pet.name) .. ' is gone')
    end
    job.populated = false
    return on_targeted()
  end

  local function step_next_pet()
    job.index = job.index + 1
    if job.index > #job.pets then
      if job.mode == 'check' then return finish_check() end
      return finish_pass(nil)
    end
    return begin_pet()
  end

  step = function()
    local state = job.state
    if state == 'next_pet' then
      step_next_pet()
    elseif state == 'targeting' then
      step_targeting()
    elseif state == 'gems' then
      step_gems()
    elseif state == 'preparing' then
      step_preparing()
    elseif state == 'busy' then
      step_busy()
    elseif state == 'land' then
      step_land()
    elseif state == 'retry' then
      step_retry()
    end
  end

  -- A dry run over every pet: target each one, read its buffs and say what is missing, without
  -- casting or remembering anything. Targets and restores like a pass.
  local function start_check(pets, buffs)
    say('checking ' .. #pets .. ' pets.')
    if #buffs == 0 then say('no lasting beneficial buffs on the spell bar.') end
    return {
      mode = 'check', state = 'next_pet', index = 0, pets = pets, buffs = buffs,
      pet_i = 0, pet_n = #pets, gem_i = 0, gem_n = #buffs,
      original = target_id(), deadline = now() + CAP_MS, results = {},
    }
  end

  local function start_pass(pets, buffs)
    local names = {}
    for _, pet in ipairs(pets) do names[#names + 1] = pet_name(pet) end
    say(#pets .. ' pets: ' .. table.concat(names, ', ') .. '.')
    local buff_names = {}
    for _, buff in ipairs(buffs) do buff_names[#buff_names + 1] = buff.name end
    say(#buffs .. ' buffs: ' .. table.concat(buff_names, ', '))
    prune_memory()
    return {
      mode = 'pass', state = 'next_pet', index = 0, pets = pets, buffs = buffs,
      pet_i = 0, pet_n = #pets, gem_i = 0, gem_n = #buffs,
      original = target_id(), deadline = now() + CAP_MS, results = {}, warned = {},
    }
  end

  local function start_job(mode)
    local pets = player_pets()
    if not pets then
      say('this client has no hs.spawns; cannot list the pets.')
      return
    end
    if #pets == 0 then
      say('no pets.')
      return
    end
    local buffs = buff_gems()
    if mode == 'pass' and #buffs == 0 then
      say('no lasting beneficial buffs on the spell bar.')
      return
    end
    job = mode == 'check' and start_check(pets, buffs) or start_pass(pets, buffs)
    job.stop = false
    lastTick = now() - TICK_MS -- the first tick runs right after the command
  end

  local function begin(mode)
    if not in_game() then
      say('not in game; nothing to do.')
      return
    end
    if mq.TLO.Me.Dead() == true then
      say('you are dead; nothing to do.')
      return
    end
    if mode == 'pass' and mq.TLO.Me.Sitting() == true then
      say('you are sitting; stand up first.')
      return
    end
    start_job(mode)
  end

  -- /petbuffs list: what a pass would see, without casting or changing the target.
  local function list_pets()
    local pets = player_pets()
    if not pets then
      say('this client has no hs.spawns; cannot list the pets.')
      return
    end
    if #pets == 0 then
      say('no pets.')
      return
    end
    local focused = tonumber(mq.TLO.Me.Pet.ID()) or 0
    say(#pets .. ' pets:')
    for _, pet in ipairs(pets) do
      local line = pet_name(pet) .. ' (id ' .. pet.id
      local distance = tonumber(mq.TLO.Spawn('id ' .. pet.id).Distance())
      if distance then
        line = line .. string.format(', %.0fm', distance)
      end
      line = line .. ')'
      if pet.id == focused then line = line .. ' (focused)' end
      say(line)
    end
    local buffs = buff_gems()
    if #buffs == 0 then
      say('no lasting beneficial buffs on the spell bar.')
    else
      local names = {}
      for _, buff in ipairs(buffs) do names[#names + 1] = buff.name end
      say(#buffs .. ' buff gems: ' .. table.concat(names, ', '))
    end
    -- Every gem holding a spell gets a verdict, so a filtered-out buff is never invisible.
    local count = tonumber(mq.TLO.Me.NumGems()) or 0
    for gem = 1, count do
      local spell = mq.TLO.Me.Gem(gem)
      if spell() ~= nil then
        local verdict, maybe_self = gem_verdict(spell)
        say('gem ' .. gem .. ' ' .. (spell.Name() or '?') .. ': '
          .. (verdict or (maybe_self and 'self or pet') or 'buff'))
      end
    end
  end

  local function command(a)
    a = (a or ''):lower()
    local sub = a:match('^(%S*)')
    if sub == '' or sub == 'start' then
      if job then
        say('a pass is already running.')
      else
        say('starting a pass.')
        local ok, err = pcall(begin, 'pass')
        if not ok then say('pass failed: ' .. tostring(err)) end
      end
    elseif sub == 'check' or sub == 'dry' then
      if job then
        say('a pass is already running.')
      else
        say('starting a check.')
        local ok, err = pcall(begin, 'check')
        if not ok then say('check failed: ' .. tostring(err)) end
      end
    elseif sub == 'stop' then
      if job then
        job.stop = true
        say('stopping at the next step.')
      else
        say('idle.')
      end
    elseif sub == 'status' then
      if job then
        say('pet ' .. job.pet_i .. '/' .. job.pet_n .. ', gem ' .. job.gem_i .. '/' .. job.gem_n)
      else
        say('idle.')
      end
    elseif sub == 'list' then
      local ok, err = pcall(list_pets)
      if not ok then say('list failed: ' .. tostring(err)) end
    else
      say('usage: /petbuffs [start | stop | status | list | check]')
    end
  end

  -- Idle needs no settings read or protected call. An option that was turned off during a pass stops
  -- it at the next tick, the way /petbuffs stop does.
  local function tick()
    if not job then return end
    local ok, err = pcall(function()
      if not enabled() then job.stop = true end
      local t = now()
      if t - lastTick < TICK_MS then return end
      lastTick = t
      local reason = blocked()
      if reason then
        if job.mode == 'check' then return finish_check() end
        return finish_pass(reason)
      end
      step()
    end)
    if not ok then
      local mode, original = job and job.mode, job and job.original
      local script_target = job and job.script_target
      job = nil
      pcall(restore_target, original, script_target)
      say((mode == 'check' and 'check' or 'pass') .. ' failed: ' .. tostring(err))
    end
  end

  return { tick = tick, command = command }
end

return M
