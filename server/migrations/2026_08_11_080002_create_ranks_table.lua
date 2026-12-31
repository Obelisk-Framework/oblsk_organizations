--- Migration: Create ranks table
--- grade is the hierarchy level (higher = more senior), used for
--- promotion/demotion ordering. Permission checks go through
--- HasPermissions once applied to the Rank model (see Task 6), not grade
--- comparisons.
return {
    up = function()
        Schema.create('ranks', function(table)
            table:id()
            table:foreignId('organization_id'):constrained('organizations'):onDelete('CASCADE')
            table:string('name')
            table:integer('grade'):default(0)
            table:timestamps()

            table:index({'organization_id'})
        end)

        print('[Migration] Created ranks table')
    end,

    down = function()
        Schema.drop('ranks')
        print('[Migration] Dropped ranks table')
    end
}
