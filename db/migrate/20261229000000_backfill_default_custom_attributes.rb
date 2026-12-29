class BackfillDefaultCustomAttributes < ActiveRecord::Migration[7.1]
  def up
    Account.in_batches(of: 100) do |accounts|
      Account::DefaultCustomAttributes.create_missing(accounts.ids)
    end
  end

  def down
    # Existing and edited definitions cannot be distinguished from seeded ones.
    raise ActiveRecord::IrreversibleMigration
  end
end
