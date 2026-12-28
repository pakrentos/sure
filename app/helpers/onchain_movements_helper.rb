# frozen_string_literal: true

module OnchainMovementsHelper
  # What a movement can be settled as, for a select.
  # payments: money that may have been paid for it. cash: offer to write some down.
  def onchain_movement_options(movement, selected: onchain_movement_choice(movement), payments: [], cash: false)
    categories = @onchain_movement_categories ||= Current.family.categories.alphabetically_by_hierarchy.map { |category| [ category.name_with_parent, "flow:#{category.id}" ] }

    money = payments.map { |payment| [ onchain_payment_label(payment), "paid:#{payment.id}" ] }
    people = @onchain_movement_people ||= Debt.tags(Current.family).map { |tag| [ tag.name.delete_prefix(Debt::PREFIX), "debt:#{tag.id}" ] }
    money << [ t("onchain_movements.options.cash_#{movement.incoming? ? "out" : "in"}"), "cash" ] if cash

    grouped_options_for_select(
      {
        t("onchain_movements.options.#{movement.incoming? ? "paid_out" : "paid_in"}") => money,
        t("onchain_movements.options.neutral") => %w[own exchange].map { |treatment| [ t("onchain_movements.options.#{treatment}"), treatment ] },
        t("onchain_movements.options.#{movement.incoming? ? "income" : "expense"}") => [ [ t("onchain_movements.options.uncategorized"), "flow" ], *categories ]
      }.merge(t("onchain_movements.options.debt_#{movement.incoming? ? "in" : "out"}") => people).compact_blank,
      selected
    )
  end

  def onchain_movement_choice(movement)
    [ movement.treatment, movement.category&.id || movement.payment&.id || movement.person&.id ].compact.join(":").presence
  end

  # "9 670 ₽ · Name · 8 December"
  def onchain_payment_label(payment)
    [ format_money(payment.amount_money.abs), payment.name.truncate(40), I18n.l(payment.date, format: :long) ].join(" · ")
  end

  # The coins a bank transaction was paid for, linked to where that was chosen.
  def onchain_payment_note(transaction)
    movements = transaction.extra.to_h.dig(OnchainMovement::NAMESPACE, "movements")
    return if movements.blank?

    safe_join([ " ↔ ", link_to(movements.values.join(" + "), edit_onchain_movement_path(movements.keys.first),
      data: { turbo_frame: "modal", turbo_prefetch: false }, class: "underline") ])
  end

  def onchain_movement_label(movement)
    return t("onchain_movements.treatments.unsorted") if movement.treatment.blank?

    return t("onchain_movements.treatments.paid_for", amount: format_money(movement.payment.amount_money.abs)) if movement.payment

    return t("onchain_movements.treatments.debt_with", name: movement.person.name.delete_prefix(Debt::PREFIX)) if movement.person

    movement.category&.name || t("onchain_movements.treatments.#{movement.treatment}")
  end
end
