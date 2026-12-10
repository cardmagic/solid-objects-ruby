# rbs_inline: enabled

class CreateInboxItems < ActiveRecord::Migration[7.1]
  def change
    create_table :inbox_items do |table|
      table.string :actor_type, null: false
      table.string :actor_id, null: false
      table.string :operation, null: false
      table.json :arguments, null: false
      table.datetime :dispatched_at
      table.timestamps
    end
    add_index :inbox_items, [ :dispatched_at, :id ]
  end
end
