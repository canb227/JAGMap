-- Event dispatcher: ns.On(event, fn) / ns.Off(event, fn). One hidden frame for the whole addon.
-- Handlers get (event, ...). An error in one handler is reported and doesn't stop the others.
local _, ns = ...

local frame = CreateFrame("Frame")
local handlers = {}
ns.seenEvents, ns.eventOrder = {}, {}

function ns.On(event, fn)
    local list = handlers[event]
    if not list then
        list = {}
        handlers[event] = list
        frame:RegisterEvent(event)
    end
    list[#list + 1] = fn
end

function ns.Off(event, fn)
    local list = handlers[event]
    if not list then return end
    for i = #list, 1, -1 do
        if list[i] == fn then table.remove(list, i) end
    end
    if #list == 0 then
        handlers[event] = nil
        frame:UnregisterEvent(event)
    end
end

frame:SetScript("OnEvent", function(_, event, ...)
    if not ns.seenEvents[event] then ns.eventOrder[#ns.eventOrder + 1] = event end
    ns.seenEvents[event] = (ns.seenEvents[event] or 0) + 1
    local list = handlers[event]
    if not list then return end
    local n, args = select("#", ...), { ... }
    local onError = geterrorhandler()
    for _, fn in ipairs({ unpack(list) }) do
        xpcall(function() fn(event, unpack(args, 1, n)) end, onError)
    end
end)
