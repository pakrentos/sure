# frozen_string_literal: true

# The keyless API behind the Rabby wallet (DeBank's index of EVM chains).
#
# It answers two things the explorers cannot: what an address has deposited in
# DeFi protocols, and what it holds on the chains Blockscout only serves on a
# paid plan. It has no published contract or terms for third parties, so every
# failure is an ordinary ApiError: balances keep their last known value.
#
# It limits requests per IP address over a long window, and a refused one counts
# too. So one read costs one request, requests are spaced out across the whole
# process, and a refusal is retried only briefly: the next sync will do.
class Provider::Rabby
  include Provider::EvmExplorer
  include HTTParty
  include Provider::HttpTransport
  extend SslConfigurable

  class Error < StandardError; end
  class RateLimitError < Error; end
  class ApiError < Error; end

  BASE_URL = "https://api.rabby.io"

  # Sure's chain keys, for the chains read from here, and the ids Rabby gives
  # them. A chain's native coin carries the chain id in place of a contract.
  CHAIN_IDS = { "base" => "base", "polygon" => "matic" }.freeze

  MIN_REQUEST_INTERVAL = 3
  MAX_RETRIES = 2
  RETRY_BASE_DELAY = 10

  default_options.merge!({ timeout: 30 }.merge(httparty_ssl_options))

  THROTTLE = Mutex.new
  @@next_request_at = 0

  attr_reader :chain

  def self.chain?(chain)
    CHAIN_IDS.key?(chain.to_s)
  end

  def initialize(chain: nil, request_timeout: nil, max_retries: MAX_RETRIES)
    @chain = chain&.to_s
    @request_timeout = request_timeout
    @max_retries = max_retries
  end

  # Transfer history is not read from here, so it is never complete.
  def truncated
    true
  end

  def has_activity?(address)
    tokens(address).any?
  end

  def native_balance(address)
    tokens(address).find { |token| token["id"] == chain_id }.then { |token| raw_amount(token) }
  end

  def token_balances(address)
    tokens(address).reject { |token| token["id"] == chain_id }.map do |token|
      {
        contract: token["id"].to_s.downcase,
        symbol: token["optimized_symbol"].presence || token["symbol"],
        name: token["name"],
        decimals: token["decimals"].to_i,
        raw_amount: raw_amount(token),
        market_cap: nil,
        rate: credible_price(token)
      }
    end
  end

  def transfers(_address)
    []
  end

  # What the address has in each protocol, across every chain Rabby indexes.
  # `net_usd` is what is deposited and earned less what is borrowed.
  # @return [Array<Hash>] { id:, name:, chain:, net_usd: }
  def positions(address)
    protocols = get("/v1/user/complex_protocol_list", id: address.to_s.downcase)

    protocols.filter_map do |protocol|
      next if protocol["id"].blank?

      {
        id: protocol["id"].to_s,
        name: protocol["name"].to_s.strip.presence || protocol["id"].to_s,
        chain: protocol["chain"].to_s,
        net_usd: Array(protocol["portfolio_item_list"]).sum(0.to_d) { |item| item.dig("stats", "net_usd_value").to_d }
      }
    end
  end

  private
    def chain_id
      CHAIN_IDS.fetch(chain)
    end

    def tokens(address)
      @tokens ||= {}
      @tokens[address.to_s.downcase] ||=
        get("/v1/user/token_list", id: address.to_s.downcase, chain_id: chain_id, is_all: false)
    end

    # The amount in the token's smallest unit. Older answers carry only the
    # scaled float.
    def raw_amount(token)
      return "0" if token.nil?
      return token["raw_amount"].to_s if token["raw_amount"].present?

      (token["amount"].to_d * (10.to_d**token["decimals"].to_i)).to_i.to_s
    end

    # An airdrop can carry a price of its own making; only a token the index
    # vouches for is worth surfacing.
    def credible_price(token)
      return nil unless token["is_core"] || token["is_verified"]

      token["price"].to_d.then { |price| price.positive? ? price : nil }
    end

    def get(path, **query)
      attempts = 0

      begin
        attempts += 1
        throttle_request
        translate_transport_errors { handle_response(self.class.get("#{BASE_URL}#{path}", **request_options(query))) }
      rescue RateLimitError => e
        raise if attempts > @max_retries

        Rails.logger.warn("Provider::Rabby - rate limited (attempt #{attempts}/#{@max_retries})")
        sleep(RETRY_BASE_DELAY * (2**(attempts - 1)))
        retry
      end
    end

    def throttle_request
      THROTTLE.synchronize do
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        wait = @@next_request_at - now
        sleep(wait) if wait.positive?
        @@next_request_at = [ now, @@next_request_at ].max + MIN_REQUEST_INTERVAL
      end
    end

    def request_options(query)
      { query: query, headers: { "Accept" => "application/json" } }
        .merge(@request_timeout ? { timeout: @request_timeout } : {})
    end

    def handle_response(response)
      raise RateLimitError, "Rabby rate limit exceeded" if response.code == 429
      raise ApiError, "Rabby API error: #{response.code}" unless response.code.between?(200, 299)

      body = response.parsed_response
      # A changed answer must not read as an empty wallet, which would be
      # written down as zero.
      raise ApiError, "Rabby answered with an unexpected shape" unless body.is_a?(Array)

      body
    end
end
