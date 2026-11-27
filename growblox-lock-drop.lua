-- baqq | /wd <count>, /dd <count>, /fd (toggle full-stack Drop)
local CONFIG = {
    -- BH Proxy notification text.
    -- Tokens: {username}, {name}, {item}, {amount}, {available}, {error}.
    Messages = {
        Ready = "Hello @{username} ({name}), BH Proxy is active",
        Help = "/wd <amount> - Drop World Locks\n/dd <amount> - Drop Diamond Locks\n/fd - Toggle full-stack Drop\n/cmds - Show commands",
        FastDropOn = "`o<`5{username}`o> `0: `1Fast Drop : `2ON",
        FastDropOff = "`5Fast Drop : `4OFF",
        DropRequested = "1{item} Dropped : {amount}",
        Error = "{error}",
    },
}

-- CORE BEGIN
local function createCommands(c, player, config, fishIds)
    assert(type(c.inv.count) == "function", "Inventory counter unavailable")
    assert(type(c.invUI.onDrop) == "function" and type(c.invUI.canDrop) == "function", "Drop callbacks unavailable")
    local state, busy = {fastDrop = false, stopped = false}, false
    local aliases = {wd = "World Lock", dd = "Diamond Lock"}
    local helpAliases = {baqq = true, commands = true, cmd = true, cmds = true, list = true}
    local function parse(text)
        if type(text) ~= "string" then return end
        local alias, argument = text:match("^%s*/(%a+)%s*(.-)%s*$")
        return alias and alias:lower(), argument
    end
    function state.Recognizes(text)
        local alias = parse(text)
        return aliases[alias] ~= nil or helpAliases[alias] == true or alias == "fd"
    end
    function state.Notify(key, values)
        local text = config.Messages[key]
        if type(text) ~= "string" or text == "" then return end
        text = text:gsub("{(%w+)}", function(token)
            local value = values and values[token]
            if token == "username" then value = player.Name end
            if token == "name" then value = player.DisplayName end
            return value ~= nil and tostring(value) or "{" .. token .. "}"
        end)
        for line in text:gmatch("[^\n]+") do pcall(c.chat.add, line) end
    end
    local function drop(id, amount)
        assert(not state.stopped and not c.dead and type(c.world.name) == "string" and c.world.name ~= "", "Join a world first")
        assert(not player:GetAttribute("Frozen"), "Player is frozen")
        local item = c.Items[id]
        assert(type(item) == "table", "Selected item unavailable")
        assert(item.kind ~= "tool" and not item.untradeable and not item.worldKey, "This item cannot be dropped")
        assert(type(fishIds) == "table" and not fishIds[id], "Fish require the game's weight-selection dialog")
        for token in tostring(player:GetAttribute("ModBound") or ""):gmatch("%d+") do
            assert(tonumber(token) ~= id, "Moderator-bound item")
        end
        assert(type(amount) == "number" and amount >= 1 and amount <= 200 and amount == math.floor(amount), "Amount must be a whole number from 1 to 200")
        local inventory, ui, world = c.inv, c.invUI, c.world
        local worldName, available = world.name, inventory:count(id)
        assert(type(available) == "number" and available >= amount, "Not enough items in the backpack")
        assert(type(ui.DROP_COOLDOWN) == "number" and type(world.DROP_COOLDOWN) == "number", "Drop cooldown unavailable")
        assert(os.clock() >= (ui.dropRestUntil or 0)
            and os.clock() - (world.lastDropAt or 0) >= world.DROP_COOLDOWN, "Wait for the drop cooldown")
        assert(type(world.displayHere) == "function" and type(c.px) == "number"
            and (c.facing == 1 or c.facing == -1), "Drop position unavailable")
        -- The native callback can deposit into displays; only allow ground drops.
        for _, distance in ipairs({0.7, 0.75, 0.8}) do
            assert(not world.displayHere(c.px + c.facing * distance), "Move away from displays first")
        end
        assert(ui.canDrop(), "Dropping is not allowed here")
        assert(c.inv == inventory and c.invUI == ui and c.world == world and world.name == worldName
            and inventory:count(id) >= amount and not state.stopped, "Game state changed; try again")
        ui.dropRestUntil = os.clock() + math.max(ui.DROP_COOLDOWN, 1)
        ui.onDrop(id, amount)
        if type(ui.refresh) == "function" then pcall(ui.refresh) end
        state.Notify("DropRequested", {item = item.name, amount = amount, available = available})
    end
    local function run(action)
        if busy or state.stopped then return end
        busy = true
        local ok, err = pcall(action)
        busy = false
        if not ok then state.Notify("Error", {error = tostring(err):gsub("^.-:%d+: ", "")}) end
    end
    function state.Handle(text)
        if state.stopped or not state.Recognizes(text) then return false end
        local alias, argument = parse(text)
        run(function()
            if helpAliases[alias] then state.Notify("Help"); return end
            if alias == "fd" then
                assert(argument == "", "Use /fd without an amount")
                assert(type(state.SetFastDrop) == "function", "Fast Drop button is not connected")
                local enabled = not state.fastDrop
                state.SetFastDrop(enabled)
                state.fastDrop = enabled
                state.Notify(enabled and "FastDropOn" or "FastDropOff")
                return
            end
            assert(argument:match("^%d+$"), "Use /" .. alias .. " followed by a whole number")
            local id
            for candidate, item in pairs(c.Items) do
                if type(candidate) == "number" and type(item) == "table" and item.name == aliases[alias] then
                    assert(id == nil, "Ambiguous item name")
                    id = candidate
                end
            end
            assert(id, "Item definition unavailable")
            drop(id, tonumber(argument))
        end)
        return true
    end
    function state.DropSelected()
        if not state.fastDrop then return end
        run(function()
            local id = c.inv.selected
            assert(id ~= nil, "Select an item first")
            drop(id, c.inv:count(id))
        end)
    end
    return state
end
-- CORE END

-- BINDINGS BEGIN
local function connectControls(state, box, dropButton, chatCallbacks, dropCallbacks)
    local connections, pausedChat, pausedDrop = {}, {}, {}
    local handling = false
    local function restore(paused)
        for connection in pairs(paused) do
            pcall(function() connection:Enable() end)
            paused[connection] = nil
        end
    end
    local function pause(callbacks, paused)
        for _, connection in ipairs(callbacks) do
            if connection.Enabled then connection:Disable(); paused[connection] = true end
        end
    end
    local function syncChat()
        if handling or state.stopped then return end
        if state.Recognizes(box.Text) then
            local ok, err = pcall(pause, chatCallbacks, pausedChat)
            if not ok then state.Stop(); state.Notify("Error", {error = tostring(err)}) end
        else restore(pausedChat) end
    end
    state.SetFastDrop = function(enabled)
        if enabled then
            local ok, err = pcall(pause, dropCallbacks, pausedDrop)
            if not ok then restore(pausedDrop); error(err, 0) end
        else restore(pausedDrop) end
    end
    state.Stop = function()
        if state.stopped then return end
        state.stopped, state.fastDrop = true, false
        for _, connection in ipairs(connections) do connection:Disconnect() end
        restore(pausedChat); restore(pausedDrop)
    end
    local ok, err = pcall(function()
        connections[#connections + 1] = box:GetPropertyChangedSignal("Text"):Connect(syncChat)
        connections[#connections + 1] = box.FocusLost:Connect(function(enterPressed)
            local text = box.Text
            if state.stopped or not state.Recognizes(text) then return end
            handling = true
            if enterPressed then box.Text = ""; state.Handle(text) end
            -- Update native typing state without submitting a message.
            for _, connection in ipairs(chatCallbacks) do pcall(connection.Function, false) end
            handling = false
            task.defer(function() restore(pausedChat); syncChat() end)
        end)
        connections[#connections + 1] = dropButton.Activated:Connect(function()
            if not state.stopped and state.fastDrop and dropButton.Active then state.DropSelected() end
        end)
        connections[#connections + 1] = box.AncestryChanged:Connect(function()
            if not box:IsDescendantOf(game) then state.Stop() end
        end)
        syncChat()
    end)
    if not ok then state.Stop(); error(err, 0) end
end
-- BINDINGS END

assert(type(getgc) == "function" and type(getconnections) == "function", "Executor requires getgc and getconnections")
local getUps = getupvalues or (debug and debug.getupvalues)
assert(type(getUps) == "function", "Executor requires getupvalues")
local candidates, seen, registry = {}, {}, nil
for _, value in pairs(getgc(true)) do
    if type(value) == "table" then
        if type(rawget(value, "Packages")) == "table" and type(rawget(value, "Ui")) == "table" then registry = value end
        if not seen[value] and type(rawget(value, "Items")) == "table" and type(rawget(value, "inv")) == "table"
            and type(rawget(value, "world")) == "table" and type(rawget(value, "px")) == "number"
            and type(rawget(value, "py")) == "number" then
            seen[value] = true; candidates[#candidates + 1] = value
        end
    end
end
assert(#candidates == 1, "Join a world; exactly one controller must be available")
local c = candidates[1]
assert(c.chat and c.chat.screen and c.invUI and c.invUI.screen, "Chat or inventory UI unavailable")
local previous = shared.BaqqLockDrop
if type(previous) == "table" and type(previous.Stop) == "function" then previous.Stop() end
local root = c.chat.screen
for _, name in ipairs({"HUD", "ConsoleClip", "Bar", "Field", "Input"}) do root = root and root:FindFirstChild(name) end
assert(root and root:IsA("TextBox"), "Growblox chat input path changed")
local function enabledCallbacks(signal)
    local found = {}
    for _, connection in ipairs(getconnections(signal)) do
        if connection.Enabled then
            assert(type(connection.Function) == "function" and type(connection.Disable) == "function"
                and type(connection.Enable) == "function", "Executor cannot temporarily pause UI callbacks")
            found[#found + 1] = connection
        end
    end
    return found
end
local chatCallbacks = enabledCallbacks(root.FocusLost)
assert(#chatCallbacks > 0, "Game chat callbacks unavailable")
local dropButton, dropCallbacks
for _, button in ipairs(c.invUI.screen:GetDescendants()) do
    if button:IsA("TextButton") and button.Parent and button.Parent.Name == "Actions" then
        for _, connection in ipairs(enabledCallbacks(button.Activated)) do
            local ok, values = pcall(getUps, connection.Function)
            if ok then
                for _, value in pairs(values) do
                    if type(value) == "table" and rawget(value, "drop") == button then
                        assert(dropButton == nil or dropButton == button, "Ambiguous Drop button")
                        dropButton, dropCallbacks = button, dropCallbacks or {}
                        dropCallbacks[#dropCallbacks + 1] = connection
                        break
                    end
                end
            end
        end
    end
end
assert(dropButton and #dropCallbacks > 0, "Inventory Drop button changed")
local fishingModule = registry and rawget(registry, "Fishing")
local fishing = fishingModule and require(fishingModule)
assert(type(fishing) == "table" and type(fishing.FISH) == "table", "Fishing index unavailable")
local state = createCommands(c, game:GetService("Players").LocalPlayer, CONFIG, fishing.FISH)
connectControls(state, root, dropButton, chatCallbacks, dropCallbacks)
shared.BaqqLockDrop = state
state.Notify("Ready")
