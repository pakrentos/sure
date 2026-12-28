# frozen_string_literal: true

module OnchainMovementsHelper
  # What a movement can be settled as, for a select.
  def onchain_movement_options(movement, selected: onchain_movement_choice(movement))
    categories = @onchain_movement_categories ||= Current.family.categories.alphabetically_by_hierarchy.map { |category| [ category.name_with_parent, "flow:#{category.id}" ] }

    grouped_options_for_select(
      {
        t("onchain_movements.options.neutral") => %w[own exchange].map { |treatment| [ t("onchain_movements.treatments.#{treatment}"), treatment ] },
        t("onchain_movements.options.#{movement.incoming? ? "income" : "expense"}") => [ [ t("onchain_movements.options.uncategorized"), "flow" ], *categories ]
      },
      selected
    )
  end

  def onchain_movement_choice(movement)
    [ movement.treatment, movement.category&.id ].compact.join(":").presence
  end

  def onchain_movement_label(movement)
    return t("onchain_movements.treatments.unsorted") if movement.treatment.blank?

    movement.category&.name || t("onchain_movements.treatments.#{movement.treatment}")
  end
end
