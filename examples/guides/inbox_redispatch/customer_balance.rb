# rbs_inline: enabled

class CustomerBalance < SolidObjects::Actor
  attribute :balance_cents, default: 0
  attribute :payment_count, default: 0
  attribute :last_payment_id, default: nil

  def record_payment(payment_id:, amount_cents:)
    self.balance_cents += amount_cents
    self.payment_count += 1
    self.last_payment_id = payment_id
    balance_cents
  end
end
