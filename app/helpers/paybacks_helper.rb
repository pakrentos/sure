# frozen_string_literal: true

module PaybacksHelper
  def payback_offered?(entry)
    entry.entryable.splittable? || entry.split_child? || payback_note(entry).present? || Debt.of(entry).present?
  end

  # What a row says about money that came back, or was only partly one's own.
  def payback_note(entry)
    data = entry.entryable.extra.to_h[Payback::KEY]
    return if data.blank?

    if data["purchase_id"]
      purchase = Payback.purchase_of(entry)
      t("paybacks.notes.for", name: purchase.name.truncate(40)) if purchase
    elsif data["part"]
      t("paybacks.notes.#{data["part"]}", amount: format_money(entry.parent_entry.amount_money))
    end
  end

  def payback_entry_label(entry)
    [ entry.name.truncate(40), format_money(entry.amount_money.abs), I18n.l(entry.date, format: :long) ].join(" · ")
  end

  # "Ann owes me" or "I owe Ann"
  def debt_amounts(debt)
    debt.balances.map { |currency, amount| format_money(Money.new(amount.abs, currency)).prepend(amount.positive? ? "+" : "−") }.join("  ")
  end
end
