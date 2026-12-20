-- Wanderer_bhaptics
-- UE4SS Lua mod for Wanderer: The Fragments of Fate (Mighty Eyes, Unreal Engine 5.2)
-- Triggers haptic feedback on bHaptics devices via bhaptics_wrapper.dll
--
-- Needs UE4SS 4.0.0 or newer.

local APP_ID  = "6b2817b0e496b30e8851f749"
local API_KEY = "O6BQvZ7kDFAjPoNxalBv"

local MOD_VERSION = "1.0.1"   -- keep in sync with the release tag (v1.0.1)
local MOD_TAG     = "[Wanderer_bhaptics] "
local DEBUG       = false     -- true: log hooks, effects, held things and new classes. Set to false for a release!

-- ─── Tuning ───────────────────────────────────────────────────────────────────

local POLL_INTERVAL_MS = 2000   -- how often we look for the player / newly loaded blueprints
local HEARTBEAT_MS     = 1000   -- low-health heartbeat interval
local LOW_HEALTH       = 0.3    -- share of max health below which the heartbeat plays

-- Damage: the intensity grows with the share of max health that a hit takes
local DAMAGE_MIN_INTENSITY = 0.4
local DAMAGE_FULL_AT       = 0.25
local DAMAGE_PAUSE_MS      = 80     -- pellets hit several times within this time

local EXPLOSION_RADIUS        = 3000   -- cm, if the explosion doesn't have its own haptic range
local EXPLOSION_MIN_INTENSITY = 0.3

local LAND_MIN_SPEED   = 250    -- cm/s, slower landings are ignored

local CROUCH_DOWN      = 0.70   -- share of the standing head height: below = crouched
local CROUCH_UP        = 0.82   -- above = standing again
local CROUCH_LOWEST    = 0.30   -- nobody is that low: the player is in the air
local CROUCH_QUIET_MS  = 1000   -- after jumping, landing, climbing, swimming

local MELEE_MIN_SPEED  = 120    -- cm/s, slower hands only touch things
local MELEE_FULL_SPEED = 500
local MELEE_MIN_INTENSITY = 0.1  -- at MELEE_MIN_SPEED, rising to 1.0 at MELEE_FULL_SPEED
local MELEE_MAX_SPEED  = 3000   -- faster hands have been moved by the game
local MELEE_PAUSE_MS   = 150

local RECOIL_OFF_HAND  = 0.6    -- factor for the supporting hand

-- Bow: an arrow that is let go and gets away from the hand has been shot
local ARROW_FLIES      = 60     -- cm within the time below; a dropped arrow only falls some 20 cm
local ARROW_CHECK_MS   = 200
local BOW_MIN_DRAW     = 25     -- cm between the hands
local BOW_FULL_DRAW    = 70

local HAND_TICK_MS     = 50
local STATE_TICK_MS    = 100
local WARP_QUIET_MS    = 4000   -- after arriving: the game puts the things back into the watch
local WARP_TIMEOUT_MS  = 120000 -- a time travel that never arrived
local LOAD_TIMEOUT_MS  = 60000  -- the same for loading a saved game, or a part of a level
local BACKPACK_MS      = 1500   -- the backpack stores and returns things within this time
local TRIP_MAX_MS      = 180000 -- safety: no trip is longer than this

local NONE = -1000000           -- a time that is long ago

-- ─── Logging ──────────────────────────────────────────────────────────────────

local function Log(msg)
    print(MOD_TAG .. tostring(msg) .. "\n")
end

local function Debug(fmt, ...)
    if DEBUG then Log(string.format(fmt, ...)) end
end

local reportedErrors = {}
local function LogOnce(msg)
    if reportedErrors[msg] then return end
    reportedErrors[msg] = true
    Log(msg)
end

if LoopInGameThreadWithDelay == nil or ExecuteInGameThreadWithDelay == nil then
    Log("ERROR: This mod needs UE4SS 4.0.0 or newer.")
    return
end

-- ─── Load wrapper ─────────────────────────────────────────────────────────────

local ok, bhaptics = pcall(require, "bhaptics_wrapper")
if not ok then
    Log("ERROR: Could not load bhaptics_wrapper.dll")
    Log(tostring(bhaptics))
    return
end

-- ─── bHaptics play helpers ────────────────────────────────────────────────────
-- Event names are CamelCase here for readability; the wrapper converts them to
-- lower case before they go to the SDK.

-- Effect(name [, intensity, angleX])
local function Effect(eventName, intensity, angleX)
    intensity = intensity or 1.0
    angleX    = (angleX or 0.0) % 360
    Debug("Effect %s (intensity %.2f, angle %.0f)", eventName, intensity, angleX)
    local reqId = bhaptics.play_param(eventName, 0, intensity, 1.0, angleX, 0.0)
    if type(reqId) == "number" and reqId < 0 then
        LogOnce("Could not play '" .. eventName:lower() .. "' - does the event exist in the developer portal?")
    end
end

-- For states that go on for a while: plays again when the pattern is over
local function EffectWhile(eventName, intensity)
    if bhaptics.is_playing_by_event_id(eventName:lower()) then return end
    Effect(eventName, intensity)
end

local function Stop(eventName)
    local ran, err = pcall(bhaptics.stop_by_event_id, eventName:lower())
    if not ran then LogOnce("Could not stop '" .. eventName:lower() .. "': " .. tostring(err)) end
end

-- ─── Connect to bHaptics Player ───────────────────────────────────────────────

local function Connect()
    local initOk, initErr = bhaptics.registry_and_init(API_KEY, APP_ID, "{}")
    if not initOk then
        Log("ERROR: Init failed: " .. tostring(initErr))
        return
    end
    Log("Connected.")
    ExecuteInGameThreadWithDelay(500, function() Effect("HeartBeat") end)
end

if bhaptics.is_player_installed() and not bhaptics.is_player_running() then
    Log("bHaptics Player not running, launching it...")
    bhaptics.launch_player(true)
    ExecuteInGameThreadWithDelay(3000, Connect)
else
    Connect()
end

-- ─── General helpers ──────────────────────────────────────────────────────────

local function Clamp(v, lo, hi)
    return math.max(lo, math.min(hi, v))
end

local function NowMs()
    return os.clock() * 1000
end

-- True if the same key was used less than ms ago
local lastUse = {}
local function Throttled(key, ms)
    local now = NowMs()
    if lastUse[key] and now - lastUse[key] < ms then return true end
    lastUse[key] = now
    return false
end

local function IsValid(obj)
    if obj == nil then return false end
    local ran, valid = pcall(function() return obj:IsValid() end)
    return ran and valid == true
end

-- Value of a hook parameter, nil if it can't be read
local function Get(param)
    if param == nil then return nil end
    local ran, value = pcall(function() return param:get() end)
    if ran then return value end
    return nil
end

-- Object property, nil if it isn't a valid object
local function Prop(obj, name)
    local ran, value = pcall(function() return obj[name] end)
    if ran and IsValid(value) then return value end
    return nil
end

-- Number or boolean property, nil if there is none
local function Value(obj, name)
    local ran, value = pcall(function() return obj[name] end)
    if ran and (type(value) == "number" or type(value) == "boolean") then return value end
    return nil
end

-- Copies X/Y/Z out of whatever UE4SS hands us (struct userdata or table)
local function ToVector(v)
    if v == nil then return nil end
    local ran, x, y, z = pcall(function() return v.X, v.Y, v.Z end)
    if ran and type(x) == "number" and type(y) == "number" and type(z) == "number" then
        return { X = x, Y = y, Z = z }
    end
    return nil
end

local function Length(v)
    return math.sqrt(v.X * v.X + v.Y * v.Y + v.Z * v.Z)
end

local function ActorLocation(actor)
    if not IsValid(actor) then return nil end
    local ran, location = pcall(function() return actor:K2_GetActorLocation() end)
    return ran and ToVector(location) or nil
end

-- Class name and full path of an object
local function NameOf(obj)
    if not IsValid(obj) then return nil, nil end
    local ran, name = pcall(function() return obj:GetFullName() end)
    if not ran or type(name) ~= "string" then return nil, nil end
    return name:match("^(%S+)%s+(.+)$")
end

local function PathOf(obj)
    local _, path = NameOf(obj)
    return path
end

local function ShortName(path)
    return path and path:match("[^./:]+$") or "nothing"
end

-- ─── Player ───────────────────────────────────────────────────────────────────
-- Only object paths are kept between frames, never the objects themselves: a
-- stale object reference can crash the game after a level change.
-- The player pawn stays the same during time travel, only the levels change.

local SIDES = { "L", "R" }
local HAND_NAMES = { L = "LeftPhoxHand", R = "RightPhoxHand" }

local playerPath = nil
local hands      = { L = {}, R = {} }   -- path, item, class, component, fixed
local warpingAt  = nil                  -- time the current time travel began
local loadingAt  = nil                  -- time the game began to load (also for the main menu)
local arrivedAt  = NONE
local movedAt    = NONE                 -- last time the player was not just standing around

local function Player()
    if playerPath == nil then return nil end
    local player = StaticFindObject(playerPath)
    if IsValid(player) then return player end
    return nil
end

local function IsPlayer(obj)
    return playerPath ~= nil and PathOf(obj) == playerPath
end

local function IsWarping()
    return warpingAt ~= nil and NowMs() - warpingAt < WARP_TIMEOUT_MS
        or loadingAt ~= nil and NowMs() - loadingAt < LOAD_TIMEOUT_MS
end

-- Not during a time travel or while loading, and not right after it
local function Settled()
    return not IsWarping() and NowMs() - arrivedAt > WARP_QUIET_MS
end

local function Health()
    local player = Player()
    return player and Prop(player, "HealthComponent")
end

local function IsDead()
    local health = Health()
    if health == nil then return false end
    local ran, dead = pcall(function() return health:IsDeadOrDying() end)
    return ran and dead == true
end

-- Where the player's head is
local function HeadLocation(player)
    local ran, location = pcall(function() return player:GetCameraLocation() end)
    return ran and ToVector(location) or ActorLocation(player)
end

-- bHaptics angle of a location as seen by the player.
-- 0 = front, counter-clockwise: 90 = left, 180 = back, 270 = right
local function VestAngleTo(location)
    local player = Player()
    local from = player and HeadLocation(player)
    if location == nil or from == nil then return nil end
    local dx, dy = location.X - from.X, location.Y - from.Y
    if math.sqrt(dx * dx + dy * dy) < 20 then return nil end
    local ran, yaw = pcall(function() return player.Camera:K2_GetComponentRotation().Yaw end)
    if not ran or type(yaw) ~= "number" then return nil end
    return (yaw - math.deg(math.atan(dy, dx))) % 360
end

-- ─── Time travel ──────────────────────────────────────────────────────────────

local tripping = nil        -- time a trip began

local function OnWarpInitiated()
    warpingAt = NowMs()
    tripping = nil
    if not Throttled("TimeTravel", 5000) then Effect("TimeTravel") end
end

local function OnWarped()
    warpingAt, arrivedAt = nil, NowMs()
    if not Throttled("Arrive", 3000) then Effect("Arrive") end
end

-- Only for the log: what else the game tells about traveling
local function Report(name)
    return function(_, first)
        local value = Get(first)
        Debug("Game: %s%s", name, (type(value) == "number" or type(value) == "boolean") and " " .. tostring(value) or "")
    end
end

-- EPhoxTravelType: 2 = time travel (see above), 3 = loading a saved game, the menu or the next
-- part of a level. The game fills or empties the watch and moves the player meanwhile.
local TRAVEL_LOADING = 3

local function OnEnterTravel(Context, TravelType)
    local kind = Get(TravelType)
    Debug("Game: enter travel mode %s", tostring(kind))
    if kind == TRAVEL_LOADING then loadingAt = NowMs() end
end

local function OnExitTravel(Context, TravelType)
    local kind = Get(TravelType)
    Debug("Game: exit travel mode %s", tostring(kind))
    if kind == TRAVEL_LOADING then loadingAt, arrivedAt = nil, NowMs() end
end

local function OnTeleport()
    if IsWarping() or Throttled("Teleport", 200) then return end
    Effect("Teleport")
end

-- ─── Damage and death ─────────────────────────────────────────────────────────

local electrocutedAt = NONE

-- "Damage.Type.Fire", ... from a gameplay tag container
local function TagsOf(container)
    local names = {}
    pcall(function()
        local tags = container.GameplayTags
        for i = 1, tags:GetArrayNum() do names[#names + 1] = tags[i].TagName:ToString() end
    end)
    return table.concat(names, ", ")
end

local function Electrocuted(source)
    electrocutedAt = NowMs()
    Debug("Electrocuted (%s)", source)
    if not Throttled("Electrocuted", 700) then Effect("Electrocuted") end
end

local function OnDamage(Context, HealthComponent, Damage, Instigator, Causer)
    if not IsPlayer(Get(Context)) then return end
    local damage = Get(Damage)
    if type(damage) ~= "number" or damage == 0 then return end
    damage = math.abs(damage)

    local maxHealth
    pcall(function() maxHealth = Health():GetMaxHealth() end)
    if type(maxHealth) ~= "number" or maxHealth <= 0 then maxHealth = 100 end

    local causer, instigator = Get(Causer), Get(Instigator)
    local angle = not IsPlayer(causer) and VestAngleTo(ActorLocation(causer))
        or not IsPlayer(instigator) and VestAngleTo(ActorLocation(instigator)) or nil
    Debug("Lost %.1f of %.0f health, caused by %s / %s, %s", damage, maxHealth, ShortName(PathOf(causer)),
        ShortName(PathOf(instigator)), angle and string.format("angle %.0f", angle) or "no direction")
    -- Drowning and electricity have their own effects
    if NowMs() - electrocutedAt < 300 then return end
    local player = Player()
    if player ~= nil and Value(player, "bUnderwater") == true and angle == nil then return end
    if Throttled("Impact", DAMAGE_PAUSE_MS) then return end
    local share = Clamp(damage / (maxHealth * DAMAGE_FULL_AT), 0, 1)
    Effect("Impact", DAMAGE_MIN_INTENSITY + (1 - DAMAGE_MIN_INTENSITY) * share, angle)
end

-- The game rumbles the controllers for a certain kind of damage
local function OnDamageHaptic(Context, Tags)
    if not IsPlayer(Get(Context)) then return end
    local tags = TagsOf(Get(Tags))
    Debug("Damage tags: %s", tags)
    if tags:lower():find("electr", 1, true) then Electrocuted("damage") end
end

local function OnElectrocutedCue(Context, Target)
    if IsPlayer(Get(Target)) then Electrocuted("cue") end
end

local function OnDeath(Context)
    if not IsPlayer(Get(Context)) then return end
    if not Throttled("Death", 3000) then Effect("Death") end
end

-- ─── Explosions ───────────────────────────────────────────────────────────────

local function Explosion(distance, radius)
    Debug("Explosion at %.0f cm, range %.0f cm", distance, radius)
    if distance > radius or Throttled("Explosion", 150) then return end
    Effect("ExplosionNearby", 1 - (1 - EXPLOSION_MIN_INTENSITY) * distance / radius)
end

local function OnExplosion(Context)
    local explosion = Get(Context)
    local player = Player()
    local at, from = ActorLocation(explosion), player and HeadLocation(player)
    if at == nil or from == nil then return end
    local radius = math.max(Value(explosion, "HapticMaximumDistance") or 0, EXPLOSION_RADIUS)
    Explosion(Length({ X = at.X - from.X, Y = at.Y - from.Y, Z = at.Z - from.Z }), radius)
end

local function OnBombInRange(Context)
    if IsPlayer(Get(Context)) then Explosion(0, EXPLOSION_RADIUS) end
end

-- ─── Hook registration ────────────────────────────────────────────────────────
-- Nothing is hooked at startup. A poll loop waits until the player exists, then
-- registers every hook whose class is loaded. Classes that load later are picked
-- up on a later pass.
-- Every hook is registered only once: UE4SS 4 finds hooks by the function's name,
-- so they keep working when the class is loaded again.

local HOOKS      = {}   -- { path, callback }, filled below
local registered = {}   -- path -> true
local failed     = {}   -- path -> how often it failed. A class that is still loading can't be hooked yet.
local MAX_TRIES  = 15

-- Errors in a callback are logged once. Never returns a value, because UE4SS
-- would use it as the return value of the hooked function.
local function Safe(path, callback)
    return function(...)
        local ran, err = pcall(callback, ...)
        if not ran then LogOnce("Error in hook " .. path .. ": " .. tostring(err)) end
    end
end

local function Hook(path, callback)
    if registered[path] or (failed[path] or 0) >= MAX_TRIES then return false end
    local ran, err = pcall(RegisterHook, path, Safe(path, callback))
    if ran then
        registered[path] = true
        Debug("Hooked %s", path)
    else
        failed[path] = (failed[path] or 0) + 1
        if failed[path] == MAX_TRIES then
            Log("Hook failed: " .. path .. " (" .. tostring(err):match("^[^\r\n]*") .. ")")
        end
    end
    return ran
end

-- ─── Hands: holding, climbing, guns, melee ────────────────────────────────────

local function SideOfHand(handObj)
    local path = PathOf(handObj)
    for _, side in ipairs(SIDES) do
        if path ~= nil and hands[side].path == path then return side end
    end
    return nil
end

local function OnFire(Context)
    local gun = Get(Context)
    local path = PathOf(gun)
    -- The gun and its parent class both end up here for one shot
    if path == nil then return end
    local main = PathOf(Prop(gun, "GrabbableComponent"))
    local held = false
    for _, side in ipairs(SIDES) do
        if hands[side].item == path then held = true end
    end
    if not held or Throttled("Fire " .. path, 45) then return end
    local both = hands.L.item == path and hands.R.item == path
    for _, side in ipairs(SIDES) do
        if hands[side].item == path then
            local support = both and hands[side].component ~= main
            Effect("Recoil_" .. side, support and RECOIL_OFF_HAND or 1.0)
        end
    end
end

-- Every weapon can have its own OnFire. They are hooked when the player takes one for
-- the first time, so this also works for weapons that nobody has listed here.
-- The bow doesn't have that function, see BowTick.
local knownClasses = {}
local kinds = {}            -- class name -> "bow" or "arrow"
local function LearnClass(itemObj, className)
    if className == nil or knownClasses[className] then return end
    knownClasses[className] = true
    local chain, found, ranged = {}, {}, false
    pcall(function()
        local class = itemObj:GetClass()
        for _ = 1, 20 do
            if not IsValid(class) then break end
            local path = PathOf(class)
            chain[#chain + 1] = ShortName(path)
            if path == "/Script/Wanderer.PhoxRangedWeapon" then ranged = true end
            if path == "/Script/Wanderer.PhoxBow" then kinds[className] = "bow" end
            if ShortName(path):find("Arrow", 1, true) then kinds[className] = kinds[className] or "arrow" end
            if path:sub(1, 8) ~= "/Script/" and IsValid(StaticFindObject(path .. ":OnFire")) then
                found[#found + 1] = path .. ":OnFire"
            end
            class = class:GetSuperStruct()
        end
    end)
    Debug("New thing: %s", table.concat(chain, " > "))
    if not ranged or kinds[className] == "bow" then return end
    if #found == 0 then Debug("Can't detect shots of %s", className) end
    for _, path in ipairs(found) do
        if not registered[path] then
            HOOKS[#HOOKS + 1] = { path, OnFire }
            Hook(path, OnFire)
        end
    end
end

local function HandSpeed(handObj)
    local ran, velocity = pcall(function() return handObj:GetControllerVelocity() end)
    local v = ran and ToVector(velocity)
    return v and Length(v) or nil
end

-- The game's own rumble when something in the hand hits something else
local function MeleeHit(handObj, source, force)
    local side = SideOfHand(handObj)
    if side == nil or not Settled() then return end
    local speed = HandSpeed(handObj)
    if speed ~= nil and speed > MELEE_MAX_SPEED then return end
    local slow = speed ~= nil and speed < MELEE_MIN_SPEED
    if Throttled((slow and "Touch" or "Melee") .. side, slow and 1000 or MELEE_PAUSE_MS) then return end
    Debug("Hit %s: %s with %s, force %s, hand %s cm/s", side, source, ShortName(hands[side].item),
        type(force) == "number" and string.format("%.0f", force) or "?", speed and string.format("%.0f", speed) or "?")
    if slow then return end
    local share = speed and Clamp((speed - MELEE_MIN_SPEED) / (MELEE_FULL_SPEED - MELEE_MIN_SPEED), 0, 1) or 0.5
    Effect("MeleeHit_" .. side, MELEE_MIN_INTENSITY + (1 - MELEE_MIN_INTENSITY) * share)
end

local function OnItemImpact(Context, Force)
    MeleeHit(Get(Context), "impact", Get(Force))
end

local function OnHandImpact(Context)
    local handObj = Get(Context)
    local side = SideOfHand(handObj)
    -- Climbing and touching also count as an impact of the empty hand
    if side ~= nil and not hands[side].fixed then MeleeHit(handObj, "hand", nil) end
end

local function IsClimbing(player)
    return Value(player, "bIsClimbing") == true
end

-- ─── Bow ──────────────────────────────────────────────────────────────────────

local shot = nil            -- the arrow that has just been let go: path, from, draw, bow, at

local function Distance(a, b)
    return a and b and Length({ X = a.X - b.X, Y = a.Y - b.Y, Z = a.Z - b.Z }) or nil
end

-- The hand itself stays at the player's feet, only its parts move
local function ControllerLocation(player, side)
    local controller = Prop(Prop(player, HAND_NAMES[side]), "MotionController")
    if controller == nil then return nil end
    local ran, location = pcall(function() return controller:K2_GetComponentLocation() end)
    return ran and ToVector(location) or nil
end

-- from: where the arrow was while the hand still had it
local function OnArrowLetGo(player, side, arrow, from)
    local bow = side == "L" and "R" or "L"
    if hands[bow].kind ~= "bow" or not Settled() then return end
    local draw = Distance(ControllerLocation(player, side), ControllerLocation(player, bow))
    shot = { path = arrow, from = from, draw = draw or 0, bow = bow, at = NowMs() }
end

local function BowTick()
    if shot == nil then return end
    local arrow = ActorLocation(StaticFindObject(shot.path))
    local way, time = Distance(arrow, shot.from), NowMs() - shot.at
    local drawn = shot.draw >= BOW_MIN_DRAW
    local flies = way ~= nil and way >= ARROW_FLIES + (drawn and 0 or ARROW_FLIES)
    -- The arrow is gone, or hasn't even fallen: the game has shot another one instead
    local replaced = drawn and (way == nil or time >= ARROW_CHECK_MS and way < 5)
    if hands.L.item == shot.path or hands.R.item == shot.path then flies, replaced, time = false, false, ARROW_CHECK_MS end
    if not flies and not replaced and time < ARROW_CHECK_MS then return end
    Debug("Arrow let go: %s, %s cm after %.0f ms, hands %.0f cm apart", (flies or replaced) and "shot" or "dropped",
        way and string.format("%.0f", way) or "gone", time, shot.draw)
    if flies or replaced then
        local share = Clamp((shot.draw - BOW_MIN_DRAW) / (BOW_FULL_DRAW - BOW_MIN_DRAW), 0, 1)
        Effect("Bow_Release_" .. shot.bow, 0.5 + 0.5 * share)
    end
    shot = nil
end

local function HandTick()
    local player = Player()
    if player == nil then return end
    for _, side in ipairs(SIDES) do
        local handObj, hand = Prop(player, HAND_NAMES[side]), hands[side]
        if handObj ~= nil then
            hand.path = PathOf(handObj)
            local grabbing = Prop(handObj, "GrabbingImplementation")
            local component = grabbing and Prop(grabbing, "BaseGrabbableComponent")
            local componentClass, componentPath = NameOf(component)
            if componentPath ~= hand.component then
                hand.component, hand.grabbedAt = componentPath, NowMs()
                local itemObj
                if component ~= nil then pcall(function() itemObj = component:GetOwner() end) end
                local className, itemPath = NameOf(itemObj)
                local oldKind, oldItem = hand.kind, hand.item
                hand.item = itemPath
                hand.fixed = componentPath ~= nil and componentClass:find("Movable", 1, true) == nil
                hand.climbed = componentPath == nil or not hand.fixed
                Debug("Hand %s: %s%s", side, componentPath and ShortName(itemPath) or "empty",
                    componentPath and " (" .. componentClass .. ")" or "")
                if itemObj ~= nil then LearnClass(itemObj, className) end
                hand.kind = className and kinds[className]
                if oldKind == "arrow" and itemPath == nil then
                    OnArrowLetGo(player, side, oldItem, hand.arrowAt)
                end
            end
            hand.arrowAt = hand.kind == "arrow" and ActorLocation(StaticFindObject(hand.item)) or nil
            -- The player starts to climb a moment after the hand has taken the hold
            if hand.climbed == false and IsClimbing(player) then
                hand.climbed = true
                if NowMs() - hand.grabbedAt < 500 and not IsWarping() then Effect("ClimbGrab_" .. side) end
            end
        end
    end
    BowTick()
end

-- ─── Movement ─────────────────────────────────────────────────────────────────

local function OnJump(Context)
    if not IsPlayer(Get(Context)) then return end
    movedAt = NowMs()
    if IsWarping() or Throttled("Jump", 300) then return end
    Effect("Jump")
end

local function OnLanded(Context, LandingHitResult, Velocity)
    if not IsPlayer(Get(Context)) then return end
    movedAt = NowMs()
    local speed = Get(Velocity)
    Debug("Landed, velocity %s", tostring(speed))
    if not Settled() or type(speed) == "number" and math.abs(speed) < LAND_MIN_SPEED then return end
    if not Throttled("Land", 300) then Effect("Land") end
end

local standing   = nil      -- head height while standing
local lastHeight = 0
local crouched   = false

-- Both the button and ducking for real: the head gets closer to the feet
local function CrouchTick(player)
    if IsClimbing(player) or Value(player, "bInWater") == true or not Settled() then
        movedAt = NowMs()
        if IsWarping() then standing, crouched = nil, false end
        return
    end
    local height
    pcall(function() height = player:GetCameraLocation().Z - player:GetPhysicsPawnLocation().Z end)
    if type(height) ~= "number" or height < 20 or height > 260 then return end
    -- EPlayerMovementStates, 4 = falling
    local state = Value(player, "MovementState")
    if type(state) == "number" and math.floor(state) & 4 ~= 0 then movedAt = NowMs() end
    if NowMs() - movedAt < CROUCH_QUIET_MS then return end
    local steady = math.abs(height - lastHeight) < 5
    lastHeight = height
    if steady and (standing == nil or height > standing) then
        if standing == nil then Debug("Head height %.0f cm", height) end
        standing = height
    end
    if standing == nil then return end
    local share = height / standing
    if share < CROUCH_LOWEST then return end
    if not crouched and share < CROUCH_DOWN then
        crouched = true
        Debug("Crouched at %.0f of %.0f cm, game value %s", height, standing, tostring(Value(player, "PlayerCrouch")))
        Effect("Crouch")
    elseif crouched and share > CROUCH_UP then
        crouched = false
        Debug("Standing at %.0f of %.0f cm, game value %s", height, standing, tostring(Value(player, "PlayerCrouch")))
        Effect("UnCrouch")
    end
end

-- ─── Water ────────────────────────────────────────────────────────────────────

local underwater, drowning = nil, false

local function WaterTick(player)
    local now = Value(player, "bUnderwater") == true
    if now ~= underwater then
        if underwater ~= nil then Debug("Underwater: %s", tostring(now)) end
        underwater = now
    end
    local isDrowning, progress = false, nil
    if now and not IsDead() then
        -- Results of blueprint functions come back in a table
        local result = {}
        local ran, err = pcall(function() player:IsDrowning(result) end)
        if not ran then LogOnce("IsDrowning failed: " .. tostring(err)) end
        isDrowning = result.Drowning == true
        if isDrowning then
            local more = {}
            pcall(function() player:GetDrowningProgress(more) end)
            progress = type(more.Progress) == "number" and more.Progress or nil
        end
    end
    if isDrowning ~= drowning then
        drowning = isDrowning
        Debug("Drowning: %s, progress %s", tostring(drowning), tostring(progress))
        if not drowning then Stop("Drowning") end
    end
    if drowning then EffectWhile("Drowning", 0.4 + 0.6 * Clamp(progress or 1, 0, 1)) end
end

-- ─── Hallucinations ───────────────────────────────────────────────────────────

local function StartTrip(source)
    return function()
        Debug("Trip starts (%s)", source)
        if tripping == nil then tripping = NowMs() end
    end
end

local function EndTrip(source)
    return function()
        Debug("Trip ends (%s)", source)
        tripping = nil
    end
end

local tripPlayed = false
local function TripTick(player)
    if tripping ~= nil and NowMs() - tripping > TRIP_MAX_MS then tripping = nil end
    local active = (tripping ~= nil or Value(player, "bIsTripping") == true) and not IsWarping() and not IsDead()
    if active then
        EffectWhile("Hallucinating")
    elseif tripPlayed then
        Stop("Hallucinating")
    end
    tripPlayed = active
end

-- ─── Watch and backpack ───────────────────────────────────────────────────────

local backpackAt = { L = NONE, R = NONE }       -- time each hand has used the backpack
local slotSide   = { [3] = "R", [7] = "L" }     -- slots that the backpack uses for each shoulder
local slots      = nil      -- what is in the slots of the watch, nil = not known yet
local artefact   = nil      -- what is in the bottom of the watch: path, false = nothing, nil = not known yet
local attached   = nil      -- the watch is in its socket

local function OnBackpack(Context, Hand, Item, Pocket)
    local side = SideOfHand(Get(Hand))
    Debug("Backpack used, hand %s, pocket %s", tostring(side), tostring(Get(Pocket)))
    if side ~= nil then backpackAt[side] = NowMs() end
end

-- Hand that has just used the backpack, nil if it wasn't the backpack
local function BackpackSide(slot, ms)
    local now = NowMs()
    local left, right = now - backpackAt.L < ms, now - backpackAt.R < ms
    if left and right then
        return slot and slotSide[slot] or (backpackAt.L > backpackAt.R and "L" or "R")
    end
    local side = left and "L" or right and "R" or nil
    if side ~= nil and slot ~= nil then slotSide[slot] = side end
    return side
end

local function ArtefactIn(source)
    Debug("Artefact in (%s)", source)
    if not IsWarping() and not Throttled("ArtefactIn", 2000) then Effect("ArtefactIn") end
end

local function ArtefactOut(source)
    Debug("Artefact out (%s)", source)
    if not IsWarping() and not Throttled("ArtefactOut", 2000) then Effect("ArtefactOut") end
end

-- For the hooks; the watch does the same things by itself during a time travel
local function OnArtefactIn() if Settled() then ArtefactIn("game") end end
local function OnArtefactOut() ArtefactOut("game") end

local function OnWatchButton()
    if not IsWarping() and not Throttled("WatchButton", 500) then Effect("WatchButton") end
end

-- Things that don't need a slot: shards (the game calls them TEDS), but also ammo
local function OnResource(Context, Item)
    local name = ShortName(PathOf(Get(Item)))
    Debug("Resource: %s", name)
    if not Settled() or Throttled("Resource", 300) then return end
    if name == "nothing" or name:find("TEDS", 1, true) then
        Effect("Shard")
        return
    end
    -- The game tells about the backpack right after this
    ExecuteInGameThreadWithDelay(50, function()
        local side = BackpackSide(nil, 300)
        Effect(side and "BackpackStore_" .. side or "WatchStore")
    end)
end

local function SlotItem(slot)
    return PathOf(Prop(slot, "EquippedItem"))
end

local function WatchTick(player)
    -- The slots of the watch, which the backpack uses as well
    local new, ran = {}, false
    local inventory = Prop(player, "InventoryComponent")
    if inventory ~= nil then
        ran = pcall(function()
            local list = inventory.InventorySlots
            for i = 1, list:GetArrayNum() do new[i] = SlotItem(list[i]) or false end
        end)
    end
    if ran then
        local stored, taken, slot
        for i, item in ipairs(new) do
            local old = slots and slots[i]
            if old ~= nil and old ~= item then
                if item then stored = item else taken = old end
                slot = i
                Debug("Slot %d: %s -> %s", i, ShortName(old or nil), ShortName(item or nil))
            end
        end
        slots = new
        if (stored or taken) and Settled() then
            local side = BackpackSide(slot, BACKPACK_MS)
            local what = (side and "Backpack" or "Watch") .. (stored and "Store" or "Take") .. (side and "_" .. side or "")
            if not Throttled(what, 300) then Effect(what) end
        end
    end

    local watch = Prop(player, "Watch")
    if watch == nil then return end
    local disk = Prop(watch, "WarpDisk")
    if disk ~= nil then
        local slot = Prop(disk, "InventoryItemSlot")
        local item = slot and SlotItem(slot) or false
        if artefact ~= nil and item ~= artefact then
            Debug("Artefact slot: %s -> %s", ShortName(artefact or nil), ShortName(item or nil))
            if Settled() then
                if item then ArtefactIn("slot") else ArtefactOut("slot") end
            end
        end
        artefact = item
    end
    local face = Prop(watch, "WatchFace")
    if face ~= nil then
        local now = Value(face, "bAttachedToStrap")
        if now ~= nil and now ~= attached then
            if attached ~= nil then
                Debug("Watch in its socket: %s", tostring(now))
                if Settled() then Effect(now and "WatchReturn" or "WatchRelease") end
            end
            attached = now
        end
    end
end

-- ─── Hook list ────────────────────────────────────────────────────────────────
-- Each hook is registered as soon as its class is loaded.

local GAME   = "/Game/Wanderer/Blueprints/"
local PLAYER = GAME .. "Player/BP_PlayerCharacter.BP_PlayerCharacter_C:"
local HEALTH = PLAYER .. "BndEvt__BP_PlayerCharacter_HealthComponent_K2Node_ComponentBoundEvent_"
local HAND   = GAME .. "Player/BP_Hand.BP_Hand_C:"
local DISK   = GAME .. "NPC/Watch/WarpDisk/BP_WarpDisk.BP_WarpDisk_C:"
local FACE   = GAME .. "NPC/Watch/BP_WatchFace.BP_WatchFace_C:"
local ABSORB = GAME .. "NPC/Watch/HUD/Holster/"
local TRIP   = GAME .. "GameplayCues/Player/GC_Player_Tripping.GC_Player_Tripping_C:"

HOOKS = {
    -- Time travel
    { PLAYER .. "OnWarpInitiated",                      OnWarpInitiated },
    { PLAYER .. "OnWarpedToDestination",                OnWarped },
    { PLAYER .. "OnWarpReadyToLevelTravel",             Report("ready to travel") },
    { PLAYER .. "EnterTravelMode",                      OnEnterTravel },
    { PLAYER .. "ExitTravelMode",                       OnExitTravel },
    { PLAYER .. "OnDesyncInitiated",                    Report("desync begins") },
    { PLAYER .. "OnDesycned",                           Report("desynced") },     -- the game's own typo
    { PLAYER .. "OnResynced",                           Report("resynced") },
    { PLAYER .. "OnTeleport",                           OnTeleport },

    -- Health
    { HEALTH .. "5_PhoxHealth_DamageEvent__DelegateSignature", OnDamage },
    { HEALTH .. "1_PhoxHealth_DeathEvent__DelegateSignature",  OnDeath },
    { PLAYER .. "DamageHaptic",                         OnDamageHaptic },
    { GAME .. "GameplayCues/Damage/GC_Damage_Electrocuted.GC_Damage_Electrocuted_C:K2_HandleGameplayCue", OnElectrocutedCue },

    -- Explosions
    { GAME .. "Gameplay/Damage/BP_Damage_Explosion.BP_Damage_Explosion_C:ReceiveBeginPlay", OnExplosion },
    { PLAYER .. "BombDetonatedInRange",                 OnBombInRange },

    -- Movement
    { PLAYER .. "OnJumped",                             OnJump },
    { PLAYER .. "OnLanded",                             OnLanded },

    -- Hands
    { HAND .. "MovableGrabbableImpact",                 OnItemImpact },
    { HAND .. "ImpactHaptic",                           OnHandImpact },
    { GAME .. "Weapons/Ranged/BP_Gun.BP_Gun_C:OnFire",  OnFire },

    -- Hallucinations
    { PLAYER .. "OnLickedFrog",                         StartTrip("frog") },
    { PLAYER .. "CE_TripFX",                            StartTrip("player") },
    { PLAYER .. "CE_EndTripFX",                         EndTrip("player") },
    { FACE .. "OnStartTripping",                        StartTrip("watch") },
    { FACE .. "OnEndTripping",                          EndTrip("watch") },
    { TRIP .. "SpawnInitiateTrippingFX",                StartTrip("cue") },
    { TRIP .. "EndTrip",                                EndTrip("cue") },

    -- Watch and backpack
    { DISK .. "OnBeginEquip",                           OnArtefactIn },
    { DISK .. "OnLoadedLevelItemGrabStarted",           OnArtefactOut },
    { DISK .. "OnButtonTriggered",                      OnWatchButton },
    { DISK .. "OnStartWarpCharge",                      Report("warp charge begins, home:") },
    { DISK .. "OnWarpChargeComplete",                   Report("warp charge complete, home:") },
    { DISK .. "ReleasedWarpItem",                       Report("artefact let go") },
    { ABSORB .. "BP_AbsorbItem.BP_AbsorbItem_C:AddResource", OnResource },
    { ABSORB .. "BPC_ItemAbsorbPoint.BPC_ItemAbsorbPoint_C:AddResource", OnResource },
    { GAME .. "NPC/Watch/Dashboard/Hub/Inventory/Backpack/BP_Backpack.BP_Backpack_C:SwitchItem", OnBackpack },
}

local function RegisterAvailableHooks()
    local added = 0
    for _, entry in ipairs(HOOKS) do
        local path, callback = entry[1], entry[2]
        if not registered[path] and (failed[path] or 0) < MAX_TRIES and IsValid(StaticFindObject(path)) then
            if Hook(path, callback) then added = added + 1 end
        end
    end
    if added > 0 then
        local total = 0
        for _, entry in ipairs(HOOKS) do
            if registered[entry[1]] then total = total + 1 end
        end
        Log("Registered " .. added .. " new hooks (" .. total .. "/" .. #HOOKS .. " active).")
    end
end

-- ─── New classes (log only) ───────────────────────────────────────────────────
-- Lists the kinds of things that show up in the level, to find more effects.

local seenClasses = {}      -- address -> true
local nextScan    = 0

local function ScanClasses()
    if not DEBUG or IsWarping() or NowMs() < nextScan then return end
    local start, new = NowMs(), {}
    for _, actor in ipairs(FindAllOf("Actor") or {}) do
        pcall(function()
            local class = actor:GetClass()
            local address = class:GetAddress()
            if seenClasses[address] then return end
            seenClasses[address] = true
            local name = ShortName(PathOf(class))
            if name:find("_C$") then new[#new + 1] = name end
        end)
    end
    table.sort(new)
    for i = 1, #new, 8 do
        Log("New classes: " .. table.concat(new, ", ", i, math.min(i + 7, #new)))
    end
    local time = NowMs() - start
    if #new > 0 then Debug("%d new classes, search took %.0f ms", #new, time) end
    -- Less often if it takes long enough to be noticed
    nextScan = NowMs() + (time > 8 and 30000 or 5000)
end

-- ─── Loops ────────────────────────────────────────────────────────────────────

local function UpdatePlayer()
    if Player() ~= nil then return true end
    local path = PathOf(FindFirstOf("BP_PlayerCharacter_C"))
    if path == playerPath then return path ~= nil end

    playerPath = path
    hands = { L = {}, R = {} }
    warpingAt, loadingAt, arrivedAt, tripping, shot = nil, nil, NowMs(), nil, nil
    slots, artefact, attached = nil, nil, nil
    standing, crouched, underwater, drowning = nil, false, nil, false
    if path == nil then
        Debug("Player gone, waiting for the next one.")
        return false
    end
    Debug("Player found: %s", path)
    return true
end

local function PollTick()
    if not UpdatePlayer() then return end
    RegisterAvailableHooks()
    ScanClasses()
end

local function HeartbeatTick()
    local health = Health()
    if health == nil or IsWarping() or IsDead() then return end
    local share = health:GetHealthNormalized()
    if type(share) == "number" and share > 0 and share < LOW_HEALTH then Effect("HeartBeat") end
end

-- One part that fails must not stop the others
local function Part(name, tick, ...)
    local ran, err = pcall(tick, ...)
    if not ran then LogOnce(name .. " failed: " .. tostring(err)) end
end

local function StateTick()
    local player = Player()
    if player == nil then return end
    Part("Watch",  WatchTick,  player)
    Part("Trip",   TripTick,   player)
    Part("Water",  WaterTick,  player)
    Part("Crouch", CrouchTick, player)
end

local function Loop(name, intervalMs, tick)
    LoopInGameThreadWithDelay(intervalMs, function() Part(name, tick) end)
end

Loop("Poll",      POLL_INTERVAL_MS, PollTick)
Loop("Heartbeat", HEARTBEAT_MS,     HeartbeatTick)
Loop("Hands",     HAND_TICK_MS,     HandTick)
Loop("State",     STATE_TICK_MS,    StateTick)

Log("Version " .. MOD_VERSION .. " loaded" .. (DEBUG and " (debug logging on)" or "") .. ", waiting for the player...")
