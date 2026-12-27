# frozen_string_literal: true

# What a 0x address has deposited in DeFi protocols, on every EVM network at
# once, as a single asset: its quantity is the net value in USD and its details
# list the protocols that make it up.
#
# One asset rather than one per protocol, so that a new deposit appears on the
# next sync by itself instead of waiting to be ticked. Unlike token airdrops,
# the list cannot be spammed: only protocols the index supports are in it.
class Onchain::DefiAdapter
  include Onchain::ChainAdapter

  # Below this a position is a leftover rather than something being tracked.
  DUST_VALUE = 1.to_d

  def initialize(credentials: {})
  end

  def valid_address?(address)
    Onchain::EvmAdapter::ADDRESS_PATTERN.match?(address.to_s.strip)
  end

  def canonical_address(address)
    address.to_s.strip.downcase
  end

  def has_activity?(address)
    return false unless valid_address?(address)

    provider = Provider::Rabby.new(request_timeout: Onchain::DetectionBudget.timeout, max_retries: Onchain::DetectionBudget.retries)
    significant(provider.positions(address)).any?
  rescue StandardError => e
    Rails.logger.warn("Onchain::DefiAdapter - activity probe failed: #{e.class}")
    nil
  end

  def fetch_snapshot(address)
    raise Onchain::Chains::Error, "Invalid EVM address" unless valid_address?(address)

    wrap_provider_errors do
      positions = significant(Provider::Rabby.new.positions(address)).sort_by { |position| position[:id] }
      total = positions.sum(0.to_d) { |position| position[:net_usd] }

      Onchain::Snapshot.new(
        assets: [ Onchain::Chains.find!(Onchain::Chains::DEFI).native_asset(quantity: total).with(details: details(positions)) ],
        movements: []
      )
    end
  end

  def provider_error_classes
    [ Provider::Rabby::RateLimitError, Provider::Rabby::Error ]
  end

  private
    def significant(positions)
      positions.select { |position| position[:net_usd].abs >= DUST_VALUE }
    end

    def details(positions)
      positions.map do |position|
        {
          "id" => position[:id],
          "name" => position[:name],
          "chain" => position[:chain],
          "usd" => position[:net_usd].round(2).to_s("F")
        }
      end
    end
end
