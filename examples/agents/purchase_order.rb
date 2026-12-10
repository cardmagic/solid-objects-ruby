# rbs_inline: enabled

class PurchaseOrder < SolidObjects::Actor
  attribute :items, default: -> { {} }

  def place(items:)
    items.each do |sku, quantity|
      reject(:invalid_quantity, "Order at least one #{sku}") unless quantity.positive?

      send_to(StockItem.ref(sku)).reserve(order_id: actor_id, quantity:)
    end
    self.items = items
  end
end
