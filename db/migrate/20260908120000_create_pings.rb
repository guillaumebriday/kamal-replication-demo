class CreatePings < ActiveRecord::Migration[8.1]
  def change
    create_table :pings do |t|
      t.string :message, null: false
      t.string :region, null: false

      t.timestamps
    end

    add_index :pings, :created_at
  end
end
