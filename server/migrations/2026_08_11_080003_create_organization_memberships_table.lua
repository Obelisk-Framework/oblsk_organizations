--- Migration: Create organization_memberships table
--- One row per character per organization they belong to. rank_id is
--- nullable: removing a rank a membership pointed at (OrganizationService.
--- removeRank) clears this to nil rather than deleting the membership or
--- cascading further.
return {
    up = function()
        Schema.create('organization_memberships', function(table)
            table:id()
            table:foreignId('character_id'):constrained('characters'):onDelete('CASCADE')
            table:foreignId('organization_id'):constrained('organizations'):onDelete('CASCADE')
            table:foreignId('rank_id'):nullable():constrained('ranks'):onDelete('SET NULL')
            table:timestamps()

            table:index({'character_id'})
            table:index({'organization_id'})
            table:unique({'character_id', 'organization_id'})
        end)

        print('[Migration] Created organization_memberships table')
    end,

    down = function()
        Schema.drop('organization_memberships')
        print('[Migration] Dropped organization_memberships table')
    end
}
