local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '../../..'
dofile(ROOT .. '/tests/support/fivem_stubs.lua')

local commands = {}
RegisterCommand = function(name, handler) commands[name] = handler end

local calls = {}
OrganizationService = {
    delete = function(id) calls.deleted = id end,
    join = function(characterId, orgId, rankId)
        calls.joined = { characterId = characterId, orgId = orgId, rankId = rankId }
    end,
    addRank = function(orgId, name, grade)
        calls.rank = { orgId = orgId, name = name, grade = grade }
        return '018f0000-0000-7000-8000-000000000003'
    end,
}
CharacterService = { getActiveCharacterId = function(source)
    calls.source = source
    return '018f0000-0000-7000-8000-000000000004'
end }

dofile(scriptDir .. '../server/commands/OrganizationCommands.lua')

local tests, failures = {}, {}
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end
local function eq(actual, expected, msg)
    if actual ~= expected then
        error((msg or 'assertion failed') .. '\n  expected: ' .. tostring(expected) .. '\n  actual:   ' .. tostring(actual), 2)
    end
end

test('org-delete passes the UUID string through unchanged and rejects numeric IDs', function()
    local orgId = '018f0000-0000-7000-8000-000000000001'
    commands['org-delete'](0, { orgId })
    eq(calls.deleted, orgId)
    calls.deleted = nil
    commands['org-delete'](0, { '1' })
    eq(calls.deleted, nil)
end)

test('org-join keeps server source numeric while passing UUID row IDs through', function()
    local orgId = '018f0000-0000-7000-8000-000000000001'
    local rankId = '018f0000-0000-7000-8000-000000000002'
    commands['org-join'](0, { '42', orgId, rankId })
    eq(calls.source, 42)
    eq(calls.joined.characterId, '018f0000-0000-7000-8000-000000000004')
    eq(calls.joined.orgId, orgId)
    eq(calls.joined.rankId, rankId)
end)

for _, t in ipairs(tests) do
    local ok, err = pcall(t.fn)
    if ok then
        print('  PASS  ' .. t.name)
    else
        failures[#failures + 1] = t.name
        print('  FAIL  ' .. t.name .. '\n        ' .. tostring(err))
    end
end

print(('%d passed, %d failed'):format(#tests - #failures, #failures))
os.exit(#failures == 0 and 0 or 1)
