# frozen_string_literal: true

require "test_helper"
require "json"
require "open3"
require "tmpdir"

class ExampleControllersTest < ActiveSupport::TestCase
  test "the cart controller changes the cart of the signed-in user and redirects" do
    assert_equal "204", results.fetch("sign_in_status")

    assert_redirected("add_item", "/cart")
    assert_equal [ { "product_id" => "shirt", "unit_price_cents" => 2500, "quantity" => 2 } ], state("add_item")

    assert_redirected("change_quantity", "/cart")
    assert_equal [ 3, 1 ], state("change_quantity").map { |item| item.fetch("quantity") }

    assert_redirected("remove_item", "/cart")
    assert_equal [ "shirt" ], state("remove_item").map { |item| item.fetch("product_id") }

    assert_redirected("checkout", "/cart")
    assert_equal "pending", state("checkout")
  end

  test "the chat room controller changes a room that the policy allows and redirects" do
    assert_redirected("join", "/chat_rooms/book-club")
    assert_equal [ "1" ], state("join")

    assert_redirected("create_message", "/chat_rooms/book-club")
    assert_equal [ "Hello" ], state("create_message")

    assert_redirected("leave", "/chat_rooms/book-club")
    assert_equal [], state("leave")
  end

  test "the chat room controller answers 403 for a room that the policy denies and leaves it unchanged" do
    assert_equal "403", results.fetch("denied_join_status")
    assert_equal [ "2" ], state("denied_join")

    assert_equal "403", results.fetch("denied_create_message_status")
    assert_equal [], state("denied_create_message")
  end

  def self.check_run
    @check_run ||= Dir.mktmpdir do |directory|
      Open3.capture3(
        { "SOLID_OBJECTS_DUMMY_DATABASE" => File.join(directory, "example_controllers.sqlite3") },
        Gem.ruby,
        File.expand_path("../dummy/example_controllers_check.rb", __dir__)
      )
    end
  end

  private

  def assert_redirected(name, path)
    assert_equal "302", results.fetch("#{name}_status"), "#{name} did not redirect"
    assert_equal "http://www.example.com#{path}", results.fetch("#{name}_location")
  end

  def state(name)
    JSON.parse(results.fetch("#{name}_state"))
  end

  def results
    output, error_output, status = self.class.check_run
    assert status.success?, error_output
    output.split("\n").to_h { |line| line.split("=", 2) }
  end
end
