# rbs_inline: enabled

class CreateChatTables < ActiveRecord::Migration[7.1]
  def change
    create_table :chats do |table|
      table.references :user, null: false
      table.timestamps
    end

    create_table :chat_replies do |table|
      table.string :effect_id, null: false
      table.text :text, null: false
      table.timestamps
    end
    add_index :chat_replies, :effect_id, unique: true
  end
end
