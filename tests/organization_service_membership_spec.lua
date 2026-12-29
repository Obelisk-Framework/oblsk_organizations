--- Unit tests for OrganizationService: membership and department
--- membership. Organization/department/rank CRUD is covered in
--- organization_service_crud_spec.lua (Task 7).
--- Run from the repository root:  lua5.4 tests/organization_service_membership_spec.lua
local scriptDir = arg[0]:match('(.*/)') or './'
local CORE_ROOT = scriptDir .. '../../..'

dofile(CORE_ROOT .. '/tests/support/fivem_stubs.lua')
dofile(CORE_ROOT .. '/core/server/ORM/Dialects/Init.lua')
dofile(CORE_ROOT .. '/core/server/ORM/Dialects/MySQL.lua')
dofile(CORE_ROOT .. '/core/server/ORM/Dialects/Postgres.lua')
dofile(CORE_ROOT .. '/core/server/ORM/Database.lua')
dofile(CORE_ROOT .. '/core/server/ORM/QueryBuilder.lua')
dofile(CORE_ROOT .. '/core/server/ORM/Schema.lua')
dofile(CORE_ROOT .. '/core/server/ORM/BaseModel.lua')
dofile(CORE_ROOT .. '/core/server/Models/Permission.lua')
dofile(CORE_ROOT .. '/core/server/Services/PermissionService.lua')
dofile(CORE_ROOT .. '/core/server/Traits/HasPermissions.lua')
dofile(scriptDir .. '../server/models/Department.lua')
dofile(scriptDir .. '../server/models/Rank.lua')
dofile(scriptDir .. '../server/models/Organization.lua')
dofile(scriptDir .. '../server/models/OrganizationMembership.lua')
dofile(CORE_ROOT .. '/modules/oblsk_characters/server/models/Character.lua')
dofile(scriptDir .. '../server/services/OrganizationService.lua')

local makeFakeQueryBuilderModule = dofile(scriptDir .. 'support/fake_query_builder.lua')

local tests, failures, passed = {}, {}, 0
local function test(name, fn) tests[#tests + 1] = {name = name, fn = fn} end

local function eq(actual, expected, msg)
    if actual ~= expected then
        error(string.format('%s\n     expected: %s\n     actual:   %s',
            msg or 'assertion failed', tostring(expected), tostring(actual)), 2)
    end
end

local function truthy(v, msg)
    if not v then error(msg or 'expected a truthy value', 2) end
end

local transactionCommits = true
local transactionCalls = 0
local function fakeNativeTransaction(_, statements)
    transactionCalls = transactionCalls + 1
    if not transactionCommits then return false, 'rolled_back' end

    for _, statement in ipairs(statements) do
        local params = statement.values or {}
        local _, placeholderCount = statement.query:gsub('%?', '')
        eq(#params, placeholderCount, 'transaction bind count must match SQL placeholders')
        for index = 1, placeholderCount do
            truthy(params[index] ~= nil, 'transaction bind params must be dense')
        end

        if statement.query == 'DELETE FROM organization_department_members WHERE membership_id = ?' then
            QueryBuilder.new('organization_department_members')
                :where('membership_id', params[1]):delete()
        elseif statement.query == 'DELETE FROM organization_memberships WHERE id = ?' then
            OrganizationMembership:where('id', params[1]):delete()
        elseif statement.query:find('UPDATE organization_memberships SET rank_id = ', 1, true) then
            local rankId, updatedAt, membershipId
            if statement.query:find('SET rank_id = NULL', 1, true) then
                updatedAt, membershipId = params[1], params[2]
                rankId = Database.NULL
            else
                rankId, updatedAt, membershipId = params[1], params[2], params[3]
            end
            OrganizationMembership:where('id', membershipId):update({
                rank_id = rankId, updated_at = updatedAt,
            })
        elseif statement.query:find('INSERT INTO organization_memberships', 1, true) then
            local rankId = params[3]
            if statement.query:find('VALUES (?, ?, NULL, ?, ?)', 1, true) then rankId = nil end
            OrganizationMembership:create({
                character_id = params[1], organization_id = params[2], rank_id = rankId,
            })
        else
            error('unsupported fake membership transaction statement: ' .. statement.query)
        end
    end
    return true, 'committed'
end

local function withMembershipUpdateResult(result, fn)
    local originalNew = QueryBuilder.new
    QueryBuilder.new = function(tableName)
        local query = originalNew(tableName)
        if tableName == 'organization_memberships' then
            query.update = function() return result end
        end
        return query
    end

    local ok, value = pcall(fn)
    QueryBuilder.new = originalNew
    if not ok then error(value, 2) end
    return value
end

local function withFakeDb(fn)
    local tables = {}
    local original = QueryBuilder
    local originalTransaction = Database.transaction
    local originalConnector = Database.connector
    local originalExports = exports
    QueryBuilder = makeFakeQueryBuilderModule(tables)
    Database.connector = 'oblsk_connector'
    exports = { oblsk_connector = { transactionSync = fakeNativeTransaction } }
    transactionCommits = true
    transactionCalls = 0

    OrganizationService.ALLOW_MULTIPLE_MEMBERSHIPS = false

    local ok, err = pcall(fn, tables)

    QueryBuilder = original
    Database.transaction = originalTransaction
    Database.connector = originalConnector
    exports = originalExports
    if not ok then error(err, 2) end
end

test('join: creates a membership with the given rank', function()
    withFakeDb(function(tables)
        local orgId = OrganizationService.create('LSPD')
        local rankId = OrganizationService.addRank(orgId, 'Sergeant', 3)

        eq(OrganizationService.join(1, orgId, rankId), true)

        eq(#tables.organization_memberships, 1)
        eq(tables.organization_memberships[1].character_id, 1)
        eq(tables.organization_memberships[1].organization_id, orgId)
        eq(tables.organization_memberships[1].rank_id, rankId)
    end)
end)

test('join: serializes initial joins for the same character', function()
    withFakeDb(function(tables)
        local orgA = OrganizationService.create('LSPD')
        local orgB = OrganizationService.create('Ballas')
        local rankA = OrganizationService.addRank(orgA, 'Officer', 1)
        local rankB = OrganizationService.addRank(orgB, 'Member', 1)
        local originalCreate = OrganizationMembership.create
        local nestedResult

        OrganizationMembership.create = function(model, attributes)
            nestedResult = OrganizationService.join(attributes.character_id, orgB, rankB)
            return originalCreate(model, attributes)
        end
        local ok, result = pcall(OrganizationService.join, 1, orgA, rankA)
        OrganizationMembership.create = originalCreate

        eq(ok, true)
        eq(result, true)
        eq(nestedResult, false)
        eq(#tables.organization_memberships, 1)
        eq(tables.organization_memberships[1].organization_id, orgA)
    end)
end)

test('join: releases the character lock after an error', function()
    withFakeDb(function(tables)
        local orgId = OrganizationService.create('LSPD')
        local rankId = OrganizationService.addRank(orgId, 'Officer', 1)
        local originalFind = Organization.find
        Organization.find = function() error('lookup failed') end

        local ok = pcall(function() OrganizationService.join(1, orgId, rankId) end)
        Organization.find = originalFind

        eq(ok, false)
        eq(OrganizationService.join(1, orgId, rankId), true)
        eq(#tables.organization_memberships, 1)
    end)
end)

test('join: returns false when the model insert has no generated id', function()
    withFakeDb(function(tables)
        local orgId = OrganizationService.create('LSPD')
        local rankId = OrganizationService.addRank(orgId, 'Officer', 1)
        local originalCreate = OrganizationMembership.create
        OrganizationMembership.create = function() return { id = 0 } end

        local ok, result = pcall(OrganizationService.join, 1, orgId, rankId)
        OrganizationMembership.create = originalCreate

        eq(ok, true)
        eq(result, false)
        eq(#tables.organization_memberships, 0)
        eq(OrganizationService.join(1, orgId, rankId), true)
    end)
end)

test('join: with ALLOW_MULTIPLE_MEMBERSHIPS false, joining a new org removes the old membership', function()
    withFakeDb(function(tables)
        local orgA = OrganizationService.create('LSPD')
        local orgB = OrganizationService.create('Ballas')
        local rankA = OrganizationService.addRank(orgA, 'Officer', 1)
        local rankB = OrganizationService.addRank(orgB, 'Member', 1)
        local deptA = OrganizationService.addDepartment(orgA, 'Patrol')

        OrganizationService.join(1, orgA, rankA)
        OrganizationService.joinDepartment(1, orgA, deptA)
        OrganizationService.join(1, orgB, rankB)

        eq(#tables.organization_memberships, 1)
        eq(tables.organization_memberships[1].organization_id, orgB)
        eq(#tables.organization_department_members, 0)
        eq(transactionCalls, 1)
    end)
end)

test('join: a same-org rank change uses setRank and keeps department membership', function()
    withFakeDb(function(tables)
        local orgId = OrganizationService.create('LSPD')
        local rankA = OrganizationService.addRank(orgId, 'Officer', 1)
        local rankB = OrganizationService.addRank(orgId, 'Sergeant', 3)
        local deptId = OrganizationService.addDepartment(orgId, 'Patrol')

        OrganizationService.join(1, orgId, rankA)
        OrganizationService.joinDepartment(1, orgId, deptId)
        local result = OrganizationService.join(1, orgId, rankB)

        eq(result, true)
        eq(#tables.organization_memberships, 1)
        eq(tables.organization_memberships[1].rank_id, rankB)
        eq(#tables.organization_department_members, 1)
        eq(transactionCalls, 0)
    end)
end)

for _, transition in ipairs({
    { name = 'with a rank', nilRank = false },
    { name = 'with a nil rank', nilRank = true },
}) do
    local transitionCase = transition
    test('join: switching to single membership ' .. transitionCase.name .. ' keeps existing departments', function()
        withFakeDb(function(tables)
            OrganizationService.ALLOW_MULTIPLE_MEMBERSHIPS = true
            local police = OrganizationService.create('Police')
            local ems = OrganizationService.create('EMS')
            local policeRank = OrganizationService.addRank(police, 'Officer', 1)
            local promotedRank = OrganizationService.addRank(police, 'Sergeant', 2)
            local emsRank = OrganizationService.addRank(ems, 'Medic', 1)
            local patrol = OrganizationService.addDepartment(police, 'Patrol')
            local emsDepartment = OrganizationService.addDepartment(ems, 'Dispatch')

            OrganizationService.join(1, police, policeRank)
            OrganizationService.joinDepartment(1, police, patrol)
            OrganizationService.join(1, ems, emsRank)
            OrganizationService.joinDepartment(1, ems, emsDepartment)
            local policeMembershipId = tables.organization_memberships[1].id
            OrganizationService.ALLOW_MULTIPLE_MEMBERSHIPS = false

            local requestedRank = promotedRank
            if transitionCase.nilRank then requestedRank = nil end
            eq(OrganizationService.join(1, police, requestedRank), true)
            eq(#tables.organization_memberships, 1)
            eq(tables.organization_memberships[1].id, policeMembershipId)
            eq(tables.organization_memberships[1].rank_id, requestedRank)
            eq(#tables.organization_department_members, 1)
            eq(tables.organization_department_members[1].department_id, patrol)
            eq(transactionCalls, 1)
        end)
    end)
end

test('join: rejects a missing org even when no rank was supplied', function()
    withFakeDb(function(tables)
        eq(OrganizationService.join(1, 999, nil), false)
        eq(#(tables.organization_memberships or {}), 0)
    end)
end)

test('join: replaces an old membership with a nil rank without a sparse transaction parameter list', function()
    withFakeDb(function(tables)
        local orgA = OrganizationService.create('LSPD')
        local orgB = OrganizationService.create('Ballas')
        local rankA = OrganizationService.addRank(orgA, 'Officer', 1)

        OrganizationService.join(1, orgA, rankA)
        local result = OrganizationService.join(1, orgB, nil)

        eq(result, true)
        eq(#tables.organization_memberships, 1)
        eq(tables.organization_memberships[1].organization_id, orgB)
        eq(tables.organization_memberships[1].rank_id, nil)
    end)
end)

test('join: rejects a rank from another org without changing the existing membership or departments', function()
    withFakeDb(function(tables)
        local orgA = OrganizationService.create('LSPD')
        local orgB = OrganizationService.create('Ballas')
        local rankA = OrganizationService.addRank(orgA, 'Officer', 1)
        local deptA = OrganizationService.addDepartment(orgA, 'Patrol')

        OrganizationService.join(1, orgA, rankA)
        OrganizationService.joinDepartment(1, orgA, deptA)
        local result = OrganizationService.join(1, orgB, rankA)

        eq(result, false)
        eq(#tables.organization_memberships, 1)
        eq(tables.organization_memberships[1].organization_id, orgA)
        eq(tables.organization_memberships[1].rank_id, rankA)
        eq(#tables.organization_department_members, 1)
        eq(transactionCalls, 0)
    end)
end)

test('join: a failed atomic replacement leaves the old membership and departments intact', function()
    withFakeDb(function(tables)
        local orgA = OrganizationService.create('LSPD')
        local orgB = OrganizationService.create('Ballas')
        local rankA = OrganizationService.addRank(orgA, 'Officer', 1)
        local rankB = OrganizationService.addRank(orgB, 'Member', 1)
        local deptA = OrganizationService.addDepartment(orgA, 'Patrol')

        OrganizationService.join(1, orgA, rankA)
        OrganizationService.joinDepartment(1, orgA, deptA)
        transactionCommits = false
        local result = OrganizationService.join(1, orgB, rankB)

        eq(result, false)
        eq(#tables.organization_memberships, 1)
        eq(tables.organization_memberships[1].organization_id, orgA)
        eq(#tables.organization_department_members, 1)
        eq(transactionCalls, 1)
    end)
end)

test('join: requires a native transaction and never replays a replacement', function()
    withFakeDb(function(tables)
        local orgA = OrganizationService.create('LSPD')
        local orgB = OrganizationService.create('Ballas')
        local rankA = OrganizationService.addRank(orgA, 'Officer', 1)
        local rankB = OrganizationService.addRank(orgB, 'Member', 1)
        local deptA = OrganizationService.addDepartment(orgA, 'Patrol')
        OrganizationService.join(1, orgA, rankA)
        OrganizationService.joinDepartment(1, orgA, deptA)

        Database.transaction = function() error('framework transaction fallback must not run') end

        Database.connector = 'mysql-async'
        eq(OrganizationService.join(1, orgB, rankB), false)
        eq(transactionCalls, 0)

        Database.connector = 'oblsk_connector'
        exports.oblsk_connector.transactionSync = nil
        eq(OrganizationService.join(1, orgB, rankB), false)
        eq(transactionCalls, 0)

        exports.oblsk_connector.transactionSync = function()
            transactionCalls = transactionCalls + 1
            error('native transaction failed')
        end
        eq(OrganizationService.join(1, orgB, rankB), false)

        eq(transactionCalls, 1)
        eq(#tables.organization_memberships, 1)
        eq(tables.organization_memberships[1].organization_id, orgA)
        eq(#tables.organization_department_members, 1)
    end)
end)

test('join: with ALLOW_MULTIPLE_MEMBERSHIPS true, a character can hold two memberships', function()
    withFakeDb(function(tables)
        OrganizationService.ALLOW_MULTIPLE_MEMBERSHIPS = true

        local orgA = OrganizationService.create('LSPD')
        local orgB = OrganizationService.create('Ballas')
        local rankA = OrganizationService.addRank(orgA, 'Officer', 1)
        local rankB = OrganizationService.addRank(orgB, 'Member', 1)

        OrganizationService.join(1, orgA, rankA)
        OrganizationService.join(1, orgB, rankB)

        eq(#tables.organization_memberships, 2)
    end)
end)

test('leave: removes the membership and its department-member rows, returns true', function()
    withFakeDb(function(tables)
        local orgId = OrganizationService.create('LSPD')
        local rankId = OrganizationService.addRank(orgId, 'Officer', 1)
        local deptId = OrganizationService.addDepartment(orgId, 'Patrol')

        OrganizationService.join(1, orgId, rankId)
        OrganizationService.joinDepartment(1, orgId, deptId)

        local result = OrganizationService.leave(1, orgId)

        truthy(result, 'expected leave to return true on success')
        eq(#tables.organization_memberships, 0)
        eq(#tables.organization_department_members, 0)
    end)
end)

test('leave: returns false and is a no-op if the character has no membership in that org', function()
    withFakeDb(function()
        local orgId = OrganizationService.create('LSPD')
        eq(OrganizationService.leave(1, orgId), false)
    end)
end)

test('setRank: changes rank_id on the existing membership, returns true', function()
    withFakeDb(function(tables)
        local orgId = OrganizationService.create('LSPD')
        local rankA = OrganizationService.addRank(orgId, 'Officer', 1)
        local rankB = OrganizationService.addRank(orgId, 'Sergeant', 3)

        OrganizationService.join(1, orgId, rankA)
        local result = OrganizationService.setRank(1, orgId, rankB)

        truthy(result, 'expected setRank to return true on success')
        eq(tables.organization_memberships[1].rank_id, rankB)
    end)
end)

test('setRank: rejects nil and confirms changed or already-matching ranks', function()
    withFakeDb(function(tables)
        local orgId = OrganizationService.create('LSPD')
        local rankA = OrganizationService.addRank(orgId, 'Officer', 1)
        local rankB = OrganizationService.addRank(orgId, 'Sergeant', 2)
        OrganizationService.join(1, orgId, rankA)

        eq(OrganizationService.setRank(1, orgId, nil), false)
        eq(withMembershipUpdateResult(0, function()
            return OrganizationService.setRank(1, orgId, rankA)
        end), true)
        eq(withMembershipUpdateResult(0, function()
            return OrganizationService.setRank(1, orgId, rankB)
        end), false)
        eq(tables.organization_memberships[1].rank_id, rankA)

        eq(withMembershipUpdateResult(0, function()
            return OrganizationService.join(1, orgId, nil)
        end), false)
        eq(tables.organization_memberships[1].rank_id, rankA)
        eq(OrganizationService.join(1, orgId, nil), true)
        eq(withMembershipUpdateResult(0, function()
            return OrganizationService.join(1, orgId, nil)
        end), true)
        eq(tables.organization_memberships[1].rank_id, nil)
    end)
end)

test('setRank: returns false and is a no-op if the character has no membership in that org', function()
    withFakeDb(function()
        local orgId = OrganizationService.create('LSPD')
        local rankId = OrganizationService.addRank(orgId, 'Officer', 1)

        eq(OrganizationService.setRank(1, orgId, rankId), false)
    end)
end)

test('setRank: returns false and is a no-op if the rank belongs to a different org', function()
    withFakeDb(function(tables)
        local orgA = OrganizationService.create('LSPD')
        local orgB = OrganizationService.create('Ballas')
        local rankA = OrganizationService.addRank(orgA, 'Officer', 1)
        local foreignRank = OrganizationService.addRank(orgB, 'Shot Caller', 5)

        OrganizationService.join(1, orgA, rankA)
        local result = OrganizationService.setRank(1, orgA, foreignRank)

        eq(result, false)
        eq(tables.organization_memberships[1].rank_id, rankA)
    end)
end)

test('joinDepartment: adds the character to a department within their org, returns true', function()
    withFakeDb(function(tables)
        local orgId = OrganizationService.create('LSPD')
        local rankId = OrganizationService.addRank(orgId, 'Officer', 1)
        local deptId = OrganizationService.addDepartment(orgId, 'SWAT')

        OrganizationService.join(1, orgId, rankId)
        local result = OrganizationService.joinDepartment(1, orgId, deptId)

        truthy(result, 'expected joinDepartment to return true on success')
        eq(#tables.organization_department_members, 1)
        eq(tables.organization_department_members[1].department_id, deptId)
    end)
end)

test('joinDepartment: is a no-op and returns false if the character has no membership in that org', function()
    withFakeDb(function(tables)
        local orgId = OrganizationService.create('LSPD')
        local deptId = OrganizationService.addDepartment(orgId, 'SWAT')

        local result = OrganizationService.joinDepartment(1, orgId, deptId)

        eq(result, false)
        eq(#(tables.organization_department_members or {}), 0)
    end)
end)

test('joinDepartment: is a no-op and returns false if the department belongs to a different org', function()
    withFakeDb(function(tables)
        local orgA = OrganizationService.create('LSPD')
        local orgB = OrganizationService.create('Ballas')
        local rankA = OrganizationService.addRank(orgA, 'Officer', 1)
        local foreignDept = OrganizationService.addDepartment(orgB, 'Turf')

        OrganizationService.join(1, orgA, rankA)
        local result = OrganizationService.joinDepartment(1, orgA, foreignDept)

        eq(result, false)
        eq(#(tables.organization_department_members or {}), 0)
    end)
end)

test('leaveDepartment: removes just that department-member row, returns true', function()
    withFakeDb(function(tables)
        local orgId = OrganizationService.create('LSPD')
        local rankId = OrganizationService.addRank(orgId, 'Officer', 1)
        local dept1 = OrganizationService.addDepartment(orgId, 'SWAT')
        local dept2 = OrganizationService.addDepartment(orgId, 'Patrol')

        OrganizationService.join(1, orgId, rankId)
        OrganizationService.joinDepartment(1, orgId, dept1)
        OrganizationService.joinDepartment(1, orgId, dept2)

        local result = OrganizationService.leaveDepartment(1, orgId, dept1)

        truthy(result, 'expected leaveDepartment to return true on success')
        eq(#tables.organization_department_members, 1)
        eq(tables.organization_department_members[1].department_id, dept2)
    end)
end)

test('leaveDepartment: returns false and is a no-op if the character has no membership in that org', function()
    withFakeDb(function()
        local orgId = OrganizationService.create('LSPD')
        local deptId = OrganizationService.addDepartment(orgId, 'SWAT')

        eq(OrganizationService.leaveDepartment(1, orgId, deptId), false)
    end)
end)

test('getMembership: returns organization_id, rank_id, and department_ids', function()
    withFakeDb(function()
        local orgId = OrganizationService.create('LSPD')
        local rankId = OrganizationService.addRank(orgId, 'Officer', 1)
        local deptId = OrganizationService.addDepartment(orgId, 'SWAT')

        OrganizationService.join(1, orgId, rankId)
        OrganizationService.joinDepartment(1, orgId, deptId)

        local membership = OrganizationService.getMembership(1, orgId)
        eq(membership.organization_id, orgId)
        eq(membership.rank_id, rankId)
        eq(#membership.department_ids, 1)
        eq(membership.department_ids[1], deptId)
    end)
end)

test('getMembership: returns nil for an org the character never joined', function()
    withFakeDb(function()
        local orgId = OrganizationService.create('LSPD')
        eq(OrganizationService.getMembership(1, orgId), nil)
    end)
end)

test('listMembers: returns one entry per member with name and rank', function()
    withFakeDb(function(tables)
        local orgId = OrganizationService.create('LSPD')
        local rankId = OrganizationService.addRank(orgId, 'Sergeant', 3)

        local characterId = QueryBuilder.new('characters'):insert({ first_name = 'John', last_name = 'Doe' })
        OrganizationService.join(characterId, orgId, rankId)

        local members = OrganizationService.listMembers(orgId)
        eq(#members, 1)
        eq(members[1].character_id, characterId)
        eq(members[1].name, 'John Doe')
        eq(members[1].rank, 'Sergeant')
    end)
end)

test('listMembers: rank is nil for a member with no rank assigned', function()
    withFakeDb(function(tables)
        local orgId = OrganizationService.create('LSPD')

        local characterId = QueryBuilder.new('characters'):insert({ first_name = 'Jane', last_name = 'Roe' })
        OrganizationService.join(characterId, orgId, nil)

        local members = OrganizationService.listMembers(orgId)
        eq(#members, 1)
        eq(members[1].rank, nil)
    end)
end)

test('listMembers: returns an empty table for an org with no members', function()
    withFakeDb(function()
        local orgId = OrganizationService.create('LSPD')
        eq(#OrganizationService.listMembers(orgId), 0)
    end)
end)

test('getMemberships: returns one entry per org the character belongs to', function()
    withFakeDb(function()
        OrganizationService.ALLOW_MULTIPLE_MEMBERSHIPS = true

        local orgA = OrganizationService.create('LSPD')
        local orgB = OrganizationService.create('Ballas')
        local rankA = OrganizationService.addRank(orgA, 'Officer', 1)
        local rankB = OrganizationService.addRank(orgB, 'Member', 1)

        OrganizationService.join(1, orgA, rankA)
        OrganizationService.join(1, orgB, rankB)

        local memberships = OrganizationService.getMemberships(1)
        eq(#memberships, 2)
    end)
end)

print('Running OrganizationService membership unit tests\n')
for _, t in ipairs(tests) do
    local ok, err = pcall(t.fn)
    if ok then
        passed = passed + 1
        print('  ok   - ' .. t.name)
    else
        failures[#failures + 1] = t.name
        print('  FAIL - ' .. t.name)
        print('         ' .. tostring(err):gsub('\n', '\n         '))
    end
end

print(string.format('\n%d passed, %d failed', passed, #failures))
os.exit(#failures == 0 and 0 or 1)
