-- Slash commands: ns.Command(name, help, fn); name "" handles a bare "/jagmap". Unknown words list them.
local _, ns = ...

local commands, order = {}, {}

function ns.Command(name, help, fn)
    if not commands[name] then order[#order + 1] = name end
    commands[name] = { help = help, fn = fn }
end

SLASH_JAGMAP1 = "/jagmap"
SLASH_JAGMAP2 = "/jagmap"
SlashCmdList.JAGMAP = function(msg)
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    local command = commands[(cmd or ""):lower()]
    if command then
        command.fn(rest)
        return
    end
    ns.Print("commands:")
    for _, name in ipairs(order) do
        print(ns.Format("  /jagmap%s - %s", name ~= "" and (" " .. name) or "", commands[name].help))
    end
end
