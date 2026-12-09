-- Zartock Innervate Tracker
--
-- Lists the druids in your party or raid with a bar for each, counting down
-- until their Innervate is ready again.
--
-- A cast is noticed in two ways:
--   * UNIT_SPELLCAST_SUCCEEDED for group members, which the game only sends
--     for people near you, and which can't tell how long ago a druid used
--     Innervate before you met them. (The combat log would be the usual
--     source, but this client blocks addons from it.)
--   * a short addon message that every copy of this addon sends to the group
--     when its own druid casts Innervate, and again whenever the group
--     changes. That covers druids out of range and people joining with
--     Innervate already on cooldown, but only for druids who run the addon.
--   * the Innervate buff appearing on someone in the group. The cast event
--     often hides its spell ID from addons (especially in combat), but the
--     buff still says who cast it and when.
-- A druid nobody has heard from is shown as ready.

local ADDON_NAME = ...;

local INNERVATE_ID = 29166;
local COOLDOWN = 360;           -- seconds; Innervate's cooldown for other druids
local DURATION = 20;            -- seconds the buff lasts
local MIN_LEVEL = 40;           -- druids below this level have not learned it
local COMM_PREFIX = "ZartockInnervate";

local DEFAULT_POSITION = { point = "CENTER", x = -300, y = 0 };
local ROW_WIDTH = 190;
local ROW_HEIGHT = 18;
local ROW_SPACING = 2;
local UPDATE_INTERVAL = 0.1;

local BAR_TEXTURE = "Interface\\TargetingFrame\\UI-StatusBar";
local COLOR_READY = { 0.2, 0.75, 0.2 };
local COLOR_COOLDOWN = { 0.85, 0.45, 0.1 };
local COLOR_ACTIVE = { 0.25, 0.5, 1 };
local COLOR_DEAD = { 0.35, 0.35, 0.35 };

local db;
local innervateName;
local preview = false;

-- Druids currently in the group, keyed by GUID:
-- { guid, unit, name, classColor }
local druids = {};
local druidOrder = {};

-- What we know about each druid's Innervate, keyed by GUID, kept across
-- group changes and saved between sessions:
-- { readyAt = GetTime() when it is ready, activeUntil = GetTime(), target = name }
local cooldowns = {};

local function IsSecret(value)
    return issecretvalue ~= nil and issecretvalue(value);
end

local function Print(msg)
    print("|cff33ff99Innervate Tracker|r: " .. msg);
end

local debugMode = false;
local function Debug(msg)
    if debugMode then
        Print("|cff999999" .. msg .. "|r");
    end
end

local function GetSpellName(id)
    if C_Spell and C_Spell.GetSpellName then
        return C_Spell.GetSpellName(id);
    end
    return (GetSpellInfo(id));
end

local function GetSpellIcon(id)
    if C_Spell and C_Spell.GetSpellTexture then
        return C_Spell.GetSpellTexture(id);
    end
    return select(3, GetSpellInfo(id));
end

-- Returns start, duration of the player's own cooldown for a spell.
local function GetPlayerCooldown(id)
    if C_Spell and C_Spell.GetSpellCooldown then
        local info = C_Spell.GetSpellCooldown(id);
        if info then
            return info.startTime, info.duration;
        end
        return 0, 0;
    end
    return GetSpellCooldown(id);
end

local function PlayerKnowsInnervate()
    if IsPlayerSpell then
        return IsPlayerSpell(INNERVATE_ID);
    end
    return IsSpellKnown(INNERVATE_ID);
end

local function FormatTime(seconds)
    seconds = math.ceil(seconds);
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60);
end

----------------------------------------------------------------------------
-- Saving between sessions
--
-- GetTime() does not survive a restart of the game, so the saved copy uses
-- time() (seconds since 1970) and is converted back on login.
----------------------------------------------------------------------------

local function SaveCooldowns()
    local saved = {};
    local now, epoch = GetTime(), time();
    for guid, cd in pairs(cooldowns) do
        if cd.readyAt > now then
            saved[guid] = { readyAt = epoch + (cd.readyAt - now) };
        end
    end
    db.cooldowns = saved;
end

local function LoadCooldowns()
    local now, epoch = GetTime(), time();
    for guid, cd in pairs(db.cooldowns or {}) do
        if type(cd) == "table" and type(cd.readyAt) == "number" and cd.readyAt > epoch then
            cooldowns[guid] = { readyAt = now + (cd.readyAt - epoch) };
        end
    end
end

----------------------------------------------------------------------------
-- Frame
----------------------------------------------------------------------------

local frame = CreateFrame("Frame", "ZartockInnervateTrackerFrame", UIParent);
frame:SetSize(ROW_WIDTH, 20);
frame:SetClampedToScreen(true);
frame:SetMovable(true);
-- Clicks go through the list to the game world, so it never gets in the way
-- of turning the camera. It only takes the mouse while unlocked to be moved.
frame:EnableMouse(false);
frame:RegisterForDrag("LeftButton");
frame:Hide();

local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall");
title:SetPoint("TOPLEFT", 2, 0);
title:SetHeight(14);

local function ApplyPosition()
    local pos = db.position or DEFAULT_POSITION;
    frame:ClearAllPoints();
    frame:SetPoint(pos.point, UIParent, pos.point, pos.x, pos.y);
end

frame:SetScript("OnDragStart", frame.StartMoving);
frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing();
    local point, _, _, x, y = self:GetPoint(1);
    db.position = { point = point, x = x, y = y };
    ApplyPosition();
end);

local rows = {};

local function GetRow(i)
    if rows[i] then
        return rows[i];
    end

    local row = CreateFrame("StatusBar", nil, frame);
    row:SetSize(ROW_WIDTH - ROW_HEIGHT - 2, ROW_HEIGHT);
    row:SetPoint("TOPLEFT", ROW_HEIGHT + 2, -16 - (i - 1) * (ROW_HEIGHT + ROW_SPACING));
    row:SetStatusBarTexture(BAR_TEXTURE);
    row:SetMinMaxValues(0, 1);

    row.bg = row:CreateTexture(nil, "BACKGROUND");
    row.bg:SetAllPoints();
    row.bg:SetColorTexture(0, 0, 0, 0.6);

    row.icon = row:CreateTexture(nil, "ARTWORK");
    row.icon:SetSize(ROW_HEIGHT, ROW_HEIGHT);
    row.icon:SetPoint("RIGHT", row, "LEFT", -2, 0);
    row.icon:SetTexture(GetSpellIcon(INNERVATE_ID));
    row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92);

    row.time = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall");
    row.time:SetPoint("RIGHT", -4, 0);

    row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall");
    row.name:SetPoint("LEFT", 4, 0);
    row.name:SetPoint("RIGHT", row.time, "LEFT", -4, 0);
    row.name:SetJustifyH("LEFT");
    row.name:SetWordWrap(false);

    rows[i] = row;
    return row;
end

-- name: druid's name, already coloured. state: "ready", "cooldown", "active"
-- or "dead". remaining and fraction only matter while on cooldown or active.
local function SetRow(i, name, state, remaining, fraction, target)
    local row = GetRow(i);
    local color;
    if state == "dead" then
        color = COLOR_DEAD;
        row:SetValue(1);
        row.time:SetText("Dead");
    elseif state == "active" then
        color = COLOR_ACTIVE;
        row:SetValue(fraction);
        row.time:SetText(FormatTime(remaining));
        if target then
            name = name .. " |cffffffff> " .. target .. "|r";
        end
    elseif state == "cooldown" then
        color = COLOR_COOLDOWN;
        row:SetValue(fraction);
        row.time:SetText(FormatTime(remaining));
    else
        color = COLOR_READY;
        row:SetValue(1);
        row.time:SetText("Ready");
    end
    row:SetStatusBarColor(color[1], color[2], color[3]);
    row.icon:SetDesaturated(state == "cooldown" or state == "dead");
    row.name:SetText(name);
    row:Show();
end

local function ColorName(name, classColor)
    if classColor then
        return classColor:WrapTextInColorCode(name);
    end
    return name;
end

local function Refresh()
    local count = 0;

    if preview then
        local color = RAID_CLASS_COLORS and RAID_CLASS_COLORS.DRUID;
        SetRow(1, ColorName("Leafy", color), "ready");
        SetRow(2, ColorName("Barkskin", color), "active", 14, 14 / DURATION, "Holypriest");
        SetRow(3, ColorName("Moonfury", color), "cooldown", 222, 1 - 222 / COOLDOWN);
        count = 3;
    else
        local now = GetTime();
        for _, guid in ipairs(druidOrder) do
            local druid = druids[guid];
            local cd = cooldowns[guid];
            local name = ColorName(druid.name, druid.classColor);
            count = count + 1;
            if UnitIsDeadOrGhost(druid.unit) then
                SetRow(count, name, "dead");
            elseif cd and cd.activeUntil and cd.activeUntil > now then
                SetRow(count, name, "active", cd.activeUntil - now, (cd.activeUntil - now) / DURATION, cd.target);
            elseif cd and cd.readyAt > now then
                local total = cd.total or COOLDOWN;
                SetRow(count, name, "cooldown", cd.readyAt - now, 1 - (cd.readyAt - now) / total);
            else
                SetRow(count, name, "ready");
            end
        end
    end

    for i = count + 1, #rows do
        rows[i]:Hide();
    end

    if count == 0 then
        frame:Hide();
        return;
    end
    title:SetText(innervateName or "Innervate");
    frame:SetHeight(16 + count * (ROW_HEIGHT + ROW_SPACING));
    frame:Show();
end

----------------------------------------------------------------------------
-- Group
----------------------------------------------------------------------------

local function ForEachGroupUnit(callback)
    if IsInRaid() then
        for i = 1, GetNumGroupMembers() do
            callback("raid" .. i);
        end
    else
        callback("player");
        for i = 1, GetNumSubgroupMembers() do
            callback("party" .. i);
        end
    end
end

local function CanHaveInnervate(unit)
    if UnitIsUnit(unit, "player") then
        return PlayerKnowsInnervate();
    end
    local level = UnitLevel(unit);
    -- Level -1 means "too high to tell", which is certainly high enough.
    return level == nil or level < 0 or level == 0 or level >= MIN_LEVEL;
end

local function UpdateRoster()
    wipe(druids);
    wipe(druidOrder);

    if IsInGroup() then
        ForEachGroupUnit(function(unit)
            local guid = UnitGUID(unit);
            local _, class = UnitClass(unit);
            if guid and not IsSecret(guid) and class == "DRUID" and CanHaveInnervate(unit) then
                druids[guid] = {
                    guid = guid,
                    unit = unit,
                    name = UnitName(unit),
                    classColor = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class],
                };
                table.insert(druidOrder, guid);
            end
        end);
    end

    table.sort(druidOrder, function(a, b)
        return druids[a].name < druids[b].name;
    end);
    Refresh();
end

local function FindDruidByName(name)
    name = Ambiguate(name, "none");
    for guid, druid in pairs(druids) do
        if druid.name == name or GetUnitName(druid.unit, true) == name then
            return guid;
        end
    end
end

----------------------------------------------------------------------------
-- Tracking
----------------------------------------------------------------------------

-- Records a cast that happened at castAt (a GetTime() value, now if left
-- out). The same cast is often seen more than once: as a cast event, as the
-- buff appearing, from "player" and "raidN". Returns false for a repeat.
local function RecordCast(guid, target, castAt)
    castAt = castAt or GetTime();
    local cd = cooldowns[guid];
    if cd and cd.castAt and math.abs(cd.castAt - castAt) < 3 then
        if target and not cd.target then
            cd.target = target;
            Refresh();
        end
        return false;
    end
    cooldowns[guid] = {
        castAt = castAt,
        readyAt = castAt + COOLDOWN,
        total = COOLDOWN,
        activeUntil = castAt + DURATION,
        target = target,
    };
    SaveCooldowns();
    Refresh();
    return true;
end

local function GroupChannel()
    if LE_PARTY_CATEGORY_INSTANCE and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then
        return "INSTANCE_CHAT";
    elseif IsInRaid() then
        return "RAID";
    elseif IsInGroup() then
        return "PARTY";
    end
end

-- Tells the group how long the player's own Innervate has left. A target
-- is included only right after a cast.
local function SendOwnCooldown(target)
    local channel = GroupChannel();
    if not channel or not PlayerKnowsInnervate() then
        return;
    end
    local start, duration = GetPlayerCooldown(INNERVATE_ID);
    local remaining = 0;
    if start and duration and not IsSecret(start) and duration > 1.5 then
        remaining = math.max(0, start + duration - GetTime());
    end
    local msg = string.format("CD:%d:%d:%s", math.floor(remaining + 0.5), math.floor(duration or 0), target or "");
    C_ChatInfo.SendAddonMessage(COMM_PREFIX, msg, channel);
end

-- Several roster updates arrive at once when someone joins; answer once.
local sendPending = false;
local function SendOwnCooldownSoon()
    if sendPending then
        return;
    end
    sendPending = true;
    C_Timer.After(2, function()
        sendPending = false;
        SendOwnCooldown();
    end);
end

local function OnAddonMessage(prefix, msg, _, sender)
    if prefix ~= COMM_PREFIX or IsSecret(msg) then
        return;
    end
    local remaining, total, target = msg:match("^CD:(%d+):(%d+):(.*)$");
    if not remaining then
        return;
    end
    local guid = FindDruidByName(sender);
    if not guid or guid == UnitGUID("player") then
        return;     -- not someone we list, or our own message coming back
    end
    remaining, total = tonumber(remaining), tonumber(total);
    if total <= 1.5 then
        total = COOLDOWN;
    end
    local now = GetTime();
    if remaining == 0 then
        cooldowns[guid] = nil;
    else
        local cd = cooldowns[guid] or {};
        cd.readyAt = now + remaining;
        cd.total = total;
        cd.castAt = now + remaining - total;
        if target ~= "" then
            cd.target = target;
            cd.activeUntil = now + DURATION;
        end
        cooldowns[guid] = cd;
    end
    SaveCooldowns();
    Refresh();
end

-- The player's own cooldown is read straight from the game, which gets it
-- right after a reload too.
local function SyncOwnCooldown()
    local guid = UnitGUID("player");
    if not druids[guid] then
        return;
    end
    local start, duration = GetPlayerCooldown(INNERVATE_ID);
    if not start or IsSecret(start) or IsSecret(duration) or duration <= 1.5 then
        if cooldowns[guid] and (cooldowns[guid].activeUntil or 0) <= GetTime() then
            cooldowns[guid] = nil;
        end
        return;
    end
    local cd = cooldowns[guid] or {};
    cd.readyAt = start + duration;
    cd.total = duration;
    cooldowns[guid] = cd;
end

local function IsGroupUnit(unit)
    return unit == "player" or unit:match("^party%d+$") or unit:match("^raid%d+$");
end

-- Who got the Innervate: the group member with the buff from this caster.
-- UNIT_SPELLCAST_SUCCEEDED doesn't name the target, so the buffs are checked
-- a moment after the cast.
local function FindInnervateTarget(casterGUID)
    local found;
    ForEachGroupUnit(function(unit)
        for i = 1, 40 do
            if found then
                return;
            end
            local spellId, sourceUnit;
            if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
                local aura = C_UnitAuras.GetAuraDataByIndex(unit, i, "HELPFUL");
                if not aura then
                    return;
                end
                spellId, sourceUnit = aura.spellId, aura.sourceUnit;
            else
                local name, _, _, _, _, _, source, _, _, id = UnitBuff(unit, i);
                if not name then
                    return;
                end
                spellId, sourceUnit = id, source;
            end
            if not IsSecret(spellId) and spellId == INNERVATE_ID
                    and sourceUnit and not IsSecret(sourceUnit) then
                local sourceGUID = UnitGUID(sourceUnit);
                if not IsSecret(sourceGUID) and sourceGUID == casterGUID then
                    found = UnitName(unit);
                end
            end
        end
    end);
    return found;
end

local function OnSpellcastSucceeded(unit, _, spellID)
    if IsSecret(unit) or not IsGroupUnit(unit) then
        return;
    end
    if IsSecret(spellID) then
        if debugMode then
            local guid = UnitGUID(unit);
            if guid and not IsSecret(guid) and druids[guid] then
                Debug(druids[guid].name .. " cast a spell, but the game hid which one.");
            end
        end
        return;
    end
    -- Some Classic clients use a different ID per rank or season, so the
    -- name is checked too.
    if spellID ~= INNERVATE_ID and GetSpellName(spellID) ~= innervateName then
        return;
    end
    local guid = UnitGUID(unit);
    if not guid or IsSecret(guid) or not druids[guid] then
        return;
    end
    Debug("cast event: " .. druids[guid].name .. " used Innervate.");
    if not RecordCast(guid, nil) then
        return;
    end
    C_Timer.After(0.3, function()
        local ok, target = pcall(FindInnervateTarget, guid);
        target = ok and target or nil;
        if target and cooldowns[guid] then
            cooldowns[guid].target = target;
        end
        if guid == UnitGUID("player") then
            -- The game's own cooldown wasn't updated yet at the cast.
            SyncOwnCooldown();
            SendOwnCooldown(target);
        end
        Refresh();
    end);
end

-- The second way to notice a cast: the Innervate buff appearing on someone
-- in the group. This still works when the cast event hides its spell ID.
--
-- This client often hides buff details on group members as well (spell,
-- caster, timer), but it still answers "does this unit have the buff with
-- spell ID X?". So the buff is looked up by ID, and the details are used
-- only when the game shows them. Hidden values must not be compared or
-- tested, so every value is checked with IsSecret first.

local function Readable(value)
    if IsSecret(value) then
        return nil;
    end
    return value;
end

local function GetInnervateAura(unit)
    if not C_UnitAuras then
        return nil;
    end
    local ok, aura;
    if C_UnitAuras.GetUnitAuraBySpellID then
        ok, aura = pcall(C_UnitAuras.GetUnitAuraBySpellID, unit, INNERVATE_ID);
    elseif UnitIsUnit(unit, "player") and C_UnitAuras.GetPlayerAuraBySpellID then
        ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, INNERVATE_ID);
    end
    if ok and not IsSecret(aura) and aura ~= nil then
        return aura;
    end
    return nil;
end

-- Units that had Innervate at the last check, so only a new buff counts.
local hasInnervate = {};

local function OnInnervateBuff(unit, aura)
    local casterGUID;
    local sourceUnit = Readable(aura.sourceUnit);
    if sourceUnit then
        casterGUID = Readable(UnitGUID(sourceUnit));
    end
    -- With only one druid in the group it can't have been anyone else.
    if not casterGUID and #druidOrder == 1 then
        casterGUID = druidOrder[1];
    end
    local target = Readable(UnitName(unit));
    if not casterGUID or not druids[casterGUID] then
        Debug("buff: " .. (target or unit) .. " got Innervate, but the game hides who cast it.");
        return;
    end

    -- The buff's timer gives the cast time; if it is hidden, the buff was
    -- just noticed, so the cast was just now.
    local castAt;
    local duration, expirationTime = Readable(aura.duration), Readable(aura.expirationTime);
    if duration and expirationTime and duration > 0 and expirationTime > 0 then
        castAt = expirationTime - duration;
    end
    Debug("buff: " .. druids[casterGUID].name .. " > " .. (target or unit)
        .. (castAt and "." or " (timer hidden, counting from now)."));
    RecordCast(casterGUID, target, castAt);
end

local function OnUnitAura(unit)
    if IsSecret(unit) or not IsGroupUnit(unit) or #druidOrder == 0 then
        return;
    end
    local aura = GetInnervateAura(unit);
    if aura and not hasInnervate[unit] then
        OnInnervateBuff(unit, aura);
    end
    hasInnervate[unit] = aura ~= nil or nil;
end

-- /zit probe: shows what the game lets the addon see right now, to find out
-- why a cast was missed. Best used while someone has Innervate.
local function Show(value)
    if IsSecret(value) then
        return "|cffff6060hidden|r";
    end
    return tostring(value);
end

local function Probe()
    Print(string.format("probe: in combat %s, druids listed %d, spell name %s.",
        tostring(InCombatLockdown()), #druidOrder, tostring(innervateName)));
    Print(string.format("probe: GetUnitAuraBySpellID %s, GetPlayerAuraBySpellID %s, GetAuraDataByIndex %s.",
        tostring(C_UnitAuras and C_UnitAuras.GetUnitAuraBySpellID ~= nil),
        tostring(C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID ~= nil),
        tostring(C_UnitAuras and C_UnitAuras.GetAuraDataByIndex ~= nil)));
    ForEachGroupUnit(function(unit)
        local name = Readable(UnitName(unit)) or unit;
        local aura = GetInnervateAura(unit);
        if aura then
            Print(string.format("probe: %s has Innervate: caster %s, duration %s, ends %s (now %.1f).",
                name, Show(aura.sourceUnit), Show(aura.duration), Show(aura.expirationTime), GetTime()));
        end
        -- Count buffs and how many have their spell hidden.
        if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
            local total, hidden, found = 0, 0, false;
            for i = 1, 40 do
                local ok, data = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, "HELPFUL");
                if not ok or IsSecret(data) or data == nil then
                    break;
                end
                total = total + 1;
                if IsSecret(data.spellId) then
                    hidden = hidden + 1;
                elseif data.spellId == INNERVATE_ID then
                    found = true;
                end
            end
            Print(string.format("probe: %s: %d buffs, %d hidden%s.", name, total, hidden,
                found and ", Innervate readable" or ""));
        end
    end);
end

----------------------------------------------------------------------------
-- Events
----------------------------------------------------------------------------

local elapsedSinceUpdate = 0;
frame:SetScript("OnUpdate", function(_, elapsed)
    elapsedSinceUpdate = elapsedSinceUpdate + elapsed;
    if elapsedSinceUpdate >= UPDATE_INTERVAL then
        elapsedSinceUpdate = 0;
        Refresh();
    end
end);

local events = CreateFrame("Frame");
events:RegisterEvent("ADDON_LOADED");
events:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        if ... ~= ADDON_NAME then
            return;
        end
        ZartockInnervateTrackerDB = ZartockInnervateTrackerDB or {};
        db = ZartockInnervateTrackerDB;
        innervateName = GetSpellName(INNERVATE_ID);
        LoadCooldowns();
        ApplyPosition();
        C_ChatInfo.RegisterAddonMessagePrefix(COMM_PREFIX);

        self:UnregisterEvent("ADDON_LOADED");
        self:RegisterEvent("PLAYER_ENTERING_WORLD");
        self:RegisterEvent("GROUP_ROSTER_UPDATE");
        self:RegisterEvent("UNIT_LEVEL");
        self:RegisterEvent("SPELL_UPDATE_COOLDOWN");
        self:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED");
        self:RegisterEvent("UNIT_AURA");
        self:RegisterEvent("CHAT_MSG_ADDON");
        self:RegisterEvent("PLAYER_LOGOUT");
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        OnSpellcastSucceeded(...);
    elseif event == "UNIT_AURA" then
        local ok, err = pcall(OnUnitAura, ...);
        if not ok then
            Debug("buff check failed: " .. tostring(err));
        end
    elseif event == "CHAT_MSG_ADDON" then
        OnAddonMessage(...);
    elseif event == "SPELL_UPDATE_COOLDOWN" then
        SyncOwnCooldown();
    elseif event == "PLAYER_LOGOUT" then
        SaveCooldowns();
    else
        -- Entering the world, group changes, someone levelling up.
        -- Unit IDs can point at other people after a group change.
        wipe(hasInnervate);
        UpdateRoster();
        SyncOwnCooldown();
        if event ~= "UNIT_LEVEL" then
            SendOwnCooldownSoon();
        end
    end
end);

----------------------------------------------------------------------------
-- Slash command
----------------------------------------------------------------------------

SLASH_ZARTOCKINNERVATETRACKER1 = "/zit";
SlashCmdList.ZARTOCKINNERVATETRACKER = function(msg)
    msg = strlower(strtrim(msg or ""));
    if msg == "reset" then
        db.position = nil;
        ApplyPosition();
        Print("position reset.");
        return;
    elseif msg == "probe" then
        Probe();
        return;
    elseif msg == "debug" then
        debugMode = not debugMode;
        Print("debug messages " .. (debugMode and "on." or "off."));
        return;
    end

    if msg == "unlock" then
        preview = true;
    elseif msg == "lock" then
        preview = false;
    else
        preview = not preview;
    end
    frame:EnableMouse(preview);
    Refresh();
    if preview then
        Print("drag the list where you want it, then type /zit lock. /zit reset puts it back.");
    else
        Print("list locked.");
    end
end;
