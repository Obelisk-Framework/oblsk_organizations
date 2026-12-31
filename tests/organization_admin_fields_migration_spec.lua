-- modules/oblsk_organizations/tests/organization_admin_fields_migration_spec.lua
-- Run from the repository root:  lua5.4 modules/oblsk_organizations/tests/organization_admin_fields_migration_spec.lua
local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '../../..'

dofile(ROOT .. '/tests/support/fivem_stubs.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/Init.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/MySQL.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/Postgres.lua')
dofile(ROOT .. '/core/server/ORM/Database.lua')
dofile(ROOT .. '/core/server/ORM/QueryBuilder.lua')
dofile(ROOT .. '/core/server/ORM/Schema.lua')

local tests, failures, passed = {}, {}, 0
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end
local function contains(haystack, needle, msg)
    if not haystack:lower():find(needle:lower(), 1, true) then
        error((msg or 'expected substring not found') .. '\n  looking for: ' .. needle .. '\n  in: ' .. haystack, 2)
    end
end

local function captureStatements(fn)
    local statements = {}
    local original = Database.query
    Database.query = function(sql, params)
        table.insert(statements, sql)
        return {}
    end
    fn()
    Database.query = original
    return statements
end

test('adds short_code, colour and type columns to organizations', function()
    local migration = dofile(scriptDir .. '../server/migrations/2026_08_13_150000_add_admin_fields_and_contacts_to_organizations.lua')
    local statements = captureStatements(migration.up)
    local sql = table.concat(statements, '\n')
    contains(sql, 'organizations')
    contains(sql, 'short_code')
    contains(sql, 'colour')
    contains(sql, 'type')
end)

test('creates organization_contact_numbers with an organization_id FK', function()
    local migration = dofile(scriptDir .. '../server/migrations/2026_08_13_150000_add_admin_fields_and_contacts_to_organizations.lua')
    local statements = captureStatements(migration.up)
    local sql = table.concat(statements, '\n')
    contains(sql, 'organization_contact_numbers')
    contains(sql, 'organization_id')
    contains(sql, 'VARCHAR(36)')
    contains(sql, 'FOREIGN KEY (`organization_id`) REFERENCES `organizations`(`id`)')
    contains(sql, 'organization_contact_numbers_organization_id_index')
end)

test('membership and department-member relationships use UUID foreign keys', function()
    local migrations = {
        '../server/migrations/2026_08_11_080001_create_departments_table.lua',
        '../server/migrations/2026_08_11_080002_create_ranks_table.lua',
        '../server/migrations/2026_08_11_080003_create_organization_memberships_table.lua',
        '../server/migrations/2026_08_11_080004_create_organization_department_members_table.lua',
    }
    local sql = ''
    for _, path in ipairs(migrations) do
        local migration = dofile(scriptDir .. path)
        sql = sql .. table.concat(captureStatements(migration.up), '\n')
    end

    contains(sql, '`character_id` VARCHAR(36)')
    contains(sql, '`organization_id` VARCHAR(36)')
    contains(sql, '`rank_id` VARCHAR(36)')
    contains(sql, '`membership_id` VARCHAR(36)')
    contains(sql, '`department_id` VARCHAR(36)')
    contains(sql, 'FOREIGN KEY (`rank_id`) REFERENCES `ranks`(`id`) ON DELETE SET NULL')
    contains(sql, 'departments_organization_id_index')
    contains(sql, 'ranks_organization_id_index')
    contains(sql, 'organization_memberships_character_id_index')
    contains(sql, 'organization_memberships_organization_id_index')
    contains(sql, 'organization_department_members_membership_id_index')
    contains(sql, 'organization_department_members_department_id_index')
end)

for _, t in ipairs(tests) do
    local ok, err = pcall(t.fn)
    if ok then
        passed = passed + 1
        print('  PASS  ' .. t.name)
    else
        table.insert(failures, { name = t.name, err = err })
        print('  FAIL  ' .. t.name .. '\n        ' .. tostring(err))
    end
end

print(('\n%d passed, %d failed'):format(passed, #failures))
os.exit(#failures > 0 and 1 or 0)
