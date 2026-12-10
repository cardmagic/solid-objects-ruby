# rbs_inline: enabled

class CreateRooms < ActiveRecord::Migration[7.1]
  def change
    create_table :rooms do |table|
      table.json :players, null: false
      table.integer :turn_number, null: false, default: 0
      table.datetime :turn_deadline
      table.integer :lock_version, null: false, default: 0
      table.timestamps
    end
    add_index :rooms, :turn_deadline
  end
end
