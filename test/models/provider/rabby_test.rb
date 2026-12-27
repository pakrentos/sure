# frozen_string_literal: true

require "test_helper"

class Provider::RabbyTest < ActiveSupport::TestCase
  ADDRESS = "0xd8dA6BF26964aF9D7eEd9e03E53415D37aA96045"

  setup do
    @provider = Provider::Rabby.new(chain: "base")
    @provider.stubs(:sleep)
  end

  test "reads the native coin and the tokens of a chain in one request" do
    request = stub_tokens([
      { id: "base", symbol: "ETH", decimals: 18, amount: 0.5, raw_amount: 500_000_000_000_000_000, price: 1500, is_core: true },
      { id: "0xAbC", symbol: "USDC", name: "USD Coin", decimals: 6, amount: 26.936653, price: 1.0, is_core: true },
      { id: "0xdef", symbol: "SCAM", decimals: 18, amount: 1, raw_amount: 10**18, price: 900 }
    ])

    assert @provider.has_activity?(ADDRESS)
    assert_equal "500000000000000000", @provider.native_balance(ADDRESS)

    usdc, scam = @provider.token_balances(ADDRESS)
    assert_equal [ "0xabc", "26936653", 1 ], [ usdc[:contract], usdc[:raw_amount], usdc[:rate] ]
    assert_nil scam[:rate], "a price nobody vouches for must not make an airdrop look real"
    assert_requested request, times: 1
  end

  test "sums what a protocol holds, less what is borrowed" do
    stub_positions([
      { id: "base_40acres", name: "40 Acres", chain: "base", portfolio_item_list: [
        { stats: { net_usd_value: 2015.66 } }, { stats: { net_usd_value: -15.66 } }
      ] }
    ])

    assert_equal [ { id: "base_40acres", name: "40 Acres", chain: "base", net_usd: 2000.to_d } ], @provider.positions(ADDRESS)
  end

  test "waits out a rate limit" do
    stub_request(:get, positions_url).to_return({ status: 429 }, { status: 200, body: "[]", headers: json })

    assert_empty @provider.positions(ADDRESS)
  end

  test "gives up on a rate limit that does not lift" do
    stub_request(:get, positions_url).to_return(status: 429)

    assert_raises(Provider::Rabby::RateLimitError) { @provider.positions(ADDRESS) }
  end

  test "an answer of another shape is an error, not an empty wallet" do
    stub_request(:get, positions_url).to_return(status: 200, body: { error_code: 1 }.to_json, headers: json)

    assert_raises(Provider::Rabby::ApiError) { @provider.positions(ADDRESS) }
  end

  private
    def json = { "Content-Type" => "application/json" }

    def positions_url
      "https://api.rabby.io/v1/user/complex_protocol_list?id=#{ADDRESS.downcase}"
    end

    def stub_positions(body)
      stub_request(:get, positions_url).to_return(status: 200, body: body.to_json, headers: json)
    end

    def stub_tokens(body)
      stub_request(:get, "https://api.rabby.io/v1/user/token_list?id=#{ADDRESS.downcase}&chain_id=base&is_all=false")
        .to_return(status: 200, body: body.to_json, headers: json)
    end
end
