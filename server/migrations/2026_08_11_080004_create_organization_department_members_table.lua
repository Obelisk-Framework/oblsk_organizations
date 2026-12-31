--- Migration: Create organization_department_members table
--- Many-to-many: a character (via their membership row) can belong to 0-n
--- departments within the organization they're already a member of.
return {
    up = function()
        Schema.create('organization_department_members', function(table)
            table:id()
            table:foreignId('membership_id'):constrained('organization_memberships'):onDelete('CASCADE')
            table:foreignId('department_id'):constrained('departments'):onDelete('CASCADE')
            table:timestamps()

            table:unique({'membership_id', 'department_id'})
            table:index({'membership_id'})
            table:index({'department_id'})
        end)

        print('[Migration] Created organization_department_members table')
    end,

    down = function()
        Schema.drop('organization_department_members')
        print('[Migration] Dropped organization_department_members table')
    end
}
