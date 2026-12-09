# Demo only. bin/rails generate solid_objects:ticket_demo wrote this file. To
# remove the demo, delete this file, app/actors/ticket_sale.rb, and
# config/initializers/solid_objects_ticket_demo.rb.
namespace :solid_objects do
  desc "Demo only: hold the one ticket of a new TicketSale for two buyers and check the results"
  task ticket_demo: :environment do
    show = lambda do |value|
      next value.inspect unless value.is_a?(Hash)

      "{#{value.map { |key, item| "#{key.inspect} => #{item.inspect}" }.join(", ")}}"
    end
    event = "ticket-demo-#{SecureRandom.hex(4)}"
    sale = TicketSale.ref(event)
    checks = [
      [ "ada", sale.hold(buyer: "ada"), { "held" => true, "available" => 0 } ],
      [ "grace", sale.hold(buyer: "grace"), { "held" => false, "available" => 0 } ],
      [ "available", sale.available, 0 ]
    ]

    puts "Solid Objects ticket demo"
    puts "Event: #{event}. Each run uses a new event, so each run starts with one ticket."
    puts "TicketSale.ref(#{event.inspect}) holds the ticket for ada, then for grace, then reads available."
    checks.each do |label, actual, expected|
      line = "#{label.ljust(5)} => #{show.call(actual)}"
      puts((actual == expected) ? "PASS #{line}" : "FAIL #{line}; expected #{show.call(expected)}")
    end
    abort "Solid Objects ticket demo failed" unless checks.all? { |_label, actual, expected| actual == expected }

    puts <<~TEXT

      The actor gave the one ticket to ada and refused grace. The successful hold
      also stored a ten-minute reminder. bundle exec solid_objects start runs the
      reminder and releases the ticket.

      bin/rails solid_objects:doctor still warns that all five policies denied a
      neutral context. That is expected. The doctor checks a neutral actor, and
      config/initializers/solid_objects.rb still denies every policy.
      config/initializers/solid_objects_ticket_demo.rb grants messages and queries
      to TicketSale only, for this demo. Delete that file to deny TicketSale again.
    TEXT
  end
end
