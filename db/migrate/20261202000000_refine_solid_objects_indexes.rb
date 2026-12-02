# rbs_inline: enabled

class RefineSolidObjectsIndexes < ActiveRecord::Migration[7.1]
  REDUNDANT_INDEX_COLUMNS = {
    ready_messages: %i[message_id instance_id],
    claimed_messages: %i[message_id instance_id],
    dead_letters: %i[message_id],
    broadcasts: %i[message_id]
  }.freeze #: Hash[Symbol, Array[Symbol]]

  RETRIED_MESSAGE_INDEX = "idx_so_dead_letters_retried_message"

  # @rbs () -> void
  def up
    each_redundant_index { |table, column| remove_index table, name: plain_index_name(table, column) }
    return if index_exists?(dead_letters_table, :retried_message_id)

    add_index dead_letters_table, :retried_message_id, name: RETRIED_MESSAGE_INDEX
  end

  # @rbs () -> void
  def down
    remove_index dead_letters_table, name: RETRIED_MESSAGE_INDEX, if_exists: true
    each_redundant_index { |table, column| add_index table, column, name: plain_index_name(table, column) }
  end

  private

  # @rbs () { (String, Symbol) -> void } -> void
  def each_redundant_index
    REDUNDANT_INDEX_COLUMNS.each do |table, columns|
      columns.each { |column| yield SolidObjects.table_name(table), column }
    end
  end

  # @rbs (String, Symbol) -> String
  def plain_index_name(table, column)
    connection.index_name(table, column:)
  end

  # @rbs () -> String
  def dead_letters_table
    SolidObjects.table_name(:dead_letters)
  end
end
