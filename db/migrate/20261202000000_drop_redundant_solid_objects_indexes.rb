# rbs_inline: enabled

class DropRedundantSolidObjectsIndexes < ActiveRecord::Migration[7.1]
  # Plain indexes that a unique index on the same table already covers, by
  # leading column. The unique index stays; the plain one only costs writes.
  REDUNDANT_INDEXES = [
    [ :ready_messages, :message_id ],
    [ :claimed_messages, :message_id ],
    [ :dead_letters, :message_id ],
    [ :broadcasts, :message_id ],
    [ :ready_messages, :instance_id ],
    [ :claimed_messages, :instance_id ]
  ].freeze

  RETRIED_MESSAGE_INDEX = "idx_so_dead_letters_retried_message"

  # @rbs () -> void
  def up
    REDUNDANT_INDEXES.each do |table_name, column|
      remove_index table(table_name), column, name: plain_index_name(table_name, column), if_exists: true
    end
    # MySQL indexes a foreign key on its own, so only add one when the column
    # has none, whatever that index is called.
    return if index_exists?(table(:dead_letters), :retried_message_id)

    add_index table(:dead_letters), :retried_message_id, name: RETRIED_MESSAGE_INDEX
  end

  # @rbs () -> void
  def down
    # Restore the six indexes before dropping ours, so that no foreign key is
    # ever left without a covering index.
    REDUNDANT_INDEXES.each do |table_name, column|
      add_index table(table_name), column, name: plain_index_name(table_name, column), if_not_exists: true
    end
    remove_index table(:dead_letters), :retried_message_id, name: RETRIED_MESSAGE_INDEX, if_exists: true
  end

  private

  # @rbs (Symbol) -> String
  def table(name)
    SolidObjects.table_name(name)
  end

  # @rbs (Symbol, Symbol) -> String
  def plain_index_name(table_name, column)
    "index_#{table(table_name)}_on_#{column}"
  end
end
