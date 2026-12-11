# rbs_inline: enabled

class StockItem < SolidObjects::Actor
  attribute :reservations, default: -> { {} }

  def reserve(order_id:, quantity:)
    self.reservations = reservations.merge(order_id => quantity)
  end

  query :reserved do
    reservations.values.sum
  end
end
